import AppKit
import SwiftUI

/// The Settings window. Unlike the notch panel this is an ordinary window that
/// activates the app and takes keyboard focus. Its view tree is released when
/// the window closes.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let makeView: () -> AnyView
    private var window: NSWindow?

    init(makeView: @escaping () -> AnyView) {
        self.makeView = makeView
    }

    func show() {
        if window == nil {
            let hosting = NSHostingController(rootView: makeView())
            let window = NSWindow(contentViewController: hosting)
            window.title = "\(PerchInfo.name) Settings"
            window.styleMask = [.titled, .closable, .miniaturizable]
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window?.contentViewController = nil
        window = nil
    }
}
