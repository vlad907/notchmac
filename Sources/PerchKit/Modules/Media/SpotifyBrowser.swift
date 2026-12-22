import AppKit
import Carbon.HIToolbox
import SwiftUI
import WebKit
import os

private let browserLog = Logger(subsystem: "app.perch.Perch", category: "browser")

/// Where links in the Spotify web player may lead.
enum SpotifyWeb {
    static let home = URL(string: "https://open.spotify.com/")!

    enum Destination: Equatable {
        /// Loads in the drop-down.
        case here
        /// Opens in the default browser.
        case browser
        case blocked
    }

    /// Besides Spotify itself, only the sign-in pages it offers load in the
    /// drop-down, so it cannot turn into a general browser without an address bar.
    private static let signInHosts = ["accounts.google.com", "appleid.apple.com", "www.facebook.com", "m.facebook.com"]

    static func destination(for url: URL?, isMainFrame: Bool) -> Destination {
        guard let url, let scheme = url.scheme?.lowercased() else { return .blocked }
        // Frames inside a page (its player, captchas, cookie notices) are the page's business.
        if !isMainFrame { return ["https", "about", "blob", "data"].contains(scheme) ? .here : .blocked }
        // Also stops "spotify:" links, which would throw the user into the app.
        guard scheme == "https", let host = url.host()?.lowercased() else { return .blocked }
        if host == "spotify.com" || host.hasSuffix(".spotify.com") || signInHosts.contains(host) { return .here }
        return .browser
    }
}

/// Lets Perch show and control music that the web player itself is playing.
///
/// Websites describe what they are playing to the system through the standard
/// Media Session interface. The script listens in on that, and on the audio
/// element, and passes on the song, artwork and position when they change. It
/// says nothing while the page is only controlling another device, such as the
/// Spotify app, because that reports for itself.
enum SpotifyBridge {
    static let messageName = "perch"
    static let host = "open.spotify.com"

    static let script = #"""
    (() => {
      if (location.hostname !== "open.spotify.com" || window.__perch) return;
      const elements = new Set(), handlers = {};
      let place = null, timer = null, last = null;
      const session = navigator.mediaSession;
      const byID = id => document.querySelector(`[data-testid="${id}"]`);

      // The element with the music, not a silent looping cover video.
      const main = () => {
        const all = [...elements];
        return all.find(e => e.mediaKeys && !e.paused) || all.find(e => !(e.muted && e.loop) && !e.paused)
          || all.find(e => e.mediaKeys) || all.find(e => !(e.muted && e.loop)) || null;
      };
      const timing = element => {
        if (place && place.duration > 0) {
          const passed = element.paused ? 0 : (performance.now() - place.at) / 1000 * place.rate;
          return { position: place.position + passed, duration: place.duration };
        }
        const range = document.querySelector('[data-testid="playback-progressbar"] input[type="range"]');
        if (range && Number(range.max) > 0) {
          const unit = Number(range.max) > 36000 ? 1000 : 1;
          return { position: Number(range.value) / unit, duration: Number(range.max) / unit };
        }
        return { position: element.currentTime, duration: isFinite(element.duration) ? element.duration : 0 };
      };
      const checked = id => {
        const value = byID(id)?.getAttribute("aria-checked");
        return value == null ? null : value !== "false";
      };
      const report = () => {
        timer = null;
        const element = main(), song = session?.metadata;
        let state = null;
        if (element && song && song.title) {
          const art = [...(song.artwork || [])].map(a => a.src);
          state = { title: song.title, artist: song.artist, album: song.album, artwork: art[art.length - 1] || "",
                    playing: !element.paused, shuffle: checked("control-button-shuffle"),
                    repeat: checked("control-button-repeat"), ...timing(element) };
        }
        // Position moves by itself; only a jump is news.
        const key = JSON.stringify({ ...state, position: 0 });
        const now = performance.now();
        const expected = last && last.position + (last.playing ? (now - last.at) / 1000 : 0);
        if (last && last.key === key && (!state || Math.abs(state.position - expected) < 1.5)) return;
        last = { key, at: now, position: state ? state.position : 0, playing: !!state && state.playing };
        window.webkit.messageHandlers.perch.postMessage(state);
      };
      const soon = (delay = 200) => { if (!timer) timer = setTimeout(report, delay); };

      const play = HTMLMediaElement.prototype.play;
      HTMLMediaElement.prototype.play = function () {
        if (!elements.has(this)) {
          elements.add(this);
          for (const name of ["play", "playing", "pause", "ended", "seeked", "durationchange", "emptied"])
            this.addEventListener(name, () => soon());
        }
        return play.apply(this, arguments);
      };
      if (session) {
        const proto = MediaSession.prototype;
        const metadata = Object.getOwnPropertyDescriptor(proto, "metadata");
        if (metadata && metadata.set) Object.defineProperty(proto, "metadata", {
          ...metadata, set(value) { metadata.set.call(this, value); place = null; soon(); }
        });
        const setHandler = proto.setActionHandler;
        proto.setActionHandler = function (action, handler) { handlers[action] = handler; return setHandler.apply(this, arguments); };
        const setPlace = proto.setPositionState;
        if (setPlace) proto.setPositionState = function (state) {
          place = state && state.duration ? { duration: state.duration, position: state.position || 0,
                                              rate: state.playbackRate || 1, at: performance.now() } : null;
          soon();
          return setPlace.apply(this, arguments);
        };
      }
      // Shuffle and repeat change with a click and announce nothing.
      document.addEventListener("click", () => setTimeout(() => soon(), 500), true);

      const press = (action, id) => {
        if (handlers[action]) handlers[action]({ action }); else byID(id)?.click();
      };
      window.__perch = {
        send(command) {
          const element = main();
          switch (command) {
            case "playPause": press(element && !element.paused ? "pause" : "play", "control-button-playpause"); break;
            case "next": press("nexttrack", "control-button-skip-forward"); break;
            case "previous": press("previoustrack", "control-button-skip-back"); break;
            case "toggleShuffle": byID("control-button-shuffle")?.click(); break;
            case "toggleRepeat": byID("control-button-repeat")?.click(); break;
          }
          setTimeout(() => soon(), 500);
        },
        seek(seconds) {
          if (handlers.seekto) handlers.seekto({ action: "seekto", seekTime: seconds });
          setTimeout(() => soon(), 500);
        }
      };
    })();
    """#

    /// Reads a report from the script. The page is a website, so nothing about
    /// its contents is taken for granted. `nil` means nothing is playing there.
    static func state(from body: Any) -> ScriptState? {
        guard let body = body as? [String: Any] else { return nil }
        func text(_ key: String) -> String { String((body[key] as? String ?? "").prefix(500)) }
        func seconds(_ key: String) -> TimeInterval? {
            guard let value = (body[key] as? NSNumber)?.doubleValue, value.isFinite, value >= 0 else { return nil }
            return value
        }
        let title = text("title")
        guard !title.isEmpty else { return nil }
        let track = MediaTrack(
            player: .spotify, title: title, artist: text("artist"), album: text("album"),
            isPlaying: body["playing"] as? Bool ?? false,
            duration: seconds("duration").flatMap { $0 > 0 ? $0 : nil }
        )
        return ScriptState(
            track: track, artworkURL: text("artwork").isEmpty ? nil : text("artwork"),
            position: seconds("position"), shuffle: body["shuffle"] as? Bool, repeating: body["repeat"] as? Bool
        )
    }
}

/// The web page behind the drop-down. A protocol so the drop-down can be tested
/// without loading anything.
@MainActor
protocol SpotifyPage: AnyObject {
    var view: NSView { get }
    var onStatus: ((SpotifyPageStatus) -> Void)? { get set }
    /// Called when what the page itself is playing changes.
    var onPlayback: ((ScriptState?) -> Void)? { get set }
    func send(_ command: MediaCommand)
    func seek(to seconds: TimeInterval)
    func load()
    func reload()
    func goBack()
    func isPlayingAudio() async -> Bool
    func close()
}

struct SpotifyPageStatus: Equatable {
    var isLoading = false
    var canGoBack = false
    var error: String?
}

/// Spotify's own web player. The user signs in on Spotify's page; the session
/// is kept by WebKit in Perch's own storage, and Perch never reads it. All that
/// Perch takes from the page is what is playing (see `SpotifyBridge`).
@MainActor
final class SpotifyWebPage: NSObject, SpotifyPage, WKNavigationDelegate, WKUIDelegate {
    /// Passes messages on without keeping the page alive.
    private final class Receiver: NSObject, WKScriptMessageHandler {
        weak var page: SpotifyWebPage?

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.frameInfo.isMainFrame, message.frameInfo.securityOrigin.host == SpotifyBridge.host else { return }
            page?.onPlayback?(SpotifyBridge.state(from: message.body))
        }
    }

    let web: WKWebView
    private var observations: [NSKeyValueObservation] = []
    private var status = SpotifyPageStatus()

    var view: NSView { web }
    var onStatus: ((SpotifyPageStatus) -> Void)?
    var onPlayback: ((ScriptState?) -> Void)?

    init(dataStore: WKWebsiteDataStore? = nil) {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = dataStore ?? .default()
        // Perch's play button is not a click inside the page.
        configuration.mediaTypesRequiringUserActionForPlayback = []
        // Still answers Perch's buttons while it is closed.
        configuration.preferences.inactiveSchedulingPolicy = .throttle
        let receiver = Receiver()
        configuration.userContentController.add(receiver, name: SpotifyBridge.messageName)
        configuration.userContentController.addUserScript(WKUserScript(
            source: SpotifyBridge.script, injectionTime: .atDocumentStart, forMainFrameOnly: true
        ))
        // Spotify turns away browsers it does not recognise. This is Safari's
        // engine, and this is how Safari names itself.
        let version = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        configuration.applicationNameForUserAgent = "Version/\(version).0 Safari/605.1.15"
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
        receiver.page = self
        web.navigationDelegate = self
        web.uiDelegate = self
        web.allowsBackForwardNavigationGestures = true
        web.underPageBackgroundColor = .black
        observations = [
            web.observe(\.isLoading) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.update { $0.isLoading = web.isLoading } }
            },
            web.observe(\.canGoBack) { [weak self] web, _ in
                MainActor.assumeIsolated { self?.update { $0.canGoBack = web.canGoBack } }
            },
        ]
    }

    func load() { web.load(URLRequest(url: SpotifyWeb.home)) }

    func reload() {
        update { $0.error = nil }
        if web.url == nil { load() } else { web.reload() }
    }

    func goBack() { web.goBack() }

    func send(_ command: MediaCommand) {
        web.evaluateJavaScript("window.__perch?.send('\(command.rawValue)')")
    }

    func seek(to seconds: TimeInterval) {
        web.evaluateJavaScript("window.__perch?.seek(\(max(0, seconds)))")
    }

    func isPlayingAudio() async -> Bool { await web.requestMediaPlaybackState() == .playing }

    func close() {
        observations = []
        onStatus = nil
        onPlayback = nil
        web.configuration.userContentController.removeAllScriptMessageHandlers()
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        web.removeFromSuperview()
    }

    private func update(_ edit: (inout SpotifyPageStatus) -> Void) {
        let old = status
        edit(&status)
        if status != old { onStatus?(status) }
    }

    // MARK: - Navigation

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        switch SpotifyWeb.destination(for: action.request.url, isMainFrame: action.targetFrame?.isMainFrame ?? true) {
        case .here:
            return .allow
        case .browser:
            // Only a click may open the user's browser, not a script.
            if action.navigationType == .linkActivated, let url = action.request.url { NSWorkspace.shared.open(url) }
            return .cancel
        case .blocked:
            return .cancel
        }
    }

    /// Links that ask for a new window load here instead, if they are allowed to.
    func webView(
        _ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration,
        for action: WKNavigationAction, windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if SpotifyWeb.destination(for: action.request.url, isMainFrame: true) == .here { webView.load(action.request) }
        return nil
    }

    func webView(
        _ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
        initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType
    ) async -> WKPermissionDecision {
        .deny
    }

    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        update { $0.error = nil }
        // A new page has not started playing anything yet.
        onPlayback?(nil)
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        let error = error as NSError
        // Cancelled, or handed to the browser: not failures.
        if error.domain == NSURLErrorDomain, error.code == NSURLErrorCancelled { return }
        if error.domain == "WebKitErrorDomain", error.code == 102 { return }
        browserLog.error("page failed to load: \(error.localizedDescription)")
        update { $0.error = error.localizedDescription }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        update { $0.error = "The page stopped working." }
        onPlayback?(nil)
    }
}

/// The Spotify drop-down under the notch.
///
/// The page is created when first opened. After closing it is kept for a while,
/// so that reopening is instant and picks up where it was, then released to
/// give its memory back, unless it is playing music itself.
@MainActor
final class SpotifyBrowser: ObservableObject {
    @Published private(set) var isOpen = false
    @Published private(set) var status = SpotifyPageStatus()
    /// Stays up when the user clicks elsewhere.
    @Published var isPinned = false

    static let keepAfterClosing: TimeInterval = 600
    static let maxSize = CGSize(width: 1000, height: 680)

    private let context: ModuleContext
    private let makePage: @MainActor () -> SpotifyPage
    private(set) var page: SpotifyPage?
    private var release: ScheduledTask?
    /// Opens the desktop app's window instead.
    var openInApp: () -> Void = {}
    /// Told what the page itself is playing.
    var onPlayback: (ScriptState?) -> Void = { _ in }

    init(context: ModuleContext, makePage: @escaping @MainActor () -> SpotifyPage = { SpotifyWebPage() }) {
        self.context = context
        self.makePage = makePage
    }

    /// As large as is useful, leaving some of the screen visible around it.
    static func size(for screen: SnapScreen) -> CGSize {
        CGSize(
            width: min(maxSize.width, (screen.visibleFrame.width * 0.8).rounded()),
            height: min(maxSize.height, (screen.visibleFrame.height * 0.75).rounded())
        )
    }

    /// Returns false if there is no notch to show it in.
    @discardableResult
    func open(on screen: SnapScreen) -> Bool {
        release?.cancel()
        release = nil
        if page == nil {
            let page = makePage()
            page.onStatus = { [weak self] in self?.status = $0 }
            page.onPlayback = { [weak self] in self?.onPlayback($0) }
            self.page = page
            page.load()
        } else if status.error != nil {
            page?.reload()
        }
        let overlay = NotchOverlay(
            id: context.moduleID,
            contentSize: Self.size(for: screen),
            keyboard: .init(
                onKey: { [weak self] in self?.handle($0) ?? false },
                onFocusLost: { [weak self] in
                    guard let self, !self.isPinned else { return }
                    self.close()
                }
            )
        ) {
            SpotifyBrowserView(browser: self)
        }
        let centre = CGPoint(x: screen.frame.midX, y: screen.frame.midY)
        isOpen = context.overlays?.presentOverlay(overlay, at: centre) != nil
        if !isOpen { scheduleRelease() }
        return isOpen
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        context.overlays?.dismissOverlay(id: context.moduleID)
        scheduleRelease()
    }

    /// Closes and frees everything at once.
    func shutDown() {
        close()
        release?.cancel()
        release = nil
        discard()
    }

    private func discard() {
        guard let page else { return }
        page.close()
        self.page = nil
        status = SpotifyPageStatus()
        onPlayback(nil)
    }

    private func scheduleRelease() {
        release?.cancel()
        release = context.scheduler.schedule(after: Self.keepAfterClosing) { [weak self] in
            Task { [weak self] in await self?.releaseIfQuiet() }
        }
    }

    func releaseIfQuiet() async {
        guard !isOpen, let page else { return }
        let isPlaying = await page.isPlayingAudio()
        guard !isOpen, self.page === page else { return }
        if isPlaying { scheduleRelease() } else { discard() }
    }

    /// Perch has no menu bar menus, which is where the editing shortcuts
    /// normally come from, so they are sent to the page from here.
    private func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if Int(event.keyCode) == kVK_Escape, flags.isEmpty {
            close()
            return true
        }
        guard flags == .command || flags == [.command, .shift] else { return false }
        let action: Selector
        switch (event.charactersIgnoringModifiers?.lowercased(), flags.contains(.shift)) {
        case ("w", false):
            close()
            return true
        case ("r", false):
            page?.reload()
            return true
        case ("x", false): action = #selector(NSText.cut(_:))
        case ("c", false): action = #selector(NSText.copy(_:))
        case ("v", false): action = #selector(NSText.paste(_:))
        case ("a", false): action = #selector(NSText.selectAll(_:))
        case ("z", false): action = Selector(("undo:"))
        case ("z", true): action = Selector(("redo:"))
        default: return false
        }
        return NSApp.sendAction(action, to: nil, from: nil)
    }
}

private struct SpotifyPageView: NSViewRepresentable {
    let page: SpotifyPage

    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        attach(to: container)
        return container
    }

    func updateNSView(_ container: NSView, context: Context) {
        if page.view.superview == nil { attach(to: container) }
    }

    private func attach(to container: NSView) {
        page.view.frame = container.bounds
        page.view.autoresizingMask = [.width, .height]
        container.addSubview(page.view)
    }
}

struct SpotifyBrowserView: View {
    @ObservedObject var browser: SpotifyBrowser
    @Environment(\.perchAccent) private var accent

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 6) {
                button("chevron.left", "Back") { browser.page?.goBack() }
                    .disabled(!browser.status.canGoBack)
                    .opacity(browser.status.canGoBack ? 1 : 0.35)
                button("arrow.clockwise", "Reload") { browser.page?.reload() }
                Text("Spotify")
                    .font(DesignTokens.titleFont)
                    .foregroundStyle(DesignTokens.textPrimary)
                    .padding(.leading, 4)
                if browser.status.isLoading {
                    ProgressView().controlSize(.small).scaleEffect(0.7)
                }
                Spacer(minLength: 0)
                Button("Open in app") { browser.openInApp() }
                    .buttonStyle(PerchButtonStyle(prominent: false))
                    .help("Show the Spotify app's own window under the notch instead")
                button(browser.isPinned ? "pin.fill" : "pin", browser.isPinned ? "Close when I click elsewhere" : "Keep open") {
                    browser.isPinned.toggle()
                }
                .foregroundStyle(browser.isPinned ? accent : DesignTokens.textPrimary)
                button("xmark", "Close") { browser.close() }
            }

            ZStack {
                if let page = browser.page { SpotifyPageView(page: page) }
                if let error = browser.status.error {
                    VStack(spacing: 10) {
                        Text("Spotify could not be loaded")
                            .font(DesignTokens.titleFont)
                            .foregroundStyle(DesignTokens.textPrimary)
                        Text(error)
                            .font(DesignTokens.bodyFont)
                            .foregroundStyle(DesignTokens.textSecondary)
                            .multilineTextAlignment(.center)
                        Button("Try again") { browser.page?.reload() }
                            .buttonStyle(PerchButtonStyle(prominent: true))
                    }
                    .padding(24)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color.black)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
    }

    private func button(_ systemImage: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 26, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
