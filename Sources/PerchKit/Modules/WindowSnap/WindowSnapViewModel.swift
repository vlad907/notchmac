import Combine
import CoreGraphics
import SwiftUI

/// Watches for a window being dragged toward the notch, shows the layout tiles
/// there, and snaps the window to the tile it is dropped on.
///
/// Telling a window drag from any other drag (selecting text, resizing, moving
/// a file) takes two looks at the window under the pointer a few points apart:
/// it is a window drag only if the window moved and kept its size.
@MainActor
final class WindowSnapViewModel: ObservableObject {
    @Published private(set) var isTrusted: Bool
    /// The tile under the pointer while a window is being dragged.
    @Published private(set) var hoveredLayoutID: String?

    let layouts = SnapLayout.all

    private enum Drag {
        case idle
        /// The button is down; nothing is known yet.
        case pressed(at: CGPoint)
        /// A window was under the pointer; waiting to see whether it moves.
        case probing(window: WindowHandle, frame: CGRect, at: CGPoint)
        case movingWindow(WindowHandle)
        /// Not a window drag; nothing more to do until the button is released.
        case ignored
    }

    static let probeDistance: CGFloat = 10
    static let confirmDistance: CGFloat = 6
    /// Lets the app that owns the window finish its own drag before the frame is set.
    static let applyDelay: TimeInterval = 0.06

    private let context: ModuleContext
    private let windows: WindowControlling
    private let mouse: MouseDragSource
    private let screens: @MainActor () -> [SnapScreen]

    private var drag: Drag = .idle
    private var monitor: ScheduledTask?
    private var pendingApply: ScheduledTask?
    /// Where the tiles are on screen, and the display they belong to, while shown.
    private var tiles: (contentRect: CGRect, screen: SnapScreen)?
    private var isActive = false

    init(
        context: ModuleContext,
        windows: WindowControlling? = nil,
        mouse: MouseDragSource? = nil,
        screens: @escaping @MainActor () -> [SnapScreen] = WindowSystem.screens
    ) {
        self.context = context
        let windows = windows ?? AXWindowController()
        self.windows = windows
        self.mouse = mouse ?? GlobalMouseDragSource()
        self.screens = screens
        isTrusted = windows.isTrusted
    }

    // MARK: - Module lifecycle

    func activate() {
        guard !isActive else { return }
        isActive = true
        monitor = mouse.start { [weak self] event in
            self?.handle(event)
        }
        refreshTrust()
        // Ask once, when the module is first switched on.
        if !isTrusted, !context.defaults.bool("askedForAccess", default: false) {
            context.defaults.set(true, for: "askedForAccess")
            windows.requestTrust()
        }
    }

    func deactivate() {
        isActive = false
        monitor?.cancel()
        monitor = nil
        pendingApply?.cancel()
        pendingApply = nil
        drag = .idle
        hideTiles()
    }

    // MARK: - Permission

    func refreshTrust() {
        let trusted = windows.isTrusted
        if trusted != isTrusted { isTrusted = trusted }
    }

    func requestAccess() {
        windows.requestTrust()
        WindowSystem.openAccessibilitySettings()
    }

    // MARK: - Dragging

    func handle(_ event: MouseDragEvent) {
        guard isActive else { return }
        switch event.kind {
        case .down:
            hideTiles()
            refreshTrust()
            drag = isTrusted ? .pressed(at: event.location) : .ignored
        case .dragged:
            dragged(to: event.location)
        case .up:
            released()
        }
    }

    private func dragged(to point: CGPoint) {
        switch drag {
        case .idle, .ignored:
            return
        case .pressed(let start):
            guard distance(point, start) >= Self.probeDistance else { return }
            guard let primary = screens().first,
                  let window = windows.window(at: SnapGeometry.toTopLeft(point, primaryHeight: primary.frame.height)),
                  let frame = windows.frame(of: window) else {
                drag = .ignored
                return
            }
            drag = .probing(window: window, frame: frame, at: point)
        case .probing(let window, let frame, let start):
            guard distance(point, start) >= Self.confirmDistance else { return }
            guard let current = windows.frame(of: window), SnapGeometry.isMove(from: frame, to: current) else {
                drag = .ignored
                return
            }
            drag = .movingWindow(window)
            updateTiles(at: point)
        case .movingWindow:
            updateTiles(at: point)
        }
    }

    private func released() {
        defer {
            drag = .idle
            hideTiles()
        }
        guard case .movingWindow(let window) = drag,
              let tiles,
              let layout = layouts.first(where: { $0.id == hoveredLayoutID }),
              let primary = screens().first else { return }
        let target = SnapGeometry.targetFrame(
            for: layout,
            visibleFrame: tiles.screen.visibleFrame,
            primaryHeight: primary.frame.height
        )
        pendingApply?.cancel()
        pendingApply = context.scheduler.schedule(after: Self.applyDelay) { [weak self] in
            self?.pendingApply = nil
            self?.windows.setFrame(target, of: window)
        }
    }

    // MARK: - Tiles

    private func updateTiles(at point: CGPoint) {
        let contentSize = SnapGeometry.contentSize(count: layouts.count)
        guard let screen = screens().first(where: { $0.frame.contains(point) }),
              SnapGeometry.activationZone(screenFrame: screen.frame, contentWidth: contentSize.width).contains(point)
        else {
            hideTiles()
            return
        }
        if tiles?.screen != screen {
            hideTiles()
            let overlay = NotchOverlay(id: context.moduleID, contentSize: contentSize) {
                SnapTilesView(model: self)
            }
            guard let rect = context.overlays?.presentOverlay(overlay, at: point) else { return }
            tiles = (rect, screen)
        }
        guard let tiles else { return }
        let index = SnapGeometry.tileIndex(at: point, contentRect: tiles.contentRect, count: layouts.count)
        let id = index.map { layouts[$0].id }
        if id != hoveredLayoutID { hoveredLayoutID = id }
    }

    private func hideTiles() {
        if hoveredLayoutID != nil { hoveredLayoutID = nil }
        guard tiles != nil else { return }
        tiles = nil
        context.overlays?.dismissOverlay(id: context.moduleID)
    }

    // MARK: - Buttons in the panel

    /// Snaps the front app's focused window.
    func apply(_ layout: SnapLayout) {
        refreshTrust()
        let all = screens()
        guard isTrusted,
              let primary = all.first,
              let window = windows.focusedWindow(),
              let frame = windows.frame(of: window),
              let screen = SnapGeometry.screen(forWindow: frame, in: all) else { return }
        let target = SnapGeometry.targetFrame(
            for: layout,
            visibleFrame: screen.visibleFrame,
            primaryHeight: primary.frame.height
        )
        windows.setFrame(target, of: window)
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}
