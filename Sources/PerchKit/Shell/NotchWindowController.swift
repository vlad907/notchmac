import AppKit
import Combine
import SwiftUI

extension NSScreen {
    var displayID: CGDirectDisplayID {
        let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber
        return number?.uint32Value ?? 0
    }

    var isBuiltIn: Bool {
        CGDisplayIsBuiltin(displayID) != 0
    }

    var perchMetrics: ScreenMetrics {
        ScreenMetrics(
            frame: frame,
            safeAreaTop: safeAreaInsets.top,
            topLeftAuxWidth: auxiliaryTopLeftArea?.width,
            topRightAuxWidth: auxiliaryTopRightArea?.width,
            menuBarHeight: frame.maxY - visibleFrame.maxY
        )
    }
}

/// Everything the shell needs, shared by every notch.
@MainActor
final class ShellEnvironment {
    let settings: SettingsStore
    let scheduler: Scheduling
    let modules: ModuleStore
    let rotator: LiveActivityRotator
    var openSettings: () -> Void = {}

    init(settings: SettingsStore, scheduler: Scheduling, modules: ModuleStore, rotator: LiveActivityRotator) {
        self.settings = settings
        self.scheduler = scheduler
        self.modules = modules
        self.rotator = rotator
    }
}

/// Owns the notch panel for one display.
@MainActor
final class NotchWindowController {
    let displayID: CGDirectDisplayID
    let viewModel: NotchViewModel

    private let panel = NotchPanel()
    private let environment: ShellEnvironment
    private var screenMetrics: ScreenMetrics
    private var layout: NotchLayout
    private var hasLiveActivity = false
    private var cancellables = Set<AnyCancellable>()

    init(screen: NSScreen, environment: ShellEnvironment) {
        self.displayID = screen.displayID
        self.environment = environment
        self.screenMetrics = screen.perchMetrics
        self.layout = NotchGeometry.layout(
            for: screen.perchMetrics,
            forceSimulated: environment.settings.forceSimulatedNotch
        )
        self.viewModel = NotchViewModel(scheduler: environment.scheduler)

        buildContent()
        bind()
        recomputeMetrics()
        applyFrame()
        panel.orderFrontRegardless()
    }

    func update(screen: NSScreen) {
        screenMetrics = screen.perchMetrics
        relayout()
    }

    func close() {
        cancellables.removeAll()
        viewModel.pointerOverNotch = nil
        viewModel.pointerExited()
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    /// Shows a module overlay in this notch and returns where its content sits
    /// on screen. One that only shows something does not push aside one the user
    /// is working in; it is refused instead.
    func presentOverlay(_ overlay: NotchOverlay) -> CGRect? {
        if let current = viewModel.overlay, current.id != overlay.id, let keyboard = current.keyboard {
            guard overlay.keyboard != nil else { return nil }
            keyboard.onFocusLost()
        }
        let notchHeight = layout.notchRect.height
        let size = NotchGeometry.overlayPanelSize(
            content: overlay.contentSize,
            notchHeight: notchHeight,
            screenWidth: screenMetrics.frame.width
        )
        if overlay.keyboard != nil { viewModel.collapse() }
        viewModel.metrics.overlaySize = size
        let panelFrame = frame(for: size)
        panel.setFrame(panelFrame, display: true)
        viewModel.showOverlay(overlay)
        setKeyboard(overlay.keyboard)
        return NotchGeometry.overlayContentRect(
            panelFrame: panelFrame,
            content: overlay.contentSize,
            notchHeight: notchHeight
        )
    }

    func dismissOverlay(id: String) {
        guard viewModel.overlay?.id == id else { return }
        setKeyboard(nil)
        viewModel.hideOverlay(id: id)
    }

    /// Gives the keyboard to an overlay, or hands it back to the app in front.
    private func setKeyboard(_ keyboard: NotchOverlay.Keyboard?) {
        let hadKeyboard = panel.keyHandler != nil
        // Cleared first: giving up the keyboard must not look like losing it.
        panel.onResignKey = nil
        panel.keyHandler = nil
        // A click anywhere in such an overlay gives it the keyboard back.
        panel.becomesKeyOnlyIfNeeded = keyboard == nil
        if let keyboard {
            panel.makeKeyAndOrderFront(nil)
            panel.keyHandler = { event in MainActor.assumeIsolated { keyboard.onKey(event) } }
            panel.onResignKey = { MainActor.assumeIsolated { keyboard.onFocusLost() } }
        } else if hadKeyboard, panel.isKeyWindow {
            // Taking the panel off screen for an instant is what returns the
            // keyboard to the active app's own window.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }
    }

    func setHasLiveActivity(_ value: Bool) {
        guard value != hasLiveActivity else { return }
        hasLiveActivity = value
        withAnimation(DesignTokens.spring) { recomputeMetrics() }
        if !viewModel.isExpanded, viewModel.overlay == nil { applyFrame() }
    }

    // MARK: - Setup

    private func buildContent() {
        let container = NotchTrackingView(frame: .zero)
        container.onEnter = { [weak viewModel] in viewModel?.pointerEntered(at: $0) }
        container.onMove = { [weak viewModel] in viewModel?.pointerMoved(to: $0) }
        container.onExit = { [weak viewModel] in viewModel?.pointerExited() }
        container.onRightClick = { [weak self, weak container] event in
            guard let self, let container else { return }
            self.showContextMenu(for: event, in: container)
        }

        let root = NotchRootView(
            viewModel: viewModel,
            modules: environment.modules,
            rotator: environment.rotator,
            settings: environment.settings,
            openSettings: { [weak environment] in environment?.openSettings() }
        )
        let host = FirstMouseHostingView(rootView: AnyView(root))
        host.sizingOptions = []
        host.frame = container.bounds
        host.autoresizingMask = [.width, .height]
        container.addSubview(host)
        panel.contentView = container
    }

    private func bind() {
        viewModel.pointerOverNotch = { [weak self] in
            guard let self else { return nil }
            let point = NSEvent.mouseLocation
            // The very top row of the screen lies on the frame's edge.
            return self.panel.frame.insetBy(dx: 0, dy: -1).contains(point) ? point : nil
        }
        viewModel.willExpand = { [weak self] in
            guard let self else { return }
            // Every expansion starts on the default module.
            self.viewModel.selectedModuleID = nil
            self.panel.setFrame(self.frame(for: self.viewModel.metrics.expandedSize), display: true)
        }
        viewModel.didCollapse = { [weak self] in self?.applyFrame() }

        let settings = environment.settings
        viewModel.expandOnHover = settings.expandOnHover
        applySharing(hidden: settings.hideFromCapture)

        settings.$expandOnHover
            .sink { [weak self] in self?.viewModel.expandOnHover = $0 }
            .store(in: &cancellables)
        settings.$hideFromCapture
            .sink { [weak self] in self?.applySharing(hidden: $0) }
            .store(in: &cancellables)
        settings.$forceSimulatedNotch
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.relayout() }
            .store(in: &cancellables)
    }

    // MARK: - Layout

    private func relayout() {
        layout = NotchGeometry.layout(
            for: screenMetrics,
            forceSimulated: environment.settings.forceSimulatedNotch
        )
        recomputeMetrics()
        applyFrame()
    }

    private func recomputeMetrics() {
        let notch = layout.notchRect.size
        let overlaySize = viewModel.metrics.overlaySize
        defer { viewModel.metrics.overlaySize = overlaySize }
        viewModel.metrics = NotchMetrics(
            notchSize: notch,
            collapsedSize: NotchGeometry.collapsedSize(
                notch: notch,
                flare: DesignTokens.collapsedTopRadius,
                earWidth: DesignTokens.earWidth,
                hasLiveActivity: hasLiveActivity
            ),
            expandedSize: NotchGeometry.expandedSize(
                screenWidth: screenMetrics.frame.width,
                notchHeight: notch.height,
                content: DesignTokens.expandedContentSize,
                margin: DesignTokens.screenMargin
            ),
            hasHardwareNotch: layout.hasHardwareNotch
        )
    }

    private func frame(for size: CGSize) -> CGRect {
        NotchGeometry.panelFrame(size: size, layout: layout, screenFrame: screenMetrics.frame)
    }

    /// Sizes the window to the current state, so clicks outside the visible
    /// shape always reach whatever is underneath.
    private func applyFrame() {
        let metrics = viewModel.metrics
        let size: CGSize
        if viewModel.overlay != nil {
            size = metrics.overlaySize
        } else {
            size = viewModel.isExpanded ? metrics.expandedSize : metrics.collapsedSize
        }
        panel.setFrame(frame(for: size), display: true)
    }

    private func applySharing(hidden: Bool) {
        panel.sharingType = hidden ? .none : .readOnly
    }

    // MARK: - Context menu

    private func showContextMenu(for event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(MenuTarget.openSettings), keyEquivalent: "")
        let quitItem = NSMenuItem(title: "Quit \(PerchInfo.name)", action: #selector(MenuTarget.quit), keyEquivalent: "")
        let target = MenuTarget(openSettings: environment.openSettings)
        settingsItem.target = target
        quitItem.target = target
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        menu.addItem(quitItem)

        viewModel.beginInteractionLock()
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        viewModel.endInteractionLock()
        withExtendedLifetime(target) {}
    }
}

/// Objective-C target for the notch's right-click menu.
@MainActor
private final class MenuTarget: NSObject {
    private let openSettingsAction: () -> Void

    init(openSettings: @escaping () -> Void) {
        self.openSettingsAction = openSettings
    }

    @objc func openSettings() { openSettingsAction() }
    @objc func quit() { NSApp.terminate(nil) }
}
