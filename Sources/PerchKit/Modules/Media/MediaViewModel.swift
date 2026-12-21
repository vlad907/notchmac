import AppKit
import Combine

/// What is playing, and the controls for it.
///
/// Listening costs nothing and needs no permission: the players announce
/// changes themselves. Controlling a player or reading its artwork sends it an
/// Apple Event, which macOS gates behind the Automation permission, so nothing
/// of that kind is sent until the user has pressed a control or Connect.
@MainActor
final class MediaViewModel: ObservableObject {
    enum Access: String {
        case notRequested, granted, denied
    }

    @Published private(set) var track: MediaTrack?
    @Published private(set) var artworkData: Data?
    @Published private(set) var access: Access
    /// A known playback position and when it was known; the view extrapolates from it.
    @Published private(set) var anchor: PositionAnchor?
    /// `nil` until the player has been asked.
    @Published private(set) var shuffle: Bool?
    @Published private(set) var repeating: Bool?
    /// A colour taken from the artwork, for the panel's background.
    @Published private(set) var tint: NSColor?
    /// Spotify only offers artwork as a web address, so showing it needs the network.
    @Published var loadsRemoteArtwork: Bool {
        didSet {
            guard loadsRemoteArtwork != oldValue else { return }
            context.defaults.set(loadsRemoteArtwork, for: "loadsRemoteArtwork")
            if track?.player == .spotify {
                setArtwork(nil)
                loadArtwork()
            }
        }
    }

    private(set) var artworkImage: NSImage?
    private(set) var refreshTask: Task<Void, Never>?
    private(set) var artworkTask: Task<Void, Never>?
    private var followUp: ScheduledTask?

    struct PositionAnchor: Equatable {
        var position: TimeInterval
        var at: Date
    }

    static let followUpDelay: TimeInterval = 0.3

    private let context: ModuleContext
    private let scripts: ScriptRunning
    private let notifications: MediaNotificationSource
    private let isRunning: @MainActor (MediaPlayer) -> Bool
    private let download: @Sendable (URL) async -> Data?
    private var tokens: [ScheduledTask] = []
    private var remoteArtwork: [String: String] = [:]
    private var isActive = false

    init(
        context: ModuleContext,
        scripts: ScriptRunning = AppleScriptRunner(),
        notifications: MediaNotificationSource? = nil,
        isRunning: @escaping @MainActor (MediaPlayer) -> Bool = MediaSystem.isRunning,
        download: @escaping @Sendable (URL) async -> Data? = MediaSystem.download
    ) {
        self.context = context
        self.scripts = scripts
        self.notifications = notifications ?? DistributedMediaNotifications()
        self.isRunning = isRunning
        self.download = download
        access = Access(rawValue: context.defaults.string("access", default: "")) ?? .notRequested
        loadsRemoteArtwork = context.defaults.bool("loadsRemoteArtwork", default: true)
    }

    // MARK: - Module lifecycle

    func activate() {
        guard !isActive else { return }
        isActive = true
        tokens = MediaPlayer.allCases.map { player in
            notifications.observe(player) { [weak self] info in
                self?.handleNotification(info, from: player)
            }
        }
        publishLiveActivity()
        // Only ask the players directly once the user has already allowed it.
        if access == .granted {
            refreshTask = Task { [weak self] in await self?.refresh() }
        }
    }

    func deactivate() {
        isActive = false
        tokens.forEach { $0.cancel() }
        tokens = []
        followUp?.cancel()
        followUp = nil
        refreshTask?.cancel()
        artworkTask?.cancel()
        refreshTask = nil
        artworkTask = nil
        context.setLiveActivity(nil)
    }

    // MARK: - Input

    func handleNotification(_ info: [AnyHashable: Any], from player: MediaPlayer) {
        guard isActive else { return }
        apply(
            MediaParsing.track(fromNotification: info, player: player),
            position: MediaParsing.position(fromNotification: info),
            from: player
        )
        // The notification says little; once allowed, ask the player for the rest.
        if access == .granted { scheduleFollowUp() }
    }

    /// Asks every running player what it is doing. The first call makes macOS
    /// show its permission prompt.
    func refresh() async {
        for player in MediaPlayer.allCases where isRunning(player) {
            let outcome = await scripts.run(MediaScripts.state(player))
            guard isActive else { return }
            switch outcome {
            case .denied:
                setAccess(.denied)
            case .failed:
                continue
            case .success(let text, _):
                setAccess(.granted)
                if let parsed = MediaParsing.track(fromScript: text, player: player) {
                    remoteArtwork[parsed.track.key] = parsed.artworkURL
                    apply(parsed.track, position: parsed.position, from: player)
                    if track?.player == player {
                        shuffle = parsed.shuffle
                        repeating = parsed.repeating
                    }
                } else {
                    apply(nil, position: nil, from: player)
                }
            }
        }
    }

    func send(_ command: MediaCommand) async {
        guard let player = track?.player ?? MediaPlayer.allCases.first(where: isRunning) else { return }
        let outcome = await scripts.run(MediaScripts.command(command, player))
        guard isActive else { return }
        switch outcome {
        case .denied:
            setAccess(.denied)
        case .success:
            setAccess(.granted)
            if command == .toggleShuffle { shuffle?.toggle() }
            if command == .toggleRepeat { repeating?.toggle() }
            scheduleFollowUp()
        case .failed:
            break
        }
    }

    /// Jumps to a point in the current track, given as a fraction of its length.
    func seek(toFraction fraction: Double) async {
        guard isActive, let track, let duration = track.duration else { return }
        let seconds = min(max(0, fraction), 1) * duration
        anchor = PositionAnchor(position: seconds, at: context.now())
        let outcome = await scripts.run(MediaScripts.seek(track.player, to: seconds))
        guard isActive else { return }
        switch outcome {
        case .denied: setAccess(.denied)
        case .success: setAccess(.granted)
        case .failed: break
        }
    }

    /// Where playback is at `date`, in seconds.
    func position(at date: Date) -> TimeInterval? {
        guard let anchor, let track else { return nil }
        var value = anchor.position
        if track.isPlaying { value += date.timeIntervalSince(anchor.at) }
        if let duration = track.duration { value = min(value, duration) }
        return max(0, value)
    }

    private func scheduleFollowUp() {
        followUp?.cancel()
        followUp = context.scheduler.schedule(after: Self.followUpDelay) { [weak self] in
            guard let self, self.isActive else { return }
            self.followUp = nil
            self.refreshTask = Task { [weak self] in await self?.refresh() }
        }
    }

    // MARK: - State

    private func apply(_ parsed: MediaTrack?, position: TimeInterval?, from player: MediaPlayer) {
        if var parsed {
            // A paused player does not take over from one that is playing.
            if let current = track, current.player != player, current.isPlaying, !parsed.isPlaying {
                return
            }
            let now = context.now()
            let changed = track?.key != parsed.key
            if parsed.duration == nil, !changed { parsed.duration = track?.duration }

            if let position {
                anchor = PositionAnchor(position: position, at: now)
            } else if changed {
                anchor = PositionAnchor(position: 0, at: now)
            } else if track?.isPlaying != parsed.isPlaying {
                // Paused or resumed: carry on from where playback had got to.
                anchor = PositionAnchor(position: self.position(at: now) ?? 0, at: now)
            }
            if track?.player != player {
                shuffle = nil
                repeating = nil
            }
            track = parsed
            if changed {
                setArtwork(nil)
                loadArtwork()
            }
        } else if track?.player == player {
            track = nil
            anchor = nil
            shuffle = nil
            repeating = nil
            artworkTask?.cancel()
            setArtwork(nil)
        }
        publishLiveActivity()
    }

    private func setAccess(_ value: Access) {
        guard value != access else { return }
        access = value
        context.defaults.set(value.rawValue, for: "access")
        if value == .granted, artworkData == nil {
            loadArtwork()
        }
    }

    private func setArtwork(_ data: Data?) {
        artworkData = data
        artworkImage = data.flatMap(NSImage.init(data:))
        tint = artworkImage.flatMap(MediaColor.dominant)
    }

    // MARK: - Artwork

    private func loadArtwork() {
        artworkTask?.cancel()
        artworkTask = nil
        guard isActive, access == .granted, let track else { return }
        let key = track.key
        artworkTask = Task { [weak self] in
            guard let self else { return }
            let data = await self.fetchArtwork(for: track)
            guard !Task.isCancelled, self.isActive, self.track?.key == key, let data else { return }
            self.setArtwork(data)
            self.publishLiveActivity()
        }
    }

    private func fetchArtwork(for track: MediaTrack) async -> Data? {
        switch track.player {
        case .music:
            if case .success(_, let data) = await scripts.run(MediaScripts.musicArtwork), !data.isEmpty {
                return data
            }
            return nil
        case .spotify:
            guard loadsRemoteArtwork else { return nil }
            var address = remoteArtwork[track.key]
            if address == nil, case .success(let text, _) = await scripts.run(MediaScripts.state(.spotify)) {
                address = MediaParsing.track(fromScript: text, player: .spotify)?.artworkURL
                remoteArtwork[track.key] = address
            }
            guard let address, let url = MediaParsing.allowedArtworkURL(address) else { return nil }
            return await download(url)
        }
    }

    // MARK: - Collapsed strip

    private func publishLiveActivity() {
        guard isActive else { return }
        guard let track else {
            context.setLiveActivity(nil)
            return
        }
        let image = artworkImage
        let playing = track.isPlaying
        context.setLiveActivity(
            LiveActivity(id: context.moduleID) {
                MediaArtwork(image: image, size: 20, cornerRadius: 5)
            } trailing: {
                EqualizerBars(isPlaying: playing)
            }
        )
    }
}
