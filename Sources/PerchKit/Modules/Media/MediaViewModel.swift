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
    /// The artwork's main colours, for the waveform. Empty without artwork.
    @Published private(set) var palette: [NSColor] = []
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

    /// The web player that drops down from the notch.
    let browser: SpotifyBrowser
    /// Whether the track is playing in the drop-down rather than in an app.
    @Published private(set) var isFromWeb = false
    /// The drop-down needs no permission to be controlled.
    var controlAccess: Access { isFromWeb ? .granted : access }
    private(set) var artworkImage: NSImage?
    private(set) var refreshTask: Task<Void, Never>?
    private(set) var artworkTask: Task<Void, Never>?
    private var followUp: ScheduledTask?
    private var dockRetry: ScheduledTask?

    /// The size asked for when docking a player's window; players apply their own minimum.
    static let dockSize = CGSize(width: 820, height: 600)
    static let dockRetryDelay: TimeInterval = 0.3
    static let dockAttempts = 12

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
    private let windows: WindowControlling
    private let screens: @MainActor () -> [SnapScreen]
    private let pointer: @MainActor () -> CGPoint
    private let openPlayer: @MainActor (MediaPlayer) -> Void
    private var tokens: [ScheduledTask] = []
    private var remoteArtwork: [String: String] = [:]
    private var isActive = false

    init(
        context: ModuleContext,
        scripts: ScriptRunning = AppleScriptRunner(),
        notifications: MediaNotificationSource? = nil,
        isRunning: @escaping @MainActor (MediaPlayer) -> Bool = MediaSystem.isRunning,
        download: @escaping @Sendable (URL) async -> Data? = MediaSystem.download,
        windows: WindowControlling? = nil,
        screens: @escaping @MainActor () -> [SnapScreen] = WindowSystem.screens,
        pointer: @escaping @MainActor () -> CGPoint = MediaSystem.pointerLocation,
        openPlayer: @escaping @MainActor (MediaPlayer) -> Void = MediaSystem.open,
        makePage: @escaping @MainActor () -> SpotifyPage = { SpotifyWebPage() }
    ) {
        browser = SpotifyBrowser(context: context, makePage: makePage)
        self.windows = windows ?? AXWindowController()
        self.screens = screens
        self.pointer = pointer
        self.openPlayer = openPlayer
        self.context = context
        self.scripts = scripts
        self.notifications = notifications ?? DistributedMediaNotifications()
        self.isRunning = isRunning
        self.download = download
        access = Access(rawValue: context.defaults.string("access", default: "")) ?? .notRequested
        loadsRemoteArtwork = context.defaults.bool("loadsRemoteArtwork", default: true)
        browser.onPlayback = { [weak self] in self?.handleWebPlayback($0) }
        browser.openInApp = { [weak self] in
            self?.browser.close()
            self?.dockPlayerWindow(.spotify)
        }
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
        // First, so that a track it was playing is cleared.
        browser.shutDown()
        isActive = false
        tokens.forEach { $0.cancel() }
        tokens = []
        followUp?.cancel()
        followUp = nil
        dockRetry?.cancel()
        dockRetry = nil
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

    private func handleWebPlayback(_ state: ScriptState?) {
        guard isActive else { return }
        guard let state else {
            guard isFromWeb else { return }
            apply(nil, position: nil, from: .spotify, web: true)
            // An app may have been paused in the background all along.
            if access == .granted { scheduleFollowUp() }
            return
        }
        let key = state.track.key
        // The page may name the song before its cover.
        let coverIsLate = track?.key == key && remoteArtwork[key] == nil && state.artworkURL != nil
        if let address = state.artworkURL { remoteArtwork[key] = address }
        apply(state.track, position: state.position, from: .spotify, web: true)
        guard isFromWeb else { return }
        shuffle = state.shuffle
        repeating = state.repeating
        if coverIsLate, artworkData == nil { loadArtwork() }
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
                    if track?.player == player, !isFromWeb {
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
        if isFromWeb {
            browser.page?.send(command)
            return
        }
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
        if isFromWeb {
            browser.page?.seek(to: seconds)
            return
        }
        let outcome = await scripts.run(MediaScripts.seek(track.player, to: seconds))
        guard isActive else { return }
        switch outcome {
        case .denied: setAccess(.denied)
        case .success: setAccess(.granted)
        case .failed: break
        }
    }

    // MARK: - Browsing playlists and albums

    /// Spotify drops down as its web player. Apple Music, or a display without
    /// a notch, gets the app's own window instead.
    func browse() {
        guard isActive else { return }
        if dockablePlayer == .spotify, let screen = pointerScreen(), browser.open(on: screen) { return }
        dockPlayerWindow()
    }

    private func pointerScreen() -> SnapScreen? {
        let all = screens(), at = pointer()
        return all.first { $0.frame.contains(at) } ?? all.first
    }

    /// The player the panel is about: the one showing, else one that is running, else Spotify.
    var dockablePlayer: MediaPlayer {
        track?.player ?? MediaPlayer.allCases.first(where: isRunning) ?? .spotify
    }

    /// Brings the player's own window forward and places it under the notch, so
    /// playlists and albums can be browsed there. Moving another app's window
    /// needs the Accessibility permission; without it the player just opens.
    func dockPlayerWindow(_ player: MediaPlayer? = nil) {
        guard isActive else { return }
        let player = player ?? dockablePlayer
        openPlayer(player)
        guard windows.isTrusted else {
            windows.requestTrust()
            return
        }
        dockRetry?.cancel()
        attemptDock(player, attemptsLeft: Self.dockAttempts)
    }

    /// The window may not exist yet if the player was closed or is still launching.
    private func attemptDock(_ player: MediaPlayer, attemptsLeft: Int) {
        dockRetry = nil
        guard isActive else { return }
        if let window = windows.window(ofAppWithBundleID: player.bundleID) {
            guard let primary = screens().first, let screen = pointerScreen() else { return }
            let target = SnapGeometry.dockedFrame(size: Self.dockSize, screen: screen, primaryHeight: primary.frame.height)
            windows.setFrame(target, of: window)
            return
        }
        guard attemptsLeft > 1 else { return }
        dockRetry = context.scheduler.schedule(after: Self.dockRetryDelay) { [weak self] in
            self?.attemptDock(player, attemptsLeft: attemptsLeft - 1)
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

    private func apply(_ parsed: MediaTrack?, position: TimeInterval?, from player: MediaPlayer, web: Bool = false) {
        let isSameSource = track?.player == player && isFromWeb == web
        if var parsed {
            // A paused player does not take over from one that is playing.
            if let current = track, !isSameSource, current.isPlaying, !parsed.isPlaying {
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
            if !isSameSource {
                shuffle = nil
                repeating = nil
            }
            track = parsed
            if isFromWeb != web { isFromWeb = web }
            if changed {
                setArtwork(nil)
                loadArtwork()
            }
        } else if isSameSource {
            track = nil
            if isFromWeb { isFromWeb = false }
            anchor = nil
            shuffle = nil
            repeating = nil
            artworkTask?.cancel()
            artworkTask = nil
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
        palette = artworkImage.map(MediaColor.palette) ?? []
    }

    // MARK: - Artwork

    private func loadArtwork() {
        artworkTask?.cancel()
        artworkTask = nil
        guard isActive, controlAccess == .granted, let track else { return }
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
            // Asking the app would launch it if only the drop-down is playing.
            if address == nil, !isFromWeb, case .success(let text, _) = await scripts.run(MediaScripts.state(.spotify)) {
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
        let colors = palette
        context.setLiveActivity(
            LiveActivity(id: context.moduleID) {
                MediaArtwork(image: image, size: 20, cornerRadius: 5)
            } trailing: {
                EqualizerBars(isPlaying: playing, colors: colors)
            }
        )
    }
}
