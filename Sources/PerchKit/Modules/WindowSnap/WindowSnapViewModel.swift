import Carbon.HIToolbox
import Combine
import CoreGraphics
import SwiftUI
import os

/// Debug-level trace of drag recognition: `log stream --level debug --predicate 'subsystem == "app.perch.Perch"'`.
private let snapLog = Logger(subsystem: "app.perch.Perch", category: "windows")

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
        case probing(window: WindowHandle, frame: CGRect, at: CGPoint, checks: Int)
        /// `original` is where the window was before the drag.
        case movingWindow(WindowHandle, original: CGRect)
        /// Not a window drag; nothing more to do until the button is released.
        case ignored
    }

    static let probeDistance: CGFloat = 10
    static let confirmDistance: CGFloat = 6
    /// A window often starts moving a little after the pointer does, so one
    /// look is not enough; after this many looks with no movement, give up.
    static let maxChecks = 20
    /// Lets the app that owns the window finish its own drag before the frame is set.
    static let applyDelay: TimeInterval = 0.06

    private let context: ModuleContext
    private let windows: WindowControlling
    private let mouse: MouseDragSource
    private let modifiers: ModifierWatching
    private let pointer: @MainActor () -> CGPoint
    private let screens: @MainActor () -> [SnapScreen]

    private var drag: Drag = .idle
    private var monitor: ScheduledTask?
    private var pendingApply: ScheduledTask?
    /// Where the tiles are on screen, and the display they belong to, while shown.
    private var tiles: (contentRect: CGRect, screen: SnapScreen)?
    private var isActive = false

    /// A window Perch has snapped, so that the next arrow steps on from there
    /// and restoring knows where to go back to.
    private struct Snapped {
        let window: WindowHandle
        var original: CGRect
        var target: CGRect
        /// The frame the app actually took, which may differ from `target`.
        var result: CGRect
        var layoutID: String

        func isStillSnapped(_ frame: CGRect) -> Bool {
            SnapGeometry.isNear(frame, target) || SnapGeometry.isNear(frame, result)
        }
    }

    private var snapped: [Snapped] = []
    static let maxRemembered = 40
    /// The window last minimised from the keyboard. Another app is in front by
    /// then, so ↑ brings this one back only if pressed soon after.
    private var minimized: (window: WindowHandle, at: Date)?
    static let unminimizeWindow: TimeInterval = 3

    /// The windows to choose from while the switcher shows, last used first.
    @Published private(set) var switchList: [SwitchableWindow] = []
    @Published private(set) var switchIndex = 0
    enum Grouping: Equatable { case adding, added, alreadyHere, failed }
    /// What happened to the highlighted window when it was added to the group.
    @Published private(set) var grouping: Grouping?

    /// The switcher while it shows: the window in use when it opened, the keys
    /// that keep it open, and what to let go of when it closes.
    private struct Switching {
        var start: (window: WindowHandle, number: CGWindowID?)?
        var held: KeyCombo.Modifiers
        var tasks: [ScheduledTask] = []
    }
    private var switching: Switching?
    /// Windows in the order they were last used, with their numbers where known.
    private var recent: [(window: WindowHandle, number: CGWindowID?)] = []
    private var activations: ScheduledTask?
    private var pendingNote: ScheduledTask?
    static let activationSettle: TimeInterval = 0.5
    private var pendingGroup: ScheduledTask?
    private var switcherID: String { context.moduleID + ".switcher" }
    /// A window takes a moment to reach the side, so adding it is tried a few times.
    static let groupRetry: TimeInterval = 0.2
    static let groupAttempts = 6
    /// Stage Manager's animation after adding one.
    static let groupSettle: TimeInterval = 0.6

    init(
        context: ModuleContext,
        windows: WindowControlling? = nil,
        mouse: MouseDragSource? = nil,
        modifiers: ModifierWatching? = nil,
        screens: @escaping @MainActor () -> [SnapScreen] = WindowSystem.screens,
        pointer: @escaping @MainActor () -> CGPoint = MediaSystem.pointerLocation
    ) {
        self.pointer = pointer
        self.modifiers = modifiers ?? SystemModifierWatcher()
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
        for command in SnapCommand.allCases {
            context.addHotkey(command.hotkey) { [weak self] in self?.perform(command) }
        }
        activations = windows.onAppActivated { [weak self] in
            self?.appActivated()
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
        context.removeHotkeys()
        snapped = []
        minimized = nil
        recent = []
        activations?.cancel()
        activations = nil
        pendingNote?.cancel()
        pendingNote = nil
        pendingGroup?.cancel()
        pendingGroup = nil
        closeSwitcher()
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
            snapLog.debug("down trusted=\(self.isTrusted)")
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
                snapLog.debug("probe: no movable window under pointer")
                return
            }
            drag = .probing(window: window, frame: frame, at: point, checks: 0)
            snapLog.debug("probe: window frame \(String(describing: frame))")
        case .probing(let window, let frame, let start, let checks):
            guard distance(point, start) >= Self.confirmDistance else { return }
            guard let current = windows.frame(of: window) else {
                drag = .ignored
                return
            }
            if SnapGeometry.isMove(from: frame, to: current) {
                drag = .movingWindow(window, original: frame)
                snapLog.debug("confirm: window drag after \(checks + 1) checks")
                updateTiles(at: point)
            } else if SnapGeometry.isResize(from: frame, to: current) || checks + 1 >= Self.maxChecks {
                drag = .ignored
                snapLog.debug("confirm: not a window drag, was \(String(describing: frame)) now \(String(describing: current))")
            } else {
                // Not moving yet: look again a little further on.
                drag = .probing(window: window, frame: frame, at: point, checks: checks + 1)
            }
        case .movingWindow:
            updateTiles(at: point)
        }
    }

    private func released() {
        defer {
            drag = .idle
            hideTiles()
        }
        guard case .movingWindow(let window, let original) = drag,
              let tiles,
              let layout = layouts.first(where: { $0.id == hoveredLayoutID }) else { return }
        pendingApply?.cancel()
        pendingApply = context.scheduler.schedule(after: Self.applyDelay) { [weak self] in
            self?.pendingApply = nil
            self?.snap(window, to: layout, on: tiles.screen, original: original)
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
            guard let rect = context.overlays?.presentOverlay(overlay, at: point) else {
                snapLog.debug("tiles: no notch to show them in")
                return
            }
            snapLog.debug("tiles shown at \(String(describing: rect))")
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

    // MARK: - Buttons in the panel and shortcuts

    /// Snaps the front app's focused window.
    func apply(_ layout: SnapLayout) {
        guard let (window, _, screen) = focusedWindow() else { return }
        snap(window, to: layout, on: screen)
    }

    /// Carries out a keyboard command on the front app's focused window.
    func perform(_ command: SnapCommand) {
        guard isActive else { return }
        let last = minimized
        minimized = nil
        if command == .up, let last, context.now().timeIntervalSince(last.at) < Self.unminimizeWindow {
            windows.setMinimized(false, last.window)
            return
        }
        if command == .nextWindow || command == .previousWindow {
            step(command)
            return
        }
        guard let (window, frame, screen) = focusedWindow() else { return }
        if command == .previousDisplay || command == .nextDisplay {
            move(window, frame: frame, from: screen, offset: command == .nextDisplay ? 1 : -1)
            return
        }
        switch command.step(from: currentLayout(of: window, frame: frame, on: screen)) {
        case .nothing:
            break
        case .layout(let id):
            snap(window, to: id, on: screen)
        case .across(let id, let offset):
            let destination = SnapGeometry.neighbour(of: screen, offset: offset, in: screens())
            // Moved first, so that the size to restore is carried across too.
            if destination != nil { move(window, frame: frame, from: screen, offset: offset) }
            snap(window, to: id, on: destination ?? screen)
        case .restore:
            if let index = snapped.firstIndex(where: { $0.window.isSame(as: window) }) {
                windows.setFrame(snapped.remove(at: index).original, of: window)
            } else if command == .down {
                // Filled by hand, so there is no earlier size to go back to.
                minimize(window)
            } else {
                snap(window, to: command == .left ? "left-half" : "right-half", on: screen)
            }
        case .minimize:
            minimize(window)
        }
    }

    // MARK: - Switching windows

    /// Whether there are groups to add windows to.
    var canGroup: Bool { windows.hasStages }

    /// Looks twice: an app that has only just come forward may not have its
    /// window in place yet.
    private func appActivated() {
        guard windows.isTrusted else { return }
        if switching == nil { noteActiveWindow() }
        pendingNote?.cancel()
        pendingNote = context.scheduler.schedule(after: Self.activationSettle) { [weak self] in
            guard let self else { return }
            self.pendingNote = nil
            if self.switching == nil { self.noteActiveWindow() }
        }
    }

    /// Moves the used window to the front of the order, and returns it.
    @discardableResult
    private func noteActiveWindow() -> (window: WindowHandle, number: CGWindowID?)? {
        guard let window = windows.activeWindow() else { return nil }
        let known = recent.first { $0.window.isSame(as: window) }?.number
        recent.removeAll { $0.window.isSame(as: window) }
        recent.insert((window, windows.number(of: window) ?? known), at: 0)
        if recent.count > Self.maxRemembered { recent.removeLast() }
        return recent[0]
    }

    /// Opens the switcher, or moves its highlight along. The window is switched
    /// to when the shortcut's modifier keys are let go.
    private func step(_ command: SnapCommand) {
        let offset = command == .nextWindow ? 1 : -1
        if switching != nil {
            grouping = nil
            switchIndex = (switchIndex + offset + switchList.count) % switchList.count
            return
        }
        refreshTrust()
        guard isTrusted else { return }
        let start = noteActiveWindow()
        let open = windows.openWindows()
        recent.removeAll { known in known.number == nil && !open.contains { $0.handle.isSame(as: known.window) } }
        let used = recent.compactMap { known in open.first { $0.handle.isSame(as: known.window) } }
        let list = used + open.filter { window in !used.contains { $0.handle.isSame(as: window.handle) } }
        guard !list.isEmpty else { return }

        // The window in use comes first, so the next one is the last used before it.
        let startsInList = start.map { list[0].handle.isSame(as: $0.window) } ?? false
        switchList = list
        switchIndex = offset < 0 ? list.count - 1 : startsInList ? 1 % list.count : 0
        // App names only: window titles can be private.
        snapLog.debug("switch: \(list.map(\.appName).joined(separator: ", "), privacy: .public)")
        let held = context.hotkeyCombo(command.rawValue)?.modifiers.subtracting(.shift) ?? []
        switching = Switching(start: start, held: held)
        // A quick tap may be over already.
        guard !held.isEmpty, modifiers.held.isSuperset(of: held) else { return finishSwitching() }

        switching?.tasks = [
            modifiers.start { [weak self] now in
                if !now.isSuperset(of: held) { self?.finishSwitching() }
            },
            context.borrowKey(KeyCombo(kVK_Escape, held)) { [weak self] in self?.closeSwitcher() },
            windows.hasStages ? context.borrowKey(KeyCombo(kVK_Return, held)) { [weak self] in self?.addToGroup() } : nil,
        ].compactMap { $0 }
        showSwitcher()
    }

    private func finishSwitching() {
        guard switching != nil, switchList.indices.contains(switchIndex) else { return closeSwitcher() }
        let chosen = switchList[switchIndex].handle
        closeSwitcher()
        snapLog.debug("switch: chosen")
        windows.bringForward(chosen)
    }

    private func showSwitcher() {
        guard let screen = screens().first(where: { $0.frame.contains(pointer()) }) ?? screens().first else { return }
        let overlay = NotchOverlay(id: switcherID, contentSize: WindowSwitcherView.size(count: switchList.count)) {
            WindowSwitcherView(model: self)
        }
        _ = context.overlays?.presentOverlay(overlay, at: CGPoint(x: screen.frame.midX, y: screen.frame.midY))
    }

    private func closeSwitcher() {
        guard let closing = switching else { return }
        switching = nil
        closing.tasks.forEach { $0.cancel() }
        context.overlays?.dismissOverlay(id: switcherID)
        switchList = []
        grouping = nil
    }

    // MARK: - Stage Manager groups

    /// Adds the highlighted window to the group in the middle.
    private func addToGroup() {
        guard let start = switching?.start, pendingGroup == nil, grouping != .added,
              switchList.indices.contains(switchIndex) else { return }
        let window = switchList[switchIndex].handle
        if windows.number(of: window) != nil {
            grouping = .alreadyHere
            return
        }
        if let number = numberAtSide(of: window), windows.addToStage(number) != nil {
            snapLog.debug("group: added directly")
            grouping = .added
            return
        }
        // It cannot be picked out at the side: bring it to the middle, and add
        // the group it replaced instead. The result is the same.
        guard let number = start.number else {
            grouping = .failed
            return
        }
        snapLog.debug("group: the other way round")
        grouping = .adding
        windows.bringForward(window)
        addBack([number], to: window, attemptsLeft: Self.groupAttempts, isFirst: true)
    }

    /// The number of a window at the side: remembered from when it was last in
    /// use, or the only one its app has there that is not another window's.
    private func numberAtSide(of window: WindowHandle) -> CGWindowID? {
        let candidates = windows.numbersAtSide(sameAppAs: window)
        if let known = recent.first(where: { $0.window.isSame(as: window) })?.number {
            return candidates.contains(known) ? known : nil
        }
        let others = recent.compactMap(\.number)
        let left = candidates.filter { !others.contains($0) }
        return left.count == 1 ? left[0] : nil
    }

    /// Adds the windows in `numbers`, then the rest of the group they came from.
    private func addBack(_ numbers: [CGWindowID], to window: WindowHandle, attemptsLeft: Int, isFirst: Bool) {
        pendingGroup = nil
        guard let number = numbers.first else { return finishGrouping(.added, window) }
        if let others = windows.addToStage(number) {
            let left = isFirst ? others : Array(numbers.dropFirst())
            pendingGroup = context.scheduler.schedule(after: Self.groupSettle) { [weak self] in
                self?.addBack(left, to: window, attemptsLeft: Self.groupAttempts, isFirst: false)
            }
        } else if attemptsLeft > 1 {
            pendingGroup = context.scheduler.schedule(after: Self.groupRetry) { [weak self] in
                self?.addBack(numbers, to: window, attemptsLeft: attemptsLeft - 1, isFirst: isFirst)
            }
        } else {
            snapLog.debug("group: not at the side")
            finishGrouping(isFirst ? .failed : .added, window)
        }
    }

    private func finishGrouping(_ result: Grouping, _ window: WindowHandle) {
        // The windows added took over; go back to the chosen one.
        if result == .added { windows.bringForward(window) }
        if grouping == .adding { grouping = result }
    }

    private func minimize(_ window: WindowHandle) {
        windows.setMinimized(true, window)
        minimized = (window, context.now())
    }

    /// The layout a window is in: the one Perch put it in, or else one it
    /// happens to match.
    private func currentLayout(of window: WindowHandle, frame: CGRect, on screen: SnapScreen) -> String? {
        if let last = record(for: window) {
            if last.isStillSnapped(frame) { return last.layoutID }
            // Moved or resized by hand since: no longer snapped.
            snapped.removeAll { $0.window.isSame(as: window) }
        }
        guard let primary = screens().first else { return nil }
        return layouts.first {
            SnapGeometry.isNear(frame, SnapGeometry.targetFrame(
                for: $0, visibleFrame: screen.visibleFrame, primaryHeight: primary.frame.height
            ), tolerance: 4)
        }?.id
    }

    private func snap(_ window: WindowHandle, to layoutID: String, on screen: SnapScreen) {
        guard let layout = layouts.first(where: { $0.id == layoutID }) else { return }
        snap(window, to: layout, on: screen)
    }

    private func focusedWindow() -> (WindowHandle, CGRect, SnapScreen)? {
        refreshTrust()
        guard isTrusted,
              let window = windows.focusedWindow(),
              let frame = windows.frame(of: window),
              let screen = SnapGeometry.screen(forWindow: frame, in: screens()) else { return nil }
        return (window, frame, screen)
    }

    // MARK: - Snapping

    private func record(for window: WindowHandle) -> Snapped? {
        snapped.first { $0.window.isSame(as: window) }
    }

    /// Places a window, remembering where it was. `original` overrides that for
    /// a window that has just been dragged away from its place.
    private func snap(
        _ window: WindowHandle,
        to layout: SnapLayout,
        on screen: SnapScreen,
        original: CGRect? = nil
    ) {
        guard let primary = screens().first, let before = original ?? windows.frame(of: window) else { return }
        let target = SnapGeometry.targetFrame(
            for: layout,
            visibleFrame: screen.visibleFrame,
            primaryHeight: primary.frame.height
        )
        // Going from one snapped place to another keeps the first original.
        let last = record(for: window)
        let restoreTo = last.flatMap { $0.isStillSnapped(before) ? $0.original : nil } ?? before

        windows.setFrame(target, of: window)
        remember(Snapped(
            window: window, original: restoreTo, target: target,
            result: windows.frame(of: window) ?? target, layoutID: layout.id
        ))
    }

    private func move(_ window: WindowHandle, frame: CGRect, from screen: SnapScreen, offset: Int) {
        let all = screens()
        guard let primary = all.first,
              let destination = SnapGeometry.neighbour(of: screen, offset: offset, in: all) else { return }
        func moved(_ rect: CGRect) -> CGRect {
            SnapGeometry.movedFrame(rect, from: screen, to: destination, primaryHeight: primary.frame.height)
        }
        let target = moved(frame)
        windows.setFrame(target, of: window)
        // A snapped window stays snapped on the new display.
        if var last = record(for: window), last.isStillSnapped(frame) {
            last.original = moved(last.original)
            last.target = target
            last.result = windows.frame(of: window) ?? target
            remember(last)
        }
    }

    private func remember(_ entry: Snapped) {
        snapped.removeAll { $0.window.isSame(as: entry.window) }
        snapped.append(entry)
        if snapped.count > Self.maxRemembered { snapped.removeFirst() }
    }

    private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat {
        hypot(a.x - b.x, a.y - b.y)
    }
}
