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
}
