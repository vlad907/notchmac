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

/// The web page behind the drop-down. A protocol so the drop-down can be tested
/// without loading anything.
@MainActor
protocol SpotifyPage: AnyObject {
    var view: NSView { get }
    var onStatus: ((SpotifyPageStatus) -> Void)? { get set }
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
/// is kept by WebKit in Perch's own storage, and Perch never reads it.
@MainActor
final class SpotifyWebPage: NSObject, SpotifyPage, WKNavigationDelegate, WKUIDelegate {
    private let web: WKWebView
    private var observations: [NSKeyValueObservation] = []
    private var status = SpotifyPageStatus()

    var view: NSView { web }
    var onStatus: ((SpotifyPageStatus) -> Void)?

    override init() {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .default()
        // Spotify turns away browsers it does not recognise. This is Safari's
        // engine, and this is how Safari names itself.
        let version = ProcessInfo.processInfo.operatingSystemVersion.majorVersion
        configuration.applicationNameForUserAgent = "Version/\(version).0 Safari/605.1.15"
        web = WKWebView(frame: .zero, configuration: configuration)
        super.init()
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

    func isPlayingAudio() async -> Bool { await web.requestMediaPlaybackState() == .playing }

    func close() {
        observations = []
        onStatus = nil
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
        page?.close()
        page = nil
        status = SpotifyPageStatus()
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
