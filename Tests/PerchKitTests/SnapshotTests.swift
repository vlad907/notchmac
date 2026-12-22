import AppKit
import SwiftUI
import Testing
@testable import PerchKit

/// Renders the notch off-screen to PNG files for a visual check.
/// Runs only when `PERCH_SNAPSHOT_DIR` is set:
///
///     PERCH_SNAPSHOT_DIR=/some/folder Scripts/test.sh --filter Snapshot
@MainActor
@Suite(.enabled(if: ProcessInfo.processInfo.environment["PERCH_SNAPSHOT_DIR"] != nil))
struct SnapshotTests {
    private let directory = URL(
        fileURLWithPath: ProcessInfo.processInfo.environment["PERCH_SNAPSHOT_DIR"] ?? NSTemporaryDirectory()
    )

    private func render(_ name: String, size: CGSize, expanded: Bool, notch: CGSize, tiles: Bool = false) async throws {
        let suiteName = "perch.snapshots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }

        let scheduler = MainScheduler()
        let settings = SettingsStore(defaults: defaults)
        let rotator = LiveActivityRotator(scheduler: scheduler)
        let modules = ModuleStore(
            types: ModuleRegistry.all,
            defaults: defaults,
            scheduler: scheduler,
            storageRoot: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent(suiteName)
        )
        modules.liveActivityHandler = { rotator.update(moduleID: $0, activity: $1) }
        modules.start()
        defer { modules.shutdown() }

        let viewModel = NotchViewModel(scheduler: scheduler)
        viewModel.metrics = NotchMetrics(
            notchSize: notch,
            collapsedSize: NotchGeometry.collapsedSize(
                notch: notch,
                flare: DesignTokens.collapsedTopRadius,
                earWidth: DesignTokens.earWidth,
                hasLiveActivity: true
            ),
            expandedSize: NotchGeometry.expandedSize(
                screenWidth: 1512,
                notchHeight: notch.height,
                content: DesignTokens.expandedContentSize,
                margin: DesignTokens.screenMargin
            ),
            hasHardwareNotch: true
        )
        if expanded { viewModel.activate() }
        if tiles {
            let content = SnapGeometry.contentSize(count: SnapLayout.all.count)
            viewModel.metrics.overlaySize = NotchGeometry.overlayPanelSize(content: content, notchHeight: notch.height, screenWidth: 1512)
            viewModel.showOverlay(NotchOverlay(id: "windows", contentSize: content) {
                SnapTileGrid(layouts: SnapLayout.all) { layout in
                    SnapTileIcon(layout: layout, highlighted: layout.id == "right-half")
                }
            })
        }

        let root = NotchRootView(
            viewModel: viewModel,
            modules: modules,
            rotator: rotator,
            settings: settings,
            openSettings: {}
        )
        // A grey backdrop stands in for the desktop so the black shape is visible.
        let host = NSHostingView(rootView: root.background(Color(white: 0.55)))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        // Let the expand animation finish.
        try await Task.sleep(for: .milliseconds(900))
        host.layoutSubtreeIfNeeded()

        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("\(name).png"))
    }

    @Test func collapsedStrip() async throws {
        try await render("collapsed", size: CGSize(width: 420, height: 80), expanded: false, notch: CGSize(width: 186, height: 38))
    }

    @Test func expandedPanel() async throws {
        try await render("expanded", size: CGSize(width: 640, height: 260), expanded: true, notch: CGSize(width: 186, height: 38))
    }

    @Test func snapTiles() async throws {
        try await render("tiles", size: CGSize(width: 560, height: 200), expanded: false, notch: CGSize(width: 186, height: 38), tiles: true)
    }

    @Test func mediaPlayer() async throws {
        // Artwork: a plain teal square, handed over the way Apple Music does it.
        let art = NSImage(size: CGSize(width: 64, height: 64), flipped: false) { rect in
            NSColor(srgbRed: 0.1, green: 0.55, blue: 0.6, alpha: 1).setFill()
            rect.fill()
            NSColor(srgbRed: 0.95, green: 0.8, blue: 0.3, alpha: 1).setFill()
            NSBezierPath(ovalIn: rect.insetBy(dx: 16, dy: 16)).fill()
            return true
        }
        let png = try #require(art.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) })
        let sep = "\u{1F}"
        let scripts = FakeScriptRunner()
        await scripts.reply(
            to: "tell application \"Music\"",
            with: .success(text: ["playing", "Harbour Lights", "The Night Ferries", "Crossing", "", "74", "215", "true", "false"].joined(separator: sep), data: Data())
        )
        await scripts.reply(to: "data of artwork", with: .success(text: "", data: png))

        let suiteName = "perch.snapshots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let context = ModuleContext(
            moduleID: "media",
            defaults: defaults,
            storageDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            scheduler: MainScheduler(),
            liveActivitySink: { _ in }
        )
        let model = MediaViewModel(
            context: context,
            scripts: scripts,
            notifications: FakeMediaNotifications(),
            isRunning: { $0 == .music },
            download: { _ in nil }
        )
        model.activate()
        await model.refresh()
        await model.artworkTask?.value

        let view = MediaView(model: model)
            .padding(DesignTokens.padding)
            .frame(width: 488, height: 170)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(DesignTokens.surface))
            .padding(16)
            .background(Color.black)
        let host = NSHostingView(rootView: view)
        host.frame = CGRect(x: 0, y: 0, width: 520, height: 202)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(500))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("media.png"))
    }

    private func save<Content: View>(_ name: String, _ size: CGSize, _ view: Content) async throws {
        let host = NSHostingView(rootView: view.environment(\.colorScheme, .dark))
        host.frame = CGRect(origin: .zero, size: size)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let data = try #require(rep.representation(using: .png, properties: [:]))
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try data.write(to: directory.appendingPathComponent("\(name).png"))
    }

    @Test func clipboardPicker() async throws {
        let suiteName = "perch.snapshots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let clipboard = FakeClipboard()
        let scheduler = ManualScheduler()
        let context = ModuleContext(
            moduleID: "clipboard", defaults: defaults,
            storageDirectory: FileManager.default.temporaryDirectory.appendingPathComponent(suiteName),
            scheduler: scheduler, overlays: nil, liveActivitySink: { _ in }
        )
        let model = ClipboardViewModel(
            context: context, clipboard: clipboard, paster: FakePaster(),
            source: { ClipboardSource(bundleID: "a.b", name: "Notes") }, displays: { [] }
        )
        model.keepsOnDisk = false
        model.activate()
        for text in ["12 Harbour Street, Unit 4", "https://example.com/spec", "let total = items.reduce(0, +)", "Meeting moved to 3 pm"] {
            clipboard.copy(.text(text))
            scheduler.advance(by: 0.6)
        }
        clipboard.copy(.files(["/tmp/report.pdf", "/tmp/notes.txt"]))
        scheduler.advance(by: 0.6)
        model.togglePin(model.history.items[4].id)
        model.togglePicker()
        try await save("clipboard", CGSize(width: 512, height: 362), ClipboardPickerView(model: model)
            .frame(width: ClipboardViewModel.pickerSize.width, height: ClipboardViewModel.pickerSize.height)
            .padding(16).background(Color.black))
        model.deactivate()
    }

    @Test func shortcutsPane() async throws {
        let suiteName = "perch.snapshots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let hotkeys = HotkeyCenter(registrar: FakeHotkeys(), defaults: defaults)
        for command in SnapCommand.allCases { hotkeys.add(command.hotkey, moduleID: "windows") {} }
        let modules = ModuleStore(
            types: ModuleRegistry.all, defaults: defaults, scheduler: ManualScheduler(),
            storageRoot: FileManager.default.temporaryDirectory
        )
        try await save("shortcuts", CGSize(width: 540, height: 520), ShortcutsPane(hotkeys: hotkeys, modules: modules))
    }

    @Test func waveform() async throws {
        let covers: [[NSColor]] = [
            [],
            [NSColor(srgbRed: 0.85, green: 0.62, blue: 0.4, alpha: 1), NSColor(srgbRed: 0.8, green: 0.9, blue: 0.3, alpha: 1)],
            [NSColor(srgbRed: 1, green: 0.35, blue: 0.4, alpha: 1), NSColor(srgbRed: 0.5, green: 0.6, blue: 1, alpha: 1)],
        ]
        try await save("waveform", CGSize(width: 150, height: 24), HStack(spacing: 14) {
            ForEach(covers.indices, id: \.self) { EqualizerBars(isPlaying: true, colors: covers[$0]) }
            EqualizerBars(isPlaying: false, colors: covers[2])
        }
        .frame(width: 150, height: 24).background(Color.black))
    }

    @Test func cheatSheet() async throws {
        let suiteName = "perch.snapshots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let center = HotkeyCenter(registrar: FakeHotkeys(), defaults: defaults)
        for command in SnapCommand.allCases { center.add(command.hotkey, moduleID: "windows") {} }
        center.add(ClipboardViewModel.openAction, moduleID: "clipboard") {}
        center.add(CheatSheetController.action, moduleID: CheatSheet.shellID) {}
        let sheet = CheatSheet(entries: center.entries, order: ["windows", "clipboard"]) { $0.capitalized }
        try await save("cheatsheet", CGSize(width: sheet.size.width + 44, height: sheet.size.height + 30),
            CheatSheetView(sheet: sheet) {}.frame(width: sheet.size.width, height: sheet.size.height).padding(.horizontal, 22).padding(.vertical, 15).background(Color.black))
    }

    @Test func windowSwitcher() async throws {
        let suiteName = "perch.snapshots.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        defer { defaults.removePersistentDomain(forName: suiteName) }
        let windows = FakeWindows()
        windows.open = (0..<6).map { _ in FakeWindow(frame: .zero) }
        windows.icon = NSImage(systemSymbolName: "macwindow", accessibilityDescription: nil)
        windows.focused = windows.open[0]
        let keys = FakeHotkeys()
        let context = ModuleContext(
            moduleID: "windows", defaults: defaults, storageDirectory: FileManager.default.temporaryDirectory,
            scheduler: ManualScheduler(), hotkeys: HotkeyCenter(registrar: keys, defaults: defaults), liveActivitySink: { _ in }
        )
        let model = WindowSnapViewModel(context: context, windows: windows, mouse: FakeMouse(), modifiers: FakeModifiers())
        model.activate()
        keys.press(SnapCommand.nextWindow.hotkey.defaultCombo!)
        let size = WindowSwitcherView.size(count: 6)
        try await save("switcher", CGSize(width: size.width + 44, height: size.height + 30),
            WindowSwitcherView(model: model).frame(width: size.width, height: size.height).padding(.horizontal, 22).padding(.vertical, 15).background(Color.black))
    }
}
