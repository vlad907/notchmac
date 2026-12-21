import Combine
import Foundation

/// App-wide settings, persisted in `UserDefaults`. Module-specific settings do
/// not live here; each module gets its own namespace through `ModuleContext`.
@MainActor
public final class SettingsStore: ObservableObject {
    public enum DisplayMode: String, CaseIterable, Identifiable {
        case all, builtIn, main

        public var id: String { rawValue }

        public var title: String {
            switch self {
            case .all: return "All displays"
            case .builtIn: return "Built-in display only"
            case .main: return "Main display only"
            }
        }
    }

    enum Key {
        static let displayMode = "shell.displayMode"
        static let expandOnHover = "shell.expandOnHover"
        static let hideFromCapture = "shell.hideFromCapture"
        static let forceSimulatedNotch = "shell.forceSimulatedNotch"
        static let accent = "appearance.accent"
        static let rotationInterval = "strip.rotationInterval"
    }

    private let defaults: UserDefaults

    @Published public var displayMode: DisplayMode {
        didSet { defaults.set(displayMode.rawValue, forKey: Key.displayMode) }
    }
    @Published public var expandOnHover: Bool {
        didSet { defaults.set(expandOnHover, forKey: Key.expandOnHover) }
    }
    @Published public var hideFromCapture: Bool {
        didSet { defaults.set(hideFromCapture, forKey: Key.hideFromCapture) }
    }
    /// Draws the simulated notch even on a display that has a real one.
    /// Useful for checking the no-notch look on a notched Mac.
    @Published public var forceSimulatedNotch: Bool {
        didSet { defaults.set(forceSimulatedNotch, forKey: Key.forceSimulatedNotch) }
    }
    @Published public var accent: AccentChoice {
        didSet { defaults.set(accent.rawValue, forKey: Key.accent) }
    }
    /// Seconds each live activity stays in the collapsed strip.
    @Published public var rotationInterval: Double {
        didSet { defaults.set(rotationInterval, forKey: Key.rotationInterval) }
    }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        displayMode = defaults.string(forKey: Key.displayMode).flatMap(DisplayMode.init) ?? .all
        expandOnHover = defaults.object(forKey: Key.expandOnHover) as? Bool ?? true
        hideFromCapture = defaults.object(forKey: Key.hideFromCapture) as? Bool ?? false
        forceSimulatedNotch = defaults.object(forKey: Key.forceSimulatedNotch) as? Bool ?? false
        accent = defaults.string(forKey: Key.accent).flatMap(AccentChoice.init) ?? .amber
        let interval = defaults.double(forKey: Key.rotationInterval)
        rotationInterval = interval >= 2 ? interval : 6
    }
}
