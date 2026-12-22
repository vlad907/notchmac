import AppKit
import Combine
import SwiftUI

public enum PerchInfo {
    public static let name = "Perch"
    public static let version = "0.1.0"
    public static let logSubsystem = "app.perch"
}

/// Starts the app. Called once from the executable's `main.swift`.
@MainActor
public enum PerchApp {
    private static var delegate: PerchAppDelegate?

    public static func run() {
        let app = NSApplication.shared
        let delegate = PerchAppDelegate()
        self.delegate = delegate
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        app.run()
    }
}

/// Owns the status item and wires the app together.
@MainActor
public final class PerchAppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem?
    private var environment: ShellEnvironment?
    private var screenManager: ScreenManager?
    private var settingsWindow: SettingsWindowController?
    private var cheatSheet: CheatSheetController?
    private var cancellables = Set<AnyCancellable>()

    public override init() {
        super.init()
    }

    public func applicationDidFinishLaunching(_ notification: Notification) {
        let settings = SettingsStore()
        let scheduler = MainScheduler()
        let rotator = LiveActivityRotator(scheduler: scheduler, interval: settings.rotationInterval)
        let modules = ModuleStore(
            types: ModuleRegistry.all,
            scheduler: scheduler,
            storageRoot: Self.storageRoot
        )
        let hotkeys = HotkeyCenter()
        modules.hotkeys = hotkeys
        let environment = ShellEnvironment(
            settings: settings,
            scheduler: scheduler,
            modules: modules,
            rotator: rotator
        )
        self.environment = environment

        let settingsWindow = SettingsWindowController {
            AnyView(SettingsView(settings: settings, modules: modules, hotkeys: hotkeys))
        }
        self.settingsWindow = settingsWindow
        environment.openSettings = { [weak settingsWindow] in settingsWindow?.show() }

        let screenManager = ScreenManager(environment: environment)
        self.screenManager = screenManager

        // Modules feed the strip; the strip tells each notch whether to widen.
        modules.liveActivityHandler = { [weak rotator] id, activity in
            rotator?.update(moduleID: id, activity: activity)
        }
        modules.$order
            .sink { [weak rotator] in rotator?.setOrder($0) }
            .store(in: &cancellables)
        settings.$rotationInterval
            .sink { [weak rotator] in rotator?.interval = $0 }
            .store(in: &cancellables)
        rotator.$current
            .map { $0 != nil }
            .removeDuplicates()
            .sink { [weak screenManager] in screenManager?.setHasLiveActivity($0) }
            .store(in: &cancellables)

        modules.overlayPresenter = screenManager
        cheatSheet = CheatSheetController(hotkeys: hotkeys, modules: modules, overlays: screenManager) { [weak settingsWindow] in
            settingsWindow?.show()
        }
        screenManager.start()
        modules.start()
        installStatusItem()
    }

    public func applicationWillTerminate(_ notification: Notification) {
        environment?.modules.shutdown()
        screenManager?.stop()
    }

    private static var storageRoot: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base
            .appendingPathComponent(PerchInfo.name, isDirectory: true)
            .appendingPathComponent("Modules", isDirectory: true)
    }

    private func installStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        item.button?.image = NSImage(
            systemSymbolName: "bird",
            accessibilityDescription: PerchInfo.name
        )

        let menu = NSMenu()
        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(openSettings), keyEquivalent: ",")
        settingsItem.target = self
        let shortcutsItem = NSMenuItem(title: "Keyboard Shortcuts", action: #selector(showCheatSheet), keyEquivalent: "")
        shortcutsItem.target = self
        menu.addItem(shortcutsItem)
        menu.addItem(settingsItem)
        menu.addItem(.separator())
        menu.addItem(
            withTitle: "Quit \(PerchInfo.name)",
            action: #selector(NSApplication.terminate(_:)),
            keyEquivalent: "q"
        )
        item.menu = menu
        statusItem = item
    }

    @objc private func showCheatSheet() {
        cheatSheet?.toggle()
    }

    @objc private func openSettings() {
        environment?.openSettings()
    }
}
