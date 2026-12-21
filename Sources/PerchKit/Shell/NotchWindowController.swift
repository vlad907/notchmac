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
        panel.orderOut(nil)
        panel.contentView = nil
        panel.close()
    }

    func setHasLiveActivity(_ value: Bool) {
        guard value != hasLiveActivity else { return }
        hasLiveActivity = value
        withAnimation(DesignTokens.spring) { recomputeMetrics() }
        if !viewModel.isExpanded { applyFrame() }
    }

    // MARK: - Setup

    private func buildContent() {
        let container = NotchTrackingView(frame: .zero)
        container.onEnter = { [weak viewModel] in viewModel?.pointerEntered() }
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
        let size = viewModel.isExpanded ? metrics.expandedSize : metrics.collapsedSize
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
