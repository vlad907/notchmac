import AppKit
import SwiftUI

/// A system permission a module may need. Listed in the descriptor so Settings
/// can show it; the module itself asks, and only when it is first enabled.
public enum ModulePermission: String, CaseIterable, Sendable {
    case calendar, reminders, automation, accessibility, location, bluetooth

    public var title: String { rawValue.capitalized }
}

/// Static facts about a module, available without creating it.
public struct ModuleDescriptor: Equatable, Identifiable, Sendable {
    public let id: String
    public let title: String
    /// SF Symbol name.
    public let systemImage: String
    public let summary: String
    public var permissions: [ModulePermission]
    public var usesNetwork: Bool
    public var enabledByDefault: Bool

    public init(
        id: String,
        title: String,
        systemImage: String,
        summary: String,
        permissions: [ModulePermission] = [],
        usesNetwork: Bool = false,
        enabledByDefault: Bool = true
    ) {
        self.id = id
        self.title = title
        self.systemImage = systemImage
        self.summary = summary
        self.permissions = permissions
        self.usesNetwork = usesNetwork
        self.enabledByDefault = enabledByDefault
    }
}

/// What a module shows in the collapsed strip: one small view on each side of
/// the notch. Higher `priority` pre-empts the normal rotation; `expiresAfter`
/// makes it transient (for a later HUD or notice).
public struct LiveActivity: Identifiable {
    public let id: String
    public var priority: Int
    public var expiresAfter: TimeInterval?
    public var leading: AnyView
    public var trailing: AnyView

    public init<Leading: View, Trailing: View>(
        id: String,
        priority: Int = 0,
        expiresAfter: TimeInterval? = nil,
        @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.id = id
        self.priority = priority
        self.expiresAfter = expiresAfter
        self.leading = AnyView(leading())
        self.trailing = AnyView(trailing())
    }
}

/// Something a module shows in the notch on its own initiative, outside the
/// normal collapsed/expanded states: for example layout tiles while a window is
/// being dragged. It appears below the notch at `contentSize`.
public struct NotchOverlay {
    /// Lets an overlay be used from the keyboard.
    public struct Keyboard {
        /// Gets every key press while the overlay is up. Returns whether it used it.
        public var onKey: @MainActor (NSEvent) -> Bool
        /// Called when the overlay loses the keyboard, for example because the
        /// user clicked in another window. The overlay should dismiss itself.
        public var onFocusLost: @MainActor () -> Void

        public init(onKey: @escaping @MainActor (NSEvent) -> Bool, onFocusLost: @escaping @MainActor () -> Void) {
            self.onKey = onKey
            self.onFocusLost = onFocusLost
        }
    }

    public let id: String
    public var contentSize: CGSize
    public var view: AnyView
    /// When set, the overlay takes the keyboard while it is up. The app the user
    /// was in stays the active one.
    public var keyboard: Keyboard?

    public init<Content: View>(
        id: String,
        contentSize: CGSize,
        keyboard: Keyboard? = nil,
        @ViewBuilder content: () -> Content
    ) {
        self.id = id
        self.contentSize = contentSize
        self.keyboard = keyboard
        self.view = AnyView(content())
    }
}

/// Implemented by the shell. Modules reach it through `ModuleContext.overlays`.
@MainActor
public protocol NotchOverlayPresenting: AnyObject {
    /// Shows `overlay` in the notch of the display that contains `point`
    /// (global AppKit coordinates). Returns where the overlay's content sits on
    /// screen, or `nil` if Perch has no notch on that display.
    func presentOverlay(_ overlay: NotchOverlay, at point: CGPoint) -> CGRect?
    func dismissOverlay(id: String)
}

/// A module's private slice of `UserDefaults`. Keys are prefixed with the
/// module id, so modules cannot collide with each other or with the shell.
public struct ModuleDefaults {
    let store: UserDefaults
    let moduleID: String

    public func key(_ name: String) -> String { "module.\(moduleID).\(name)" }

    public func bool(_ name: String, default fallback: Bool) -> Bool {
        store.object(forKey: key(name)) as? Bool ?? fallback
    }

    public func double(_ name: String, default fallback: Double) -> Double {
        store.object(forKey: key(name)) as? Double ?? fallback
    }

    public func string(_ name: String, default fallback: String) -> String {
        store.string(forKey: key(name)) ?? fallback
    }

    public func data(_ name: String) -> Data? {
        store.data(forKey: key(name))
    }

    public func set(_ value: Any?, for name: String) {
        store.set(value, forKey: key(name))
    }
}

/// Everything a module gets from the app. Modules never reach for globals or
/// for each other; this keeps them independent and unit-testable.
@MainActor
public final class ModuleContext {
    public let moduleID: String
    public let defaults: ModuleDefaults
    /// A folder under Application Support for this module's files. Not created
    /// until `ensureStorageDirectory()` is called.
    public let storageDirectory: URL
    public let scheduler: Scheduling
    /// The current time. Injected so time-based logic can be tested.
    public let now: () -> Date
    /// Shows module-driven overlays in the notch. `nil` when there is no shell (tests).
    public private(set) weak var overlays: NotchOverlayPresenting?
    private let hotkeys: HotkeyCenter?

    private let liveActivitySink: (LiveActivity?) -> Void

    init(
        moduleID: String,
        defaults: UserDefaults,
        storageDirectory: URL,
        scheduler: Scheduling,
        now: @escaping () -> Date = Date.init,
        overlays: NotchOverlayPresenting? = nil,
        hotkeys: HotkeyCenter? = nil,
        liveActivitySink: @escaping (LiveActivity?) -> Void
    ) {
        self.now = now
        self.overlays = overlays
        self.hotkeys = hotkeys
        self.moduleID = moduleID
        self.defaults = ModuleDefaults(store: defaults, moduleID: moduleID)
        self.storageDirectory = storageDirectory
        self.scheduler = scheduler
        self.liveActivitySink = liveActivitySink
    }

    /// Shows, replaces or (with `nil`) removes this module's item in the
    /// collapsed strip. Call from `activate()` or later, not from `init`.
    public func setLiveActivity(_ activity: LiveActivity?) {
        liveActivitySink(activity)
    }

    /// Offers a global shortcut, which the user can change or clear in Settings.
    /// Call from `activate()`, and `removeHotkeys()` from `deactivate()`.
    public func addHotkey(_ action: HotkeyAction, handler: @escaping @MainActor () -> Void) {
        hotkeys?.add(action, moduleID: moduleID, handler: handler)
    }

    public func removeHotkeys() {
        hotkeys?.removeAll(moduleID: moduleID)
    }

    /// Takes a key only until the returned token is cancelled.
    func borrowKey(_ combo: KeyCombo, handler: @escaping @MainActor () -> Void) -> ScheduledTask? {
        hotkeys?.borrow(combo, handler: handler)
    }

    func hotkeyCombo(_ actionID: String) -> KeyCombo? {
        hotkeys?.entries.first { $0.id == "\(moduleID).\(actionID)" }?.combo
    }

    /// The combination currently set for one of this module's shortcuts.
    public func hotkeyDisplay(_ actionID: String) -> String? {
        hotkeys?.entries.first { $0.id == "\(moduleID).\(actionID)" }?.combo?.display
    }

    @discardableResult
    public func ensureStorageDirectory() throws -> URL {
        try FileManager.default.createDirectory(at: storageDirectory, withIntermediateDirectories: true)
        return storageDirectory
    }
}

/// The contract every module implements.
///
/// Lifecycle: an instance exists only while the module is enabled. The store
/// creates it, calls `activate()`, and on disable calls `deactivate()` and
/// releases it. `deactivate()` must stop every timer, observer and task the
/// module started.
@MainActor
public protocol NotchModule: AnyObject {
    static var descriptor: ModuleDescriptor { get }

    init(context: ModuleContext)

    func activate()
    func deactivate()

    /// The module's main view, shown in the expanded panel.
    func makeExpandedView() -> AnyView

    /// The module's pane in Settings, if it has options.
    func makeSettingsView() -> AnyView?
}

public extension NotchModule {
    func makeSettingsView() -> AnyView? { nil }
}
