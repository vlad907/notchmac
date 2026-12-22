import AppKit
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

    @MainActor
    final class Clock {
        var now = Date(timeIntervalSinceReferenceDate: 1_000)
    }

    @MainActor
    final class Opened {
        var players: [MediaPlayer] = []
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
    private let clock = Clock()
    private let scheduler = ManualScheduler()
    private let windows = FakeWindows()
    private let opened = Opened()
    private let page = FakePage()
    private let overlays = FakeOverlays()
    private let screen = SnapScreen(
        frame: CGRect(x: 0, y: 0, width: 1736, height: 1133),
        visibleFrame: CGRect(x: 0, y: 0, width: 1684, height: 1088)
    )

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
        let clock = clock
        let opened = opened
        let screen = screen
        let page = page
        let context = ModuleContext(
            moduleID: "media",
            defaults: defaults,
            storageDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            scheduler: scheduler,
            now: { clock.now },
            overlays: overlays,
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
            },
            windows: windows,
            screens: { [screen] },
            pointer: { CGPoint(x: 868, y: 1100) },
            openPlayer: { opened.players.append($0) },
            makePage: { page }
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
        model.loadsRemoteArtwork = false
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

    // MARK: - Position, seeking, shuffle and repeat

    private func fullReply(_ state: String, position: String, shuffle: String = "false", repeating: String = "true") -> ScriptOutcome {
        .success(
            text: [state, "Song", "Band", "Record", "", position, "200000", shuffle, repeating].joined(separator: sep),
            data: Data()
        )
    }

    @Test func positionAdvancesWhilePlayingAndHoldsWhilePaused() {
        let model = makeModel()
        model.activate()
        var info = playing
        info["Playback Position"] = 30.0
        info["Duration"] = 200_000
        notifications.post(.spotify, info)
        #expect(model.track?.duration == 200)
        #expect(model.position(at: clock.now) == 30)
        #expect(model.position(at: clock.now.addingTimeInterval(12)) == 42)
        #expect(model.position(at: clock.now.addingTimeInterval(500)) == 200)

        // Paused 12 seconds later, with no position in the notification.
        clock.now += 12
        notifications.post(.spotify, ["Player State": "Paused", "Name": "Song", "Artist": "Band", "Album": "Record"])
        #expect(model.track?.duration == 200)
        #expect(model.position(at: clock.now.addingTimeInterval(60)) == 42)
    }

    @Test func aNewTrackStartsFromTheBeginning() {
        let model = makeModel()
        model.activate()
        var info = playing
        info["Playback Position"] = 90.0
        notifications.post(.spotify, info)
        clock.now += 5
        notifications.post(.music, ["Player State": "Playing", "Name": "Other", "Total Time": 180_000])
        #expect(model.position(at: clock.now.addingTimeInterval(3)) == 3)
        #expect(model.track?.duration == 180)
    }

    @Test func askingThePlayerFillsInPositionShuffleAndRepeat() async {
        await scripts.reply(to: "tell application \"Spotify\"", with: fullReply("playing", position: "61,5", shuffle: "true", repeating: "false"))
        let model = makeModel()
        model.activate()
        await model.refresh()
        #expect(model.position(at: clock.now) == 61.5)
        #expect(model.track?.duration == 200)
        #expect(model.shuffle == true)
        #expect(model.repeating == false)
    }

    @Test func seekingMovesThePositionAtOnceAndTellsThePlayer() async {
        await scripts.reply(to: "set player position", with: .success(text: "", data: Data()))
        let model = makeModel()
        model.activate()
        var info = playing
        info["Duration"] = 200_000
        notifications.post(.spotify, info)

        await model.seek(toFraction: 0.25)
        #expect(model.position(at: clock.now) == 50)
        #expect(await scripts.sources == ["tell application \"Spotify\" to set player position to 50.00"])

        await model.seek(toFraction: 7)
        #expect(model.position(at: clock.now) == 200)
    }

    @Test func seekingNeedsAKnownLength() async {
        let model = makeModel()
        model.activate()
        notifications.post(.spotify, playing)
        await model.seek(toFraction: 0.5)
        #expect(await scripts.sources.isEmpty)
    }

    @Test func shuffleAndRepeatToggleAndThenConfirmWithThePlayer() async {
        await scripts.reply(to: "tell application \"Spotify\"", with: fullReply("playing", position: "5", shuffle: "false", repeating: "false"))
        await scripts.reply(to: "set shuffling", with: .success(text: "", data: Data()))
        let model = makeModel()
        model.loadsRemoteArtwork = false
        model.activate()
        await model.refresh()
        #expect(model.shuffle == false)

        await model.send(.toggleShuffle)
        #expect(model.shuffle == true)
        #expect(await scripts.sources.last == "tell application \"Spotify\" to set shuffling to not shuffling")

        // The player has the last word.
        scheduler.advance(by: 1)
        await model.refreshTask?.value
        #expect(model.shuffle == false)
    }

    @Test func afterANotificationItAsksThePlayerOnlyOnceAllowed() async {
        let model = makeModel()
        model.loadsRemoteArtwork = false
        model.activate()
        notifications.post(.spotify, playing)
        scheduler.advance(by: 1)
        #expect(await scripts.sources.isEmpty)

        await scripts.reply(to: "tell application \"Spotify\"", with: fullReply("playing", position: "10"))
        await model.refresh()
        let asked = await scripts.sources.count
        notifications.post(.spotify, playing)
        notifications.post(.spotify, playing)
        scheduler.advance(by: 1)
        await model.refreshTask?.value
        #expect(await scripts.sources.count == asked + 1)
    }

    // MARK: - Docking the player's window

    @Test func dockingOpensThePlayerAndPutsItsWindowUnderTheNotch() {
        let window = FakeWindow(frame: CGRect(x: 50, y: 300, width: 1200, height: 700))
        windows.appWindows["com.spotify.client"] = window
        let model = makeModel()
        model.activate()
        model.dockPlayerWindow()
        #expect(opened.players == [.spotify])
        #expect(windows.applied == [CGRect(x: 458, y: 45, width: 820, height: 600)])
    }

    @Test func dockingWaitsForAWindowThatIsStillOpening() {
        let model = makeModel()
        model.activate()
        notifications.post(.music, ["Player State": "Playing", "Name": "Other"])
        model.dockPlayerWindow()
        #expect(opened.players == [.music])
        #expect(windows.applied.isEmpty)

        scheduler.advance(by: 0.7)
        windows.appWindows["com.apple.Music"] = FakeWindow(frame: .zero)
        scheduler.advance(by: 0.3)
        #expect(windows.applied.count == 1)

        // Nothing further is scheduled once it has been placed.
        let lookups = windows.appLookups
        scheduler.advance(by: 10)
        #expect(windows.appLookups == lookups)
    }

    @Test func dockingGivesUpIfNoWindowEverAppears() {
        let model = makeModel()
        model.activate()
        model.dockPlayerWindow()
        scheduler.advance(by: 60)
        #expect(windows.appLookups == MediaViewModel.dockAttempts)
        #expect(windows.applied.isEmpty)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func withoutAccessibilityDockingJustOpensThePlayerAndAsks() {
        windows.isTrusted = false
        windows.appWindows["com.spotify.client"] = FakeWindow(frame: .zero)
        let model = makeModel()
        model.activate()
        model.dockPlayerWindow()
        #expect(opened.players == [.spotify])
        #expect(windows.trustRequests == 1)
        #expect(windows.appLookups == 0)
        #expect(windows.applied.isEmpty)
    }

    @Test func turningTheModuleOffCancelsAPendingDock() {
        let model = makeModel()
        model.activate()
        model.dockPlayerWindow()
        model.deactivate()
        windows.appWindows["com.spotify.client"] = FakeWindow(frame: .zero)
        scheduler.advance(by: 10)
        #expect(windows.applied.isEmpty)
    }

    // MARK: - Music playing in the drop-down

    private func webState(_ title: String, playing: Bool = true, artwork: String? = "https://i.scdn.co/image/1", position: TimeInterval = 10) -> ScriptState {
        ScriptState(
            track: MediaTrack(player: .spotify, title: title, artist: "Band", album: "Record", isPlaying: playing, duration: 200),
            artworkURL: artwork, position: position, shuffle: true, repeating: false
        )
    }

    @Test func musicInTheDropDownShowsAndIsControlledThere() async {
        recorder.running = []
        let model = makeModel()
        model.activate()
        model.browse()
        #expect(opened.players.isEmpty)
        page.onPlayback?(webState("Web song"))
        #expect(model.track?.title == "Web song")
        #expect(model.isFromWeb && model.controlAccess == .granted)
        #expect(model.shuffle == true)
        #expect(model.position(at: clock.now) == 10)
        #expect(recorder.liveActivities.last == true)
        await model.artworkTask?.value
        #expect(await downloads.urls.map(\.absoluteString) == ["https://i.scdn.co/image/1"])

        await model.send(.playPause)
        await model.send(.next)
        await model.seek(toFraction: 0.5)
        #expect(page.commands == [.playPause, .next])
        #expect(page.seeks == [100])
        // A script would launch the app.
        #expect(await scripts.sources.isEmpty)
    }

    @Test func aCoverThatArrivesLateIsStillShown() async {
        recorder.running = []
        let model = makeModel()
        model.activate()
        model.browse()
        page.onPlayback?(webState("Web song", artwork: nil))
        await model.artworkTask?.value
        #expect(await downloads.urls.isEmpty)
        page.onPlayback?(webState("Web song"))
        await model.artworkTask?.value
        #expect(await downloads.urls.count == 1)
        #expect(await scripts.sources.isEmpty)
    }

    @Test func whicheverIsPlayingIsShown() {
        let model = makeModel()
        model.activate()
        model.browse()
        notifications.post(.spotify, playing)
        // Paused in the page: the app, which is playing, stays.
        page.onPlayback?(webState("Web song", playing: false))
        #expect(model.track?.title == "Song" && !model.isFromWeb)
        page.onPlayback?(nil)
        #expect(model.track?.title == "Song")

        page.onPlayback?(webState("Web song"))
        #expect(model.isFromWeb)
        // The app stopping does not clear what the page plays.
        notifications.post(.spotify, ["Player State": "Stopped"])
        #expect(model.track?.title == "Web song")
        page.onPlayback?(webState("Web song", playing: false))
        notifications.post(.spotify, playing)
        #expect(model.track?.title == "Song" && !model.isFromWeb)
    }

    @Test func theTrackGoesWhenThePageDoes() {
        let model = makeModel()
        model.activate()
        model.browse()
        page.onPlayback?(webState("Web song"))
        model.deactivate()
        #expect(model.track == nil && !model.isFromWeb)
        #expect(recorder.liveActivities.last == false)
    }

    @Test func reportsFromThePageAreChecked() {
        #expect(SpotifyBridge.state(from: NSNull()) == nil)
        #expect(SpotifyBridge.state(from: ["title": ""]) == nil)
        #expect(SpotifyBridge.state(from: ["title": 5]) == nil)
        let odd = SpotifyBridge.state(from: [
            "title": String(repeating: "x", count: 9_000), "position": -4.0, "duration": Double.infinity, "playing": "yes",
        ] as [String: Any])
        #expect(odd?.track.title.count == 500)
        #expect(odd?.position == nil && odd?.track.duration == nil && odd?.track.isPlaying == false)
    }

    @Test func scriptsForSeekingAndToggles() {
        #expect(MediaScripts.seek(.music, to: 12.5) == "tell application \"Music\" to set player position to 12.50")
        #expect(MediaScripts.seek(.spotify, to: -3) == "tell application \"Spotify\" to set player position to 0.00")
        #expect(MediaScripts.command(.toggleShuffle, .music).contains("shuffle enabled"))
        #expect(MediaScripts.command(.toggleRepeat, .music).contains("song repeat"))
        #expect(MediaScripts.command(.toggleRepeat, .spotify) == "tell application \"Spotify\" to set repeating to not repeating")
    }

    @Test func clockAndFractionFormatting() {
        #expect(MediaProgressBar.clock(187.9) == "3:07")
        #expect(MediaProgressBar.clock(5, prefix: "-") == "-0:05")
        #expect(MediaProgressBar.clock(nil) == "--:--")
        #expect(MediaProgressBar.fraction(position: 50, duration: 200) == 0.25)
        #expect(MediaProgressBar.fraction(position: 500, duration: 200) == 1)
        #expect(MediaProgressBar.fraction(position: nil, duration: 200) == 0)
    }
}

@MainActor
final class FakePage: SpotifyPage {
    let view = NSView()
    var onStatus: ((SpotifyPageStatus) -> Void)?
    var onPlayback: ((ScriptState?) -> Void)?
    var commands: [MediaCommand] = []
    var seeks: [TimeInterval] = []
    var loads = 0, reloads = 0
    func send(_ command: MediaCommand) { commands.append(command) }
    func seek(to seconds: TimeInterval) { seeks.append(seconds) }
    var isPlaying = false
    var isClosed = false
    func load() { loads += 1 }
    func reload() { reloads += 1 }
    func goBack() {}
    func isPlayingAudio() async -> Bool { isPlaying }
    func close() { isClosed = true }
}

@MainActor
@Suite struct SpotifyBrowserTests {
    @MainActor
    final class Pages { var made: [FakePage] = [] }

    private let scheduler = ManualScheduler()
    private let overlays = FakeOverlays()
    private let pages = Pages()
    private let screen = SnapScreen(
        frame: CGRect(x: 0, y: 0, width: 1736, height: 1133),
        visibleFrame: CGRect(x: 0, y: 0, width: 1736, height: 1088)
    )

    private func makeBrowser() -> SpotifyBrowser {
        let pages = pages
        let context = ModuleContext(
            moduleID: "media", defaults: UserDefaults(suiteName: "perch.tests.browser")!,
            storageDirectory: FileManager.default.temporaryDirectory, scheduler: scheduler,
            overlays: overlays, liveActivitySink: { _ in }
        )
        return SpotifyBrowser(context: context) {
            let page = FakePage()
            pages.made.append(page)
            return page
        }
    }

    @Test func nothingLoadsUntilOpenedAndReopeningKeepsThePage() {
        let browser = makeBrowser()
        #expect(pages.made.isEmpty)
        browser.open(on: screen)
        #expect(browser.isOpen && overlays.isShowing)
        browser.close()
        #expect(!browser.isOpen && !overlays.isShowing)
        scheduler.advance(by: 60)
        browser.open(on: screen)
        #expect(pages.made.count == 1)
        #expect(pages.made[0].loads == 1)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func aClosedPageIsReleasedUnlessItIsPlaying() async {
        let browser = makeBrowser()
        browser.open(on: screen)
        // Never while it is open.
        await browser.releaseIfQuiet()
        #expect(browser.page != nil)

        browser.close()
        pages.made[0].isPlaying = true
        await browser.releaseIfQuiet()
        #expect(browser.page != nil)
        pages.made[0].isPlaying = false
        await browser.releaseIfQuiet()
        #expect(browser.page == nil && pages.made[0].isClosed)
    }

    @Test func aFailedPageIsTriedAgainWhenReopened() {
        let browser = makeBrowser()
        browser.open(on: screen)
        pages.made[0].onStatus?(SpotifyPageStatus(error: "offline"))
        browser.close()
        browser.open(on: screen)
        #expect(pages.made[0].reloads == 1)
    }

    @Test func turningTheModuleOffFreesEverything() {
        let browser = makeBrowser()
        browser.open(on: screen)
        browser.shutDown()
        #expect(pages.made[0].isClosed && browser.page == nil)
        #expect(!overlays.isShowing)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func withoutANotchItSaysSo() {
        overlays.contentRect = nil
        let browser = makeBrowser()
        #expect(!browser.open(on: screen))
        #expect(!browser.isOpen)
    }

    @Test func itFitsSmallScreens() {
        #expect(SpotifyBrowser.size(for: screen) == CGSize(width: 1000, height: 680))
        let small = SnapScreen(frame: CGRect(x: 0, y: 0, width: 1000, height: 700), visibleFrame: CGRect(x: 0, y: 0, width: 1000, height: 660))
        #expect(SpotifyBrowser.size(for: small) == CGSize(width: 800, height: 495))
    }

    @Test func onlySpotifyAndItsSignInPagesLoadInside() {
        func go(_ address: String, main: Bool = true) -> SpotifyWeb.Destination {
            SpotifyWeb.destination(for: URL(string: address), isMainFrame: main)
        }
        #expect(go("https://open.spotify.com/playlist/1") == .here)
        #expect(go("https://accounts.spotify.com/login") == .here)
        #expect(go("https://accounts.google.com/o/oauth2") == .here)
        #expect(go("https://notspotify.com") == .browser)
        #expect(go("https://spotify.com.example.com") == .browser)
        #expect(go("http://open.spotify.com") == .blocked)
        #expect(go("spotify:track:1") == .blocked)
        #expect(go("file:///etc/hosts", main: false) == .blocked)
        #expect(go("https://www.google.com/recaptcha", main: false) == .here)
    }
}

@MainActor
@Suite struct EqualizerBarsTests {
    @Test func barsMoveOnlyWhilePlayingAndOnScreen() {
        let bars = EqualizerLayerView()
        let all = EqualizerLayerView.barCount
        bars.update(colors: [.orange], isPlaying: true, moves: true)
        #expect(bars.animatedBarCount == 0)

        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 50, height: 50), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(bars)
        #expect(bars.animatedBarCount == all)

        bars.update(colors: [.orange], isPlaying: false, moves: true)
        #expect(bars.animatedBarCount == 0)
        bars.update(colors: [.orange], isPlaying: true, moves: true)
        #expect(bars.animatedBarCount == all)
        // Reduce Motion.
        bars.update(colors: [.orange], isPlaying: true, moves: false)
        #expect(bars.animatedBarCount == 0)
        bars.removeFromSuperview()
        #expect(bars.animatedBarCount == 0)
    }

    @Test func loopsHaveNoSeamAndStayInBounds() {
        for pattern in EqualizerLayerView.patterns {
            #expect(pattern.heights.first == pattern.heights.last)
            #expect(pattern.heights.allSatisfy { $0 >= 1.5 && $0 <= EqualizerLayerView.size.height })
        }
    }

    @Test func barsBlendFromOneColourToTheNext() {
        let bars = EqualizerLayerView()
        bars.update(colors: [NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1), NSColor(srgbRed: 0, green: 0, blue: 1, alpha: 1)], isPlaying: true, moves: true)
        #expect(Set(bars.barColors).count == EqualizerLayerView.barCount)
    }
}

@Suite struct MediaPaletteTests {
    /// Vertical stripes, with widths out of 10.
    private func cover(_ stripes: [(NSColor, Int)]) -> NSImage {
        let context = CGContext(
            data: nil, width: 100, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        var x = 0
        for (color, width) in stripes {
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: x, y: 0, width: width * 10, height: 100))
            x += width * 10
        }
        return NSImage(cgImage: context.makeImage()!, size: CGSize(width: 100, height: 100))
    }

    private func rgb(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
        NSColor(srgbRed: red, green: green, blue: blue, alpha: 1)
    }

    @Test func picksTheTwoColoursThatStandOut() throws {
        let colors = MediaColor.palette(of: cover([(rgb(0.02, 0.02, 0.02), 4), (rgb(0.9, 0.1, 0.1), 4), (rgb(0.1, 0.8, 0.2), 2)]))
        try #require(colors.count == 2)
        #expect(colors[0].redComponent > colors[0].greenComponent)
        #expect(colors[1].greenComponent > colors[1].redComponent)
    }

    @Test func darkCoversStillReadOnBlack() {
        for color in [rgb(0.05, 0.05, 0.3), rgb(0.25, 0.05, 0.05), rgb(0.2, 0.05, 0.3)] {
            let colors = MediaColor.palette(of: cover([(color, 10)]))
            #expect(colors.count == 2)
            #expect(colors.allSatisfy { MediaColor.luminance($0) >= 0.39 })
        }
    }

    @Test func blackAndWhiteCoversGiveGreys() {
        let colors = MediaColor.palette(of: cover([(rgb(0, 0, 0), 5), (rgb(1, 1, 1), 5)]))
        #expect(colors.count == 2)
        #expect(colors.allSatisfy { $0.redComponent == $0.blueComponent })
    }
}

/// Runs the page script in WebKit against a stand-in page, with no network.
/// Slow and in need of a window server, so only on request: `PERCH_WEB_TEST=1`.
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PERCH_WEB_TEST"] != nil))
struct SpotifyBridgeTests {
    private static let html = """
    <button data-testid="control-button-shuffle" aria-checked="false"
      onclick="this.setAttribute('aria-checked','true')">s</button>
    <script>
    // Ten seconds of near-silence as a WAV file, in an element that is never attached.
    const n = 80000, b = new Uint8Array(44 + n), v = new DataView(b.buffer);
    const w = (o, t) => [...t].forEach((c, i) => b[o + i] = c.charCodeAt(0));
    w(0,"RIFF"); v.setUint32(4,36+n,true); w(8,"WAVEfmt "); v.setUint32(16,16,true); v.setUint16(20,1,true); v.setUint16(22,1,true);
    v.setUint32(24,8000,true); v.setUint32(28,8000,true); v.setUint16(32,1,true); v.setUint16(34,8,true); w(36,"data"); v.setUint32(40,n,true);
    b.fill(128, 44);
    const audio = document.createElement("audio");
    audio.src = URL.createObjectURL(new Blob([b], { type: "audio/wav" }));
    const song = t => navigator.mediaSession.metadata = new MediaMetadata({ title: t, artist: "Band", album: "Record",
      artwork: [{ src: "https://i.scdn.co/image/small" }, { src: "https://i.scdn.co/image/large" }] });
    navigator.mediaSession.setActionHandler("play", () => audio.play());
    navigator.mediaSession.setActionHandler("pause", () => audio.pause());
    navigator.mediaSession.setActionHandler("nexttrack", () => song("Second"));
    navigator.mediaSession.setActionHandler("seekto", d => audio.currentTime = d.seekTime);
    song("First"); audio.play();
    </script>
    """

    @Test func reportsAndObeys() async throws {
        let page = SpotifyWebPage(dataStore: .nonPersistent())
        let window = NSWindow(contentRect: CGRect(x: -3000, y: 0, width: 400, height: 300), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView?.addSubview(page.view)
        window.orderFrontRegardless()
        var states: [ScriptState?] = []
        page.onPlayback = { states.append($0) }
        func until(_ what: String, _ test: (ScriptState?) -> Bool) async throws {
            for _ in 0..<60 {
                if let last = states.last, test(last) { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            Issue.record("never happened: \(what), last \(String(describing: states.last))")
        }
        page.web.loadHTMLString(Self.html, baseURL: SpotifyWeb.home)
        try await until("playing") { $0?.track.title == "First" && $0?.track.isPlaying == true }
        #expect(states.last??.artworkURL == "https://i.scdn.co/image/large")
        #expect(states.last??.track.duration == 10)
        #expect(states.last??.shuffle == false)
        page.send(.toggleShuffle)
        try await until("shuffle") { $0?.shuffle == true }

        // Closing the drop-down takes the page off screen; it must carry on.
        page.view.removeFromSuperview()
        let count = states.count
        try await Task.sleep(for: .seconds(2))
        #expect(await page.isPlayingAudio())
        #expect(states.count == count)
        page.send(.playPause)
        try await until("paused") { $0?.track.isPlaying == false }
        page.send(.playPause)
        try await until("resumed") { $0?.track.isPlaying == true }
        page.seek(to: 7)
        try await until("seek") { ($0?.position ?? 0) >= 6.9 }
        page.send(.next)
        try await until("next") { $0?.track.title == "Second" }
        page.close()
        window.close()
    }
}
