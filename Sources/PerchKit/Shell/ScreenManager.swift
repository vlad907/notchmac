import AppKit
import Combine

/// Keeps one notch per chosen display and follows display changes.
@MainActor
final class ScreenManager: NotchOverlayPresenting {
    private let environment: ShellEnvironment
    private(set) var controllers: [CGDirectDisplayID: NotchWindowController] = [:]
    private var cancellables = Set<AnyCancellable>()
    private var hasLiveActivity = false

    init(environment: ShellEnvironment) {
        self.environment = environment
    }

    func start() {
        NotificationCenter.default
            .publisher(for: NSApplication.didChangeScreenParametersNotification)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        environment.settings.$displayMode
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)

        refresh()
    }

    func stop() {
        cancellables.removeAll()
        controllers.values.forEach { $0.close() }
        controllers.removeAll()
    }

    func setHasLiveActivity(_ value: Bool) {
        hasLiveActivity = value
        controllers.values.forEach { $0.setHasLiveActivity(value) }
    }

    func refresh() {
        let wanted = Self.screens(for: environment.settings.displayMode, from: NSScreen.screens, main: NSScreen.main)
        let wantedIDs = Set(wanted.map(\.displayID))

        for (id, controller) in controllers where !wantedIDs.contains(id) {
            controller.close()
            controllers[id] = nil
        }

        for screen in wanted {
            if let existing = controllers[screen.displayID] {
                existing.update(screen: screen)
            } else {
                let controller = NotchWindowController(screen: screen, environment: environment)
                controller.setHasLiveActivity(hasLiveActivity)
                controllers[screen.displayID] = controller
            }
        }
    }

    // MARK: - Overlays

    func presentOverlay(_ overlay: NotchOverlay, at point: CGPoint) -> CGRect? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
              let controller = controllers[screen.displayID] else { return nil }
        // One overlay at a time: clear it from any other display first.
        for (id, other) in controllers where id != screen.displayID {
            other.dismissOverlay(id: overlay.id)
        }
        return controller.presentOverlay(overlay)
    }

    func dismissOverlay(id: String) {
        controllers.values.forEach { $0.dismissOverlay(id: id) }
    }

    static func screens(
        for mode: SettingsStore.DisplayMode,
        from screens: [NSScreen],
        main: NSScreen?
    ) -> [NSScreen] {
        switch mode {
        case .all:
            return screens
        case .builtIn:
            let builtIn = screens.filter(\.isBuiltIn)
            // A Mac with no built-in display would otherwise show nothing.
            return builtIn.isEmpty ? Array(screens.prefix(1)) : builtIn
        case .main:
            return (main ?? screens.first).map { [$0] } ?? []
        }
    }
}
