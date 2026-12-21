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
}
