import AppKit
import ApplicationServices

/// Another app's window.
@MainActor
protocol WindowHandle: AnyObject {
    /// Whether both handles refer to the same window.
    func isSame(as other: WindowHandle) -> Bool
}

/// A window that can be switched to.
struct SwitchableWindow {
    var handle: WindowHandle
    var appName: String
    var title: String
    var icon: NSImage?
}

/// Finds and moves other apps' windows. A protocol so the drag logic can be
/// tested without the Accessibility permission.
@MainActor
protocol WindowControlling: AnyObject {
    /// Whether the user has granted Perch the Accessibility permission.
    var isTrusted: Bool { get }
    /// Shows the system's Accessibility prompt and lists Perch in System Settings.
    func requestTrust()
    /// The window under `point`, in top-left coordinates.
    func window(at point: CGPoint) -> WindowHandle?
    /// The front app's focused window.
    func focusedWindow() -> WindowHandle?
    /// The main window of a running app, if it has one that can be moved.
    func window(ofAppWithBundleID bundleID: String) -> WindowHandle?
    /// A window's frame in top-left coordinates.
    func frame(of window: WindowHandle) -> CGRect?
    func setFrame(_ frame: CGRect, of window: WindowHandle)
    /// Sends a window to the Dock, or brings it back and to the front.
    func setMinimized(_ minimized: Bool, _ window: WindowHandle)
    /// Every app's ordinary windows on this desktop, including those waiting at
    /// the side in Stage Manager, but not minimised ones.
    func openWindows() -> [SwitchableWindow]
    /// The window in use, whether or not it can be moved.
    func activeWindow() -> WindowHandle?
    func bringForward(_ window: WindowHandle)
    /// Calls `handler` whenever another app comes to the front.
    func onAppActivated(_ handler: @escaping @MainActor () -> Void) -> ScheduledTask
    /// Whether Stage Manager is on.
    var hasStages: Bool { get }
    /// The system's number for a window that is on screen at full size. Ask
    /// before it goes to the side, where it can no longer be told apart.
    func number(of window: WindowHandle) -> CGWindowID?
    /// The windows waiting at the side that belong to the same app as `window`.
    func numbersAtSide(sameAppAs window: WindowHandle) -> [CGWindowID]
    /// Adds a window waiting at the side in Stage Manager to the group in the
    /// middle. Returns the other windows of the group it left, which stay at
    /// the side, or `nil` when it is not at the side or not in front there.
    func addToStage(_ number: CGWindowID) -> [CGWindowID]?
}

/// Window control through the public Accessibility API.
@MainActor
final class AXWindowController: WindowControlling {
    private final class AXWindow: WindowHandle {
        let element: AXUIElement
        init(_ element: AXUIElement) { self.element = element }

        func isSame(as other: WindowHandle) -> Bool {
            guard let other = other as? AXWindow else { return false }
            return CFEqual(element, other.element)
        }
    }

    /// An unresponsive app must not stall Perch.
    private static let timeout: Float = 0.3
    private let systemWide = AXUIElementCreateSystemWide()
    private let ownPID = ProcessInfo.processInfo.processIdentifier

    init() {
        AXUIElementSetMessagingTimeout(systemWide, Self.timeout)
    }

    var isTrusted: Bool { AXIsProcessTrusted() }

    func requestTrust() {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
    }

    func window(at point: CGPoint) -> WindowHandle? {
        var found: AXUIElement?
        guard AXUIElementCopyElementAtPosition(systemWide, Float(point.x), Float(point.y), &found) == .success,
              let element = found else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success, pid != ownPID else { return nil }
        AXUIElementSetMessagingTimeout(element, Self.timeout)

        let window: AXUIElement
        if string(element, kAXRoleAttribute) == kAXWindowRole {
            window = element
        } else if let parent = self.element(element, kAXWindowAttribute) {
            window = parent
        } else {
            return nil
        }
        return movable(window)
    }

    func focusedWindow() -> WindowHandle? {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != ownPID else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, Self.timeout)
        guard let window = element(appElement, kAXFocusedWindowAttribute) else { return nil }
        return movable(window)
    }

    func window(ofAppWithBundleID bundleID: String) -> WindowHandle? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, Self.timeout)
        if let window = element(appElement, kAXMainWindowAttribute) ?? element(appElement, kAXFocusedWindowAttribute) {
            return movable(window)
        }
        if let all = copy(appElement, kAXWindowsAttribute) as? [AXUIElement], let first = all.first {
            return movable(first)
        }
        return nil
    }

    func frame(of window: WindowHandle) -> CGRect? {
        guard let element = (window as? AXWindow)?.element,
              let origin = point(element, kAXPositionAttribute),
              let size = size(element, kAXSizeAttribute) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    func setFrame(_ frame: CGRect, of window: WindowHandle) {
        guard let element = (window as? AXWindow)?.element else { return }
        // Size, then position, then size again: a window that was too large to
        // fit at its old position only accepts the full size once it has moved.
        setSize(element, kAXSizeAttribute, frame.size)
        setPoint(element, kAXPositionAttribute, frame.origin)
        setSize(element, kAXSizeAttribute, frame.size)
    }

    func setMinimized(_ minimized: Bool, _ window: WindowHandle) {
        guard let element = (window as? AXWindow)?.element else { return }
        AXUIElementSetAttributeValue(element, kAXMinimizedAttribute as CFString, minimized as CFBoolean)
        if !minimized { bringForward(window) }
    }

    func openWindows() -> [SwitchableWindow] {
        NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && !$0.isHidden && $0.processIdentifier != ownPID }
            .flatMap { app -> [SwitchableWindow] in
                let appElement = AXUIElementCreateApplication(app.processIdentifier)
                // Many apps are asked in a row, so each gets less time.
                AXUIElementSetMessagingTimeout(appElement, 0.1)
                guard let all = copy(appElement, kAXWindowsAttribute) as? [AXUIElement] else { return [] }
                return all.compactMap { window in
                    guard string(window, kAXSubroleAttribute) == kAXStandardWindowSubrole,
                          copy(window, kAXMinimizedAttribute) as? Bool != true else { return nil }
                    return SwitchableWindow(
                        handle: AXWindow(window), appName: app.localizedName ?? "",
                        title: string(window, kAXTitleAttribute) ?? "", icon: app.icon
                    )
                }
            }
    }

    func activeWindow() -> WindowHandle? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        let appElement = AXUIElementCreateApplication(app.processIdentifier)
        AXUIElementSetMessagingTimeout(appElement, Self.timeout)
        return element(appElement, kAXFocusedWindowAttribute).map(AXWindow.init)
    }

    func bringForward(_ window: WindowHandle) {
        guard let element = (window as? AXWindow)?.element else { return }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success else { return }
        AXUIElementSetAttributeValue(element, kAXMainAttribute as CFString, kCFBooleanTrue)
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
        // An app in the background may not be allowed to activate another one;
        // asking through Accessibility always is.
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }

    private final class Observation: ScheduledTask {
        private var observer: NSObjectProtocol?
        init(_ observer: NSObjectProtocol) { self.observer = observer }

        func cancel() {
            if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
            observer = nil
        }
    }

    func onAppActivated(_ handler: @escaping @MainActor () -> Void) -> ScheduledTask {
        Observation(NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { _ in MainActor.assumeIsolated { handler() } })
    }

    var hasStages: Bool {
        CFPreferencesAppSynchronize("com.apple.WindowManager" as CFString)
        return CFPreferencesGetAppBooleanValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString, nil)
    }

    func number(of window: WindowHandle) -> CGWindowID? {
        guard let element = (window as? AXWindow)?.element, let frame = frame(of: window) else { return nil }
        var pid: pid_t = 0
        guard AXUIElementGetPid(element, &pid) == .success,
              let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return nil }
        // Front to back, so of two in the same place the one in use comes first.
        let match = all.first { info in
            guard info[kCGWindowOwnerPID as String] as? pid_t == pid, info[kCGWindowLayer as String] as? Int == 0,
                  let value = info[kCGWindowBounds as String], let bounds = CGRect(dictionaryRepresentation: value as! CFDictionary)
            else { return false }
            return SnapGeometry.isNear(bounds, frame)
        }
        return match?[kCGWindowNumber as String] as? CGWindowID
    }

    /// Stage Manager has no API for its groups. Its strip does describe itself
    /// to Accessibility, which says where each window's thumbnail is, and
    /// Shift-clicking a thumbnail is the documented way to add it. Of a group it
    /// adds only the front window, the one last used. (The strip
    /// also offers an "add to stage" action, but macOS 27 ignores it.)
    func addToStage(_ number: CGWindowID) -> [CGWindowID]? {
        let thumbnails = thumbnails()
        guard let thumbnail = thumbnails.first(where: { members($0).first == number }), let origin = point(thumbnail, kAXPositionAttribute), let size = size(thumbnail, kAXSizeAttribute) else { return nil }
        let others = members(thumbnail).filter { $0 != number }
        let target = CGPoint(x: origin.x + min(40, size.width / 2), y: origin.y + size.height / 2)
        // Off screen while the strip is hidden.
        var display: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(target, 1, &display, &count) == .success, count > 0 else { return nil }

        let before = CGEvent(source: nil)?.location
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: target, mouseButton: .left)
            // Set outright, so the shortcut's own keys, still held, do not count.
            event?.flags = .maskShift
            event?.setIntegerValueField(.mouseEventClickState, value: 1)
            event?.post(tap: .cghidEventTap)
        }
        if let before {
            CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: before, mouseButton: .left)?
                .post(tap: .cghidEventTap)
        }
        return others
    }

    func numbersAtSide(sameAppAs window: WindowHandle) -> [CGWindowID] {
        var pid: pid_t = 0
        guard let element = (window as? AXWindow)?.element, AXUIElementGetPid(element, &pid) == .success,
              let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [] }
        let owned = Set(all.filter { $0[kCGWindowOwnerPID as String] as? pid_t == pid }
            .compactMap { $0[kCGWindowNumber as String] as? CGWindowID })
        return thumbnails().flatMap(members).filter(owned.contains)
    }

    /// The groups at the side, each with its windows, the one in front first.
    private func thumbnails() -> [AXUIElement] {
        guard let manager = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.WindowManager").first
        else { return [] }
        let app = AXUIElementCreateApplication(manager.processIdentifier)
        AXUIElementSetMessagingTimeout(app, Self.timeout)
        return children(app).flatMap(children)
            .filter { string($0, kAXIdentifierAttribute) == "sm.strip" }
            .flatMap(children)
    }

    private func members(_ thumbnail: AXUIElement) -> [CGWindowID] {
        (copy(thumbnail, "AXWindowsIDs") as? [NSNumber])?.map(\.uint32Value) ?? []
    }

    // MARK: - Accessibility helpers

    private func children(_ element: AXUIElement) -> [AXUIElement] {
        copy(element, kAXChildrenAttribute) as? [AXUIElement] ?? []
    }

    /// Only windows that can be moved, and are not full screen, are snapped.
    private func movable(_ window: AXUIElement) -> WindowHandle? {
        var settable: DarwinBoolean = false
        guard AXUIElementIsAttributeSettable(window, kAXPositionAttribute as CFString, &settable) == .success,
              settable.boolValue else { return nil }
        var fullScreen: CFTypeRef?
        if AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &fullScreen) == .success,
           (fullScreen as? Bool) == true {
            return nil
        }
        return AXWindow(window)
    }

    private func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var ref: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &ref) == .success else { return nil }
        return ref
    }

    private func string(_ element: AXUIElement, _ attribute: String) -> String? {
        copy(element, attribute) as? String
    }

    private func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let ref = copy(element, attribute), CFGetTypeID(ref) == AXUIElementGetTypeID() else { return nil }
        return (ref as! AXUIElement)
    }

    private func point(_ element: AXUIElement, _ attribute: String) -> CGPoint? {
        guard let ref = copy(element, attribute), CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var result = CGPoint.zero
        return AXValueGetValue(ref as! AXValue, .cgPoint, &result) ? result : nil
    }

    private func size(_ element: AXUIElement, _ attribute: String) -> CGSize? {
        guard let ref = copy(element, attribute), CFGetTypeID(ref) == AXValueGetTypeID() else { return nil }
        var result = CGSize.zero
        return AXValueGetValue(ref as! AXValue, .cgSize, &result) ? result : nil
    }

    private func setPoint(_ element: AXUIElement, _ attribute: String, _ newValue: CGPoint) {
        var value = newValue
        guard let boxed = AXValueCreate(.cgPoint, &value) else { return }
        AXUIElementSetAttributeValue(element, attribute as CFString, boxed)
    }

    private func setSize(_ element: AXUIElement, _ attribute: String, _ newValue: CGSize) {
        var value = newValue
        guard let boxed = AXValueCreate(.cgSize, &value) else { return }
        AXUIElementSetAttributeValue(element, attribute as CFString, boxed)
    }
}

/// Tells when the keys held during a shortcut are let go.
@MainActor
protocol ModifierWatching: AnyObject {
    var held: KeyCombo.Modifiers { get }
    func start(handler: @escaping @MainActor (KeyCombo.Modifiers) -> Void) -> ScheduledTask
}

/// Watches ⌘, ⌃, ⌥ and ⇧ only, and only between `start` and cancelling the token.
@MainActor
final class SystemModifierWatcher: ModifierWatching {
    private final class Token: ScheduledTask {
        private var monitors: [Any?]
        init(_ monitors: [Any?]) { self.monitors = monitors }

        func cancel() {
            for case let monitor? in monitors { NSEvent.removeMonitor(monitor) }
            monitors = []
        }
    }

    var held: KeyCombo.Modifiers { Self.modifiers(NSEvent.modifierFlags) }

    func start(handler: @escaping @MainActor (KeyCombo.Modifiers) -> Void) -> ScheduledTask {
        // The global one does not see Perch's own windows.
        Token([
            NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { event in
                let modifiers = Self.modifiers(event.modifierFlags)
                MainActor.assumeIsolated { handler(modifiers) }
            },
            NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
                let modifiers = Self.modifiers(event.modifierFlags)
                MainActor.assumeIsolated { handler(modifiers) }
                return event
            },
        ])
    }

    private nonisolated static func modifiers(_ flags: NSEvent.ModifierFlags) -> KeyCombo.Modifiers {
        var result: KeyCombo.Modifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.control) { result.insert(.control) }
        return result
    }
}

/// A left-button mouse event anywhere on screen, in global AppKit coordinates.
struct MouseDragEvent: Equatable {
    enum Kind { case down, dragged, up }
    var kind: Kind
    var location: CGPoint
}

@MainActor
protocol MouseDragSource: AnyObject {
    /// Returns a token; cancelling it stops delivery.
    func start(handler: @escaping @MainActor (MouseDragEvent) -> Void) -> ScheduledTask
}

/// Watches the left mouse button in other apps. It only ever fires while the
/// button is going down, held and moving, or released, so it costs nothing at rest.
@MainActor
final class GlobalMouseDragSource: MouseDragSource {
    private final class Token: ScheduledTask {
        private var monitor: Any?
        init(monitor: Any?) { self.monitor = monitor }

        func cancel() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }

    func start(handler: @escaping @MainActor (MouseDragEvent) -> Void) -> ScheduledTask {
        let monitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { event in
            let kind: MouseDragEvent.Kind
            switch event.type {
            case .leftMouseDown: kind = .down
            case .leftMouseUp: kind = .up
            default: kind = .dragged
            }
            let location = NSEvent.mouseLocation
            MainActor.assumeIsolated {
                handler(MouseDragEvent(kind: kind, location: location))
            }
        }
        return Token(monitor: monitor)
    }
}

enum WindowSystem {
    /// Every display, the primary one first.
    @MainActor
    static func screens() -> [SnapScreen] {
        NSScreen.screens.map { SnapScreen(frame: $0.frame, visibleFrame: $0.visibleFrame) }
    }

    @MainActor
    static func openAccessibilitySettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }
}
