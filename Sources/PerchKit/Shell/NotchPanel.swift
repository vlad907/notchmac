import AppKit
import SwiftUI

/// The window that draws the notch. Borderless, floats above the menu bar,
/// present on every Space including other apps' full-screen Spaces, and never
/// activates Perch or takes focus from the frontmost app unless a text field
/// inside it is clicked.
final class NotchPanel: NSPanel {
    init() {
        super.init(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = true
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .none
    }

    /// While an overlay uses the keyboard, it gets key presses before anything else.
    var keyHandler: ((NSEvent) -> Bool)?
    var onResignKey: (() -> Void)?

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, let keyHandler, keyHandler(event) { return }
        super.sendEvent(event)
    }

    /// Combinations with ⌘ arrive here instead of through `sendEvent`.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if event.type == .keyDown, let keyHandler, keyHandler(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    override func resignKey() {
        super.resignKey()
        onResignKey?()
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// AppKit normally keeps windows below the menu bar; the notch lives in it.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        frameRect
    }
}

/// Container that reports pointer enter/move/exit and right-clicks for the panel.
final class NotchTrackingView: NSView {
    /// Points are in screen coordinates: the panel resizes under the pointer.
    var onEnter: ((CGPoint) -> Void)?
    var onMove: ((CGPoint) -> Void)?
    var onExit: (() -> Void)?
    var onRightClick: ((NSEvent) -> Void)?

    private var trackingArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea {
            removeTrackingArea(trackingArea)
        }
        let area = NSTrackingArea(
            rect: .zero,
            options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onEnter?(NSEvent.mouseLocation) }
    override func mouseMoved(with event: NSEvent) { onMove?(NSEvent.mouseLocation) }
    override func mouseExited(with event: NSEvent) { onExit?() }
    override func rightMouseDown(with event: NSEvent) { onRightClick?(event) }
}

/// Hosting view that responds to the first click even though the panel is not key.
final class FirstMouseHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}
