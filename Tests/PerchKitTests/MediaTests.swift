import Foundation
import Testing
@testable import PerchKit

@Suite struct MediaParsingTests {
    private let sep = "\u{1F}"

    @Test func spotifyPlayingNotificationBecomesATrack() {
        let info: [AnyHashable: Any] = [
            "Player State": "Playing", "Name": "Song", "Artist": "Band", "Album": "Record",
        ]
        let track = MediaParsing.track(fromNotification: info, player: .spotify)
        #expect(track == MediaTrack(player: .spotify, title: "Song", artist: "Band", album: "Record", isPlaying: true))
    }

    @Test func pausedAndStoppedNotifications() {
        let paused = MediaParsing.track(fromNotification: ["Player State": "Paused", "Name": "Song"], player: .music)
        #expect(paused?.isPlaying == false)
        #expect(paused?.artist == "")
        #expect(MediaParsing.track(fromNotification: ["Player State": "Stopped", "Name": "Song"], player: .music) == nil)
        #expect(MediaParsing.track(fromNotification: ["Player State": "Playing"], player: .music) == nil)
        #expect(MediaParsing.track(fromNotification: [:], player: .spotify) == nil)
    }

    @Test func scriptReplyBecomesATrackWithArtworkAddress() {
        let reply = ["playing", "Song", "Band", "Record", "https://i.scdn.co/image/abc"].joined(separator: sep)
        let parsed = MediaParsing.track(fromScript: reply, player: .spotify)
        #expect(parsed?.track.title == "Song")
        #expect(parsed?.track.isPlaying == true)
        #expect(parsed?.artworkURL == "https://i.scdn.co/image/abc")
    }

    @Test func scriptReplyWithoutArtworkOrWhenStopped() {
        let reply = ["paused", "Song", "Band", "Record", ""].joined(separator: sep)
        let parsed = MediaParsing.track(fromScript: reply, player: .music)
        #expect(parsed?.track.isPlaying == false)
        #expect(parsed?.artworkURL == nil)
        #expect(MediaParsing.track(fromScript: "stopped", player: .music) == nil)
        #expect(MediaParsing.track(fromScript: "", player: .music) == nil)
    }

    @Test func artworkIsOnlyAcceptedFromSpotifyImageHostsOverHTTPS() {
        #expect(MediaParsing.allowedArtworkURL("https://i.scdn.co/image/abc") != nil)
        #expect(MediaParsing.allowedArtworkURL("https://image-cdn-ak.spotifycdn.com/image/abc") != nil)
        #expect(MediaParsing.allowedArtworkURL("http://i.scdn.co/image/abc") == nil)
        #expect(MediaParsing.allowedArtworkURL("https://evilscdn.co/image/abc") == nil)
        #expect(MediaParsing.allowedArtworkURL("https://example.com/i.scdn.co") == nil)
        #expect(MediaParsing.allowedArtworkURL("file:///etc/passwd") == nil)
        #expect(MediaParsing.allowedArtworkURL("") == nil)
    }

    @Test func scriptsNameTheRightPlayerAndCommand() {
        #expect(MediaScripts.command(.playPause, .spotify) == "tell application \"Spotify\" to playpause")
        #expect(MediaScripts.command(.next, .music) == "tell application \"Music\" to next track")
        #expect(MediaScripts.command(.previous, .music) == "tell application \"Music\" to previous track")
        #expect(MediaScripts.state(.spotify).contains("artwork url of t"))
        #expect(!MediaScripts.state(.music).contains("artwork url"))
    }
}

/// Records every script it is asked to run and answers from a table.
actor FakeScriptRunner: ScriptRunning {
    private(set) var sources: [String] = []
    private var replies: [(match: String, outcome: ScriptOutcome)] = []

    func reply(to match: String, with outcome: ScriptOutcome) {
        replies.insert((match, outcome), at: 0)
    }

    func run(_ source: String) async -> ScriptOutcome {
        sources.append(source)
        return replies.first { source.contains($0.match) }?.outcome ?? .failed
    }
}

@MainActor
final class FakeMediaNotifications: MediaNotificationSource {
    final class Token: ScheduledTask {
        var isCancelled = false
        func cancel() { isCancelled = true }
    }

    private var handlers: [(player: MediaPlayer, token: Token, handler: @MainActor ([AnyHashable: Any]) -> Void)] = []

    var activeObserverCount: Int { handlers.filter { !$0.token.isCancelled }.count }

    func observe(_ player: MediaPlayer, handler: @escaping @MainActor ([AnyHashable: Any]) -> Void) -> ScheduledTask {
        let token = Token()
        handlers.append((player, token, handler))
        return token
    }

    func post(_ player: MediaPlayer, _ info: [AnyHashable: Any]) {
        for entry in handlers where entry.player == player && !entry.token.isCancelled {
            entry.handler(info)
        }
    }
}

@MainActor
@Suite struct MediaViewModelTests {
    @MainActor
    final class Recorder {
        var liveActivities: [Bool] = []
        var running: Set<MediaPlayer> = [.spotify]
    }

    actor Downloads {
        private(set) var urls: [URL] = []
        func record(_ url: URL) { urls.append(url) }
    }

    private let suiteName = "perch.tests.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let scripts = FakeScriptRunner()
    private let notifications = FakeMediaNotifications()
    private let recorder = Recorder()
    private let downloads = Downloads()
    private let sep = "\u{1F}"

    private let playing: [AnyHashable: Any] = [
        "Player State": "Playing", "Name": "Song", "Artist": "Band", "Album": "Record",
    ]

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeModel() -> MediaViewModel {
        let recorder = recorder
        let downloads = downloads
        let context = ModuleContext(
            moduleID: "media",
            defaults: defaults,
            storageDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            scheduler: ManualScheduler(),
            liveActivitySink: { recorder.liveActivities.append($0 != nil) }
        )
        return MediaViewModel(
            context: context,
            scripts: scripts,
            notifications: notifications,
            isRunning: { recorder.running.contains($0) },
            download: { url in
                await downloads.record(url)
                return Data([1, 2, 3])
            }
        )
    }

    private func spotifyReply(_ state: String = "playing", artwork: String = "https://i.scdn.co/image/abc") -> ScriptOutcome {
        .success(text: [state, "Song", "Band", "Record", artwork].joined(separator: sep), data: Data())
    }

    @Test func listeningNeedsNoPermissionAndSendsNoAppleEvents() async {
        let model = makeModel()
        model.activate()
        notifications.post(.spotify, playing)

        #expect(model.track?.title == "Song")
        #expect(model.access == .notRequested)
        #expect(recorder.liveActivities.last == true)
        await model.artworkTask?.value
        #expect(await scripts.sources.isEmpty)
    }

    @Test func stoppingClearsTheTrackAndTheStrip() {
        let model = makeModel()
        model.activate()
        notifications.post(.spotify, playing)
        notifications.post(.spotify, ["Player State": "Stopped"])
        #expect(model.track == nil)
        #expect(recorder.liveActivities.last == false)
    }

    @Test func aPausedPlayerDoesNotReplaceOneThatIsPlaying() {
        let model = makeModel()
        model.activate()
        notifications.post(.spotify, playing)
        notifications.post(.music, ["Player State": "Paused", "Name": "Other"])
        #expect(model.track?.player == .spotify)

        notifications.post(.music, ["Player State": "Playing", "Name": "Other"])
        #expect(model.track?.player == .music)

        notifications.post(.spotify, ["Player State": "Stopped"])
        #expect(model.track?.player == .music)
    }

    @Test func commandsGoToThePlayerThatIsShowing() async {
        let model = makeModel()
        await scripts.reply(to: "to next track", with: .success(text: "", data: Data()))
        model.activate()
        notifications.post(.music, ["Player State": "Playing", "Name": "Other"])

        await model.send(.next)

        #expect(await scripts.sources.first == "tell application \"Music\" to next track")
        #expect(model.access == .granted)
    }

    @Test func withNothingShowingCommandsGoToARunningPlayerOrNowhere() async {
        let model = makeModel()
        model.activate()
        await model.send(.playPause)
        #expect(await scripts.sources == ["tell application \"Spotify\" to playpause"])

        recorder.running = []
        await model.send(.playPause)
        #expect(await scripts.sources.count == 1)
    }

    @Test func aRefusedCommandIsRememberedAsDenied() async {
        await scripts.reply(to: "playpause", with: .denied)
        let model = makeModel()
        model.activate()
        await model.send(.playPause)
        #expect(model.access == .denied)
        #expect(makeModel().access == .denied)
    }

    @Test func refreshAsksOnlyRunningPlayers() async {
        await scripts.reply(to: "tell application \"Spotify\"", with: spotifyReply())
        let model = makeModel()
        model.activate()
        await model.refresh()

        let sources = await scripts.sources
        #expect(sources.contains { $0.contains("\"Spotify\"") })
        #expect(!sources.contains { $0.contains("\"Music\"") })
        #expect(model.track?.title == "Song")
        #expect(model.access == .granted)
    }

    @Test func onceAllowedItRefreshesWhenActivated() async {
        defaults.set("granted", forKey: "module.media.access")
        await scripts.reply(to: "tell application \"Spotify\"", with: spotifyReply("paused"))
        let model = makeModel()
        model.activate()
        await model.refreshTask?.value
        #expect(model.track?.isPlaying == false)
    }

    @Test func spotifyArtworkIsNotDownloadedUnlessTurnedOn() async {
        await scripts.reply(to: "tell application \"Spotify\"", with: spotifyReply())
        let model = makeModel()
        model.activate()
        await model.refresh()
        await model.artworkTask?.value

        #expect(await downloads.urls.isEmpty)
        #expect(model.artworkData == nil)
    }

    @Test func spotifyArtworkIsDownloadedWhenTurnedOn() async {
        await scripts.reply(to: "tell application \"Spotify\"", with: spotifyReply())
        let model = makeModel()
        model.loadsRemoteArtwork = true
        model.activate()
        await model.refresh()
        await model.artworkTask?.value

        #expect(await downloads.urls == [URL(string: "https://i.scdn.co/image/abc")!])
        #expect(model.artworkData == Data([1, 2, 3]))
    }

    @Test func artworkFromAnUnexpectedHostIsNeverDownloaded() async {
        await scripts.reply(to: "tell application \"Spotify\"", with: spotifyReply(artwork: "https://example.com/x.jpg"))
        let model = makeModel()
        model.loadsRemoteArtwork = true
        model.activate()
        await model.refresh()
        await model.artworkTask?.value
        #expect(await downloads.urls.isEmpty)
    }

    @Test func appleMusicArtworkComesFromThePlayerNotTheNetwork() async {
        recorder.running = [.music]
        let reply = ["playing", "Other", "Singer", "LP", ""].joined(separator: sep)
        await scripts.reply(to: "tell application \"Music\"", with: .success(text: reply, data: Data()))
        await scripts.reply(to: "data of artwork", with: .success(text: "", data: Data([9, 9])))
        let model = makeModel()
        model.activate()
        await model.refresh()
        await model.artworkTask?.value

        #expect(model.artworkData == Data([9, 9]))
        #expect(await downloads.urls.isEmpty)
    }

    @Test func deactivatingStopsListeningAndClearsTheStrip() async {
        let model = makeModel()
        model.activate()
        #expect(notifications.activeObserverCount == 2)
        notifications.post(.spotify, playing)

        model.deactivate()
        #expect(notifications.activeObserverCount == 0)
        #expect(recorder.liveActivities.last == false)

        let posts = recorder.liveActivities.count
        model.handleNotification(playing, from: .spotify)
        await model.send(.next)
        #expect(recorder.liveActivities.count == posts)
    }
}
