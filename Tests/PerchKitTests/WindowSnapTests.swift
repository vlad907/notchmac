import Carbon.HIToolbox
import AppKit
import SwiftUI
import Testing
@testable import PerchKit

@Suite struct SnapGeometryTests {
    /// A 1736 x 1133 notched display: 40 pt menu bar, 70 pt Dock.
    private let screen = SnapScreen(
        frame: CGRect(x: 0, y: 0, width: 1736, height: 1133),
        visibleFrame: CGRect(x: 0, y: 70, width: 1736, height: 1023)
    )

    private func layout(_ id: String) -> SnapLayout {
        SnapLayout.all.first { $0.id == id }!
    }

    @Test func layoutsHaveUniqueIDsAndStayInsideTheScreen() {
        #expect(Set(SnapLayout.all.map(\.id)).count == SnapLayout.all.count)
        for layout in SnapLayout.all {
            #expect(layout.unit.minX >= 0 && layout.unit.minY >= 0)
            #expect(layout.unit.maxX <= 1.0001 && layout.unit.maxY <= 1.0001)
        }
    }

    @Test func targetFramesUseTopLeftCoordinatesBelowTheMenuBar() {
        let left = SnapGeometry.targetFrame(for: layout("left-half"), visibleFrame: screen.visibleFrame, primaryHeight: 1133)
        #expect(left == CGRect(x: 0, y: 40, width: 868, height: 1023))

        let bottomRight = SnapGeometry.targetFrame(for: layout("bottom-right"), visibleFrame: screen.visibleFrame, primaryHeight: 1133)
        #expect(bottomRight.minX == 868)
        #expect(bottomRight.maxX == 1736)
        #expect(bottomRight.maxY == 1063)

        let full = SnapGeometry.targetFrame(for: layout("maximize"), visibleFrame: screen.visibleFrame, primaryHeight: 1133)
        #expect(full == CGRect(x: 0, y: 40, width: 1736, height: 1023))
    }

    @Test func thirdsMeetWithoutGapsOrOverlap() {
        let frames = ["left-third", "center-third", "right-third"].map {
            SnapGeometry.targetFrame(for: layout($0), visibleFrame: screen.visibleFrame, primaryHeight: 1133)
        }
        #expect(frames[0].maxX == frames[1].minX)
        #expect(frames[1].maxX == frames[2].minX)
        #expect(frames[2].maxX == 1736)
    }

    @Test func targetFrameOnADisplayToTheRightAndAbove() {
        // A second display placed to the right of, and higher than, the primary one.
        let visible = CGRect(x: 1736, y: 300, width: 1920, height: 1055)
        let right = SnapGeometry.targetFrame(for: layout("right-half"), visibleFrame: visible, primaryHeight: 1133)
        #expect(right == CGRect(x: 2696, y: -222, width: 960, height: 1055))
    }

    @Test func tilesAreLaidOutInRows() {
        let frames = SnapGeometry.tileFrames(count: 12)
        #expect(frames.count == 12)
        #expect(frames[0].origin == .zero)
        #expect(frames[5].maxX == SnapGeometry.contentSize(count: 12).width)
        #expect(frames[6].minX == 0)
        #expect(frames[11].maxY == SnapGeometry.contentSize(count: 12).height)
        #expect(SnapGeometry.contentSize(count: 12) == CGSize(width: 424, height: 96))
    }

    @Test func aPointOnScreenMapsToTheTileDrawnThere() {
        // Content area whose top-left is at (600, 1080) in AppKit coordinates.
        let content = CGRect(x: 600, y: 984, width: 424, height: 96)
        #expect(SnapGeometry.tileIndex(at: CGPoint(x: 610, y: 1070), contentRect: content, count: 12) == 0)
        #expect(SnapGeometry.tileIndex(at: CGPoint(x: 1020, y: 1070), contentRect: content, count: 12) == 5)
        #expect(SnapGeometry.tileIndex(at: CGPoint(x: 610, y: 990), contentRect: content, count: 12) == 6)
        // In the gap between the first two tiles: the nearer one wins.
        #expect(SnapGeometry.tileIndex(at: CGPoint(x: 667, y: 1070), contentRect: content, count: 12) == 0)
        #expect(SnapGeometry.tileIndex(at: CGPoint(x: 669, y: 1070), contentRect: content, count: 12) == 1)
        // Well outside.
        #expect(SnapGeometry.tileIndex(at: CGPoint(x: 400, y: 1070), contentRect: content, count: 12) == nil)
        #expect(SnapGeometry.tileIndex(at: CGPoint(x: 610, y: 900), contentRect: content, count: 12) == nil)
    }

    @Test func theActivationZoneIsTheTopCentreOfTheScreen() {
        let zone = SnapGeometry.activationZone(screenFrame: screen.frame, contentWidth: 424)
        #expect(zone.contains(CGPoint(x: 868, y: 1100)))
        #expect(zone.contains(CGPoint(x: 868, y: 920)))
        #expect(!zone.contains(CGPoint(x: 868, y: 880)))
        #expect(!zone.contains(CGPoint(x: 200, y: 1100)))
        #expect(zone.maxY == 1133)
    }

    @Test func aMoveChangesTheOriginButNotTheSize() {
        let start = CGRect(x: 100, y: 100, width: 800, height: 600)
        #expect(SnapGeometry.isMove(from: start, to: start.offsetBy(dx: 12, dy: -9)))
        #expect(!SnapGeometry.isMove(from: start, to: start))
        // Resizing from the top-left corner moves the origin too.
        #expect(!SnapGeometry.isMove(from: start, to: CGRect(x: 112, y: 91, width: 788, height: 609)))
    }

    @Test func aDockedWindowSitsCentredUnderTheMenuBar() {
        let frame = SnapGeometry.dockedFrame(size: CGSize(width: 820, height: 600), screen: screen, primaryHeight: 1133)
        #expect(frame == CGRect(x: 458, y: 40, width: 820, height: 600))

        // A Dock on the right narrows the usable area; a small display clamps the size.
        let small = SnapScreen(
            frame: CGRect(x: 0, y: 0, width: 800, height: 600),
            visibleFrame: CGRect(x: 0, y: 0, width: 740, height: 575)
        )
        let clamped = SnapGeometry.dockedFrame(size: CGSize(width: 820, height: 600), screen: small, primaryHeight: 600)
        #expect(clamped == CGRect(x: 0, y: 25, width: 740, height: 575))
    }

    @Test func aWindowBelongsToTheDisplayHoldingItsCentre() {
        let second = SnapScreen(
            frame: CGRect(x: 1736, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1736, y: 0, width: 1920, height: 1055)
        )
        let onSecond = CGRect(x: 2000, y: 200, width: 600, height: 400)
        #expect(SnapGeometry.screen(forWindow: onSecond, in: [screen, second]) == second)
        #expect(SnapGeometry.screen(forWindow: CGRect(x: 10, y: 50, width: 600, height: 400), in: [screen, second]) == screen)
        #expect(SnapGeometry.screen(forWindow: onSecond, in: []) == nil)
    }
}

@MainActor
final class FakeWindow: WindowHandle {
    var frame: CGRect
    var isMinimized = false
    init(frame: CGRect) { self.frame = frame }
    func isSame(as other: WindowHandle) -> Bool { self === other }
}

@MainActor
final class FakeModifiers: ModifierWatching {
    var held: KeyCombo.Modifiers = [.option]
    var handler: (@MainActor (KeyCombo.Modifiers) -> Void)?
    func start(handler: @escaping @MainActor (KeyCombo.Modifiers) -> Void) -> ScheduledTask {
        self.handler = handler
        return FakeHotkeys.Token { [weak self] in MainActor.assumeIsolated { self?.handler = nil } }
    }
}

@MainActor
final class FakeWindows: WindowControlling {
    var isTrusted = true
    var trustRequests = 0
    var windowUnderPointer: FakeWindow?
    var focused: FakeWindow?
    var appWindows: [String: FakeWindow] = [:]
    var appLookups = 0
    var lookups = 0
    var applied: [CGRect] = []

    func requestTrust() { trustRequests += 1 }

    func window(at point: CGPoint) -> WindowHandle? {
        lookups += 1
        return windowUnderPointer
    }

    func focusedWindow() -> WindowHandle? { focused }

    func window(ofAppWithBundleID bundleID: String) -> WindowHandle? {
        appLookups += 1
        return appWindows[bundleID]
    }

    func frame(of window: WindowHandle) -> CGRect? { (window as? FakeWindow)?.frame }

    func setFrame(_ frame: CGRect, of window: WindowHandle) {
        applied.append(frame)
        (window as? FakeWindow)?.frame = frame
    }

    func setMinimized(_ minimized: Bool, _ window: WindowHandle) {
        (window as? FakeWindow)?.isMinimized = minimized
        // The next window comes to the front.
        if minimized { focused = nil }
    }

    var open: [FakeWindow] = []
    var icon: NSImage?
    var forward: [FakeWindow] = []
    var activated: (@MainActor () -> Void)?
    func onAppActivated(_ handler: @escaping @MainActor () -> Void) -> ScheduledTask {
        activated = handler
        return FakeHotkeys.Token { [weak self] in MainActor.assumeIsolated { self?.activated = nil } }
    }

    func openWindows() -> [SwitchableWindow] {
        // Front to back, as apps list them.
        let front = open.filter { $0 === focused } + open.filter { $0 !== focused }
        return front.map { SwitchableWindow(handle: $0, appName: "App", title: "", icon: icon) }
    }

    func activeWindow() -> WindowHandle? { focused }

    var hasStages = true
    /// Windows at the side, by number (their place in `open`).
    var atSide: Set<CGWindowID> = []
    var added: [CGWindowID] = []
    private func id(_ window: WindowHandle) -> CGWindowID? { open.firstIndex { $0 === window }.map(CGWindowID.init) }
    func number(of window: WindowHandle) -> CGWindowID? { id(window).flatMap { atSide.contains($0) ? nil : $0 } }
    /// All windows here belong to one app.
    func numbersAtSide(sameAppAs window: WindowHandle) -> [CGWindowID] { atSide.sorted() }
    /// Windows sharing one group at the side.
    var groupAtSide: [CGWindowID] = []
    func addToStage(_ number: CGWindowID) -> [CGWindowID]? {
        guard atSide.remove(number) != nil else { return nil }
        added.append(number)
        groupAtSide.removeAll { $0 == number }
        return groupAtSide
    }

    func bringForward(_ window: WindowHandle) {
        guard let window = window as? FakeWindow else { return }
        forward.append(window)
        focused = window
        activated?()
    }
}

@MainActor
final class FakeMouse: MouseDragSource {
    final class Token: ScheduledTask {
        var isCancelled = false
        func cancel() { isCancelled = true }
    }

    private var handler: (@MainActor (MouseDragEvent) -> Void)?
    private(set) var token: Token?

    var isWatching: Bool { token?.isCancelled == false }

    func start(handler: @escaping @MainActor (MouseDragEvent) -> Void) -> ScheduledTask {
        self.handler = handler
        let token = Token()
        self.token = token
        return token
    }

    func send(_ kind: MouseDragEvent.Kind, _ x: CGFloat, _ y: CGFloat) {
        guard isWatching else { return }
        handler?(MouseDragEvent(kind: kind, location: CGPoint(x: x, y: y)))
    }
}

@MainActor
final class FakeOverlays: NotchOverlayPresenting {
    /// Where the tiles land: top-left of the content at (656, 1087) in AppKit coordinates.
    var contentRect: CGRect? = CGRect(x: 656, y: 991, width: 424, height: 96)
    var presented: [String] = []
    var dismissed: [String] = []
    var isShowing = false

    func presentOverlay(_ overlay: NotchOverlay, at point: CGPoint) -> CGRect? {
        guard let contentRect else { return nil }
        presented.append(overlay.id)
        isShowing = true
        return contentRect
    }

    func dismissOverlay(id: String) {
        dismissed.append(id)
        isShowing = false
    }
}

@MainActor
@Suite struct WindowSnapViewModelTests {
    private let suiteName = "perch.tests.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let scheduler = ManualScheduler()
    private let windows = FakeWindows()
    private let mouse = FakeMouse()
    private let modifiers = FakeModifiers()
    private let overlays = FakeOverlays()
    private let keys = FakeHotkeys()
    private let displays = Displays()

    @MainActor
    final class Displays {
        var extra: [SnapScreen] = []
    }
    private let screen = SnapScreen(
        frame: CGRect(x: 0, y: 0, width: 1736, height: 1133),
        visibleFrame: CGRect(x: 0, y: 70, width: 1736, height: 1023)
    )

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeModel() -> WindowSnapViewModel {
        let screen = screen
        let context = ModuleContext(
            moduleID: "windows",
            defaults: defaults,
            storageDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            scheduler: scheduler,
            overlays: overlays,
            hotkeys: HotkeyCenter(registrar: keys, defaults: defaults),
            liveActivitySink: { _ in }
        )
        let displays = displays
        return WindowSnapViewModel(context: context, windows: windows, mouse: mouse, modifiers: modifiers, screens: { [screen] + displays.extra })
    }

    /// Presses on a window's title bar at (400, 600) and drags it far enough to be recognised.
    private func beginWindowDrag() -> FakeWindow {
        let window = FakeWindow(frame: CGRect(x: 200, y: 500, width: 800, height: 600))
        windows.windowUnderPointer = window
        mouse.send(.down, 400, 600)
        mouse.send(.dragged, 400, 612)
        window.frame = window.frame.offsetBy(dx: 0, dy: -20)
        mouse.send(.dragged, 400, 620)
        return window
    }

    @Test func droppingAWindowOnATileSnapsIt() {
        let model = makeModel()
        model.activate()
        _ = beginWindowDrag()
        #expect(!overlays.isShowing)

        // Up to the notch, over the first tile (left half).
        mouse.send(.dragged, 670, 1070)
        #expect(overlays.isShowing)
        #expect(model.hoveredLayoutID == "left-half")

        mouse.send(.up, 670, 1070)
        #expect(!overlays.isShowing)
        #expect(windows.applied.isEmpty)

        scheduler.advance(by: 0.1)
        #expect(windows.applied == [CGRect(x: 0, y: 40, width: 868, height: 1023)])
    }

    @Test func theHighlightedTileFollowsThePointer() {
        let model = makeModel()
        model.activate()
        _ = beginWindowDrag()
        mouse.send(.dragged, 670, 1070)
        mouse.send(.dragged, 742, 1070)
        #expect(model.hoveredLayoutID == "right-half")
        mouse.send(.dragged, 670, 1000)
        #expect(model.hoveredLayoutID == "top-left")
        #expect(overlays.presented.count == 1)
    }

    @Test func releasingBesideTheTilesLeavesTheWindowAlone() {
        let model = makeModel()
        model.activate()
        _ = beginWindowDrag()
        mouse.send(.dragged, 500, 1070)
        #expect(overlays.isShowing)
        #expect(model.hoveredLayoutID == nil)
        mouse.send(.up, 500, 1070)
        scheduler.advance(by: 1)
        #expect(windows.applied.isEmpty)
        #expect(!overlays.isShowing)
    }

    @Test func leavingTheTopOfTheScreenHidesTheTiles() {
        let model = makeModel()
        model.activate()
        _ = beginWindowDrag()
        mouse.send(.dragged, 670, 1070)
        mouse.send(.dragged, 670, 500)
        #expect(!overlays.isShowing)
        #expect(model.hoveredLayoutID == nil)
        mouse.send(.up, 670, 500)
        scheduler.advance(by: 1)
        #expect(windows.applied.isEmpty)
    }

    @Test func aDragThatMovesNoWindowNeverShowsTiles() {
        let model = makeModel()
        model.activate()
        // Selecting text: there is a window under the pointer but it stays put.
        windows.windowUnderPointer = FakeWindow(frame: CGRect(x: 200, y: 500, width: 800, height: 600))
        mouse.send(.down, 400, 600)
        mouse.send(.dragged, 400, 612)
        mouse.send(.dragged, 400, 620)
        mouse.send(.dragged, 670, 1070)
        #expect(overlays.presented.isEmpty)
        // One look to find the window; nothing more for the rest of the drag.
        #expect(windows.lookups == 1)
    }

    @Test func aWindowThatStartsMovingLateIsStillRecognised() {
        let model = makeModel()
        model.activate()
        let window = FakeWindow(frame: CGRect(x: 200, y: 500, width: 800, height: 600))
        windows.windowUnderPointer = window
        mouse.send(.down, 400, 600)
        mouse.send(.dragged, 400, 612)
        // The pointer keeps going but the window has not caught up yet.
        mouse.send(.dragged, 400, 620)
        mouse.send(.dragged, 400, 628)
        window.frame = window.frame.offsetBy(dx: 0, dy: -25)
        mouse.send(.dragged, 400, 636)
        mouse.send(.dragged, 670, 1070)
        #expect(overlays.isShowing)
        #expect(model.hoveredLayoutID == "left-half")
    }

    @Test func itStopsLookingAtAWindowThatNeverMoves() {
        let model = makeModel()
        model.activate()
        let window = FakeWindow(frame: CGRect(x: 200, y: 500, width: 800, height: 600))
        windows.windowUnderPointer = window
        mouse.send(.down, 400, 300)
        for step in 1...40 { mouse.send(.dragged, 400, 300 + CGFloat(step) * 10) }
        // Moving now is too late: this drag was written off.
        window.frame = window.frame.offsetBy(dx: 0, dy: -300)
        mouse.send(.dragged, 670, 1070)
        #expect(overlays.presented.isEmpty)
    }

    @Test func resizingAWindowIsNotADrag() {
        let model = makeModel()
        model.activate()
        let window = FakeWindow(frame: CGRect(x: 200, y: 500, width: 800, height: 600))
        windows.windowUnderPointer = window
        mouse.send(.down, 200, 633)
        mouse.send(.dragged, 212, 645)
        window.frame = CGRect(x: 220, y: 480, width: 780, height: 620)
        mouse.send(.dragged, 220, 653)
        mouse.send(.dragged, 670, 1070)
        #expect(overlays.presented.isEmpty)
    }

    @Test func aClickWithoutMovementLooksAtNothing() {
        let model = makeModel()
        model.activate()
        mouse.send(.down, 400, 600)
        mouse.send(.dragged, 402, 601)
        mouse.send(.up, 402, 601)
        #expect(windows.lookups == 0)
    }

    @Test func withoutPermissionItAsksOnceAndStaysOutOfTheWay() {
        windows.isTrusted = false
        let model = makeModel()
        model.activate()
        #expect(windows.trustRequests == 1)
        #expect(!model.isTrusted)

        windows.windowUnderPointer = FakeWindow(frame: .zero)
        mouse.send(.down, 400, 600)
        mouse.send(.dragged, 400, 640)
        mouse.send(.dragged, 670, 1070)
        #expect(windows.lookups == 0)
        #expect(overlays.presented.isEmpty)

        model.deactivate()
        makeModel().activate()
        #expect(windows.trustRequests == 1)
    }

    @Test func permissionGrantedLaterIsPickedUpOnTheNextDrag() {
        windows.isTrusted = false
        let model = makeModel()
        model.activate()
        windows.isTrusted = true
        _ = beginWindowDrag()
        mouse.send(.dragged, 670, 1070)
        #expect(model.isTrusted)
        #expect(overlays.isShowing)
    }

    @Test func aDisplayWithoutANotchPanelShowsNoTiles() {
        overlays.contentRect = nil
        let model = makeModel()
        model.activate()
        _ = beginWindowDrag()
        mouse.send(.dragged, 670, 1070)
        mouse.send(.up, 670, 1070)
        scheduler.advance(by: 1)
        #expect(model.hoveredLayoutID == nil)
        #expect(windows.applied.isEmpty)
    }

    @Test func turningTheModuleOffStopsWatchingTheMouse() {
        let model = makeModel()
        model.activate()
        #expect(mouse.isWatching)
        _ = beginWindowDrag()
        mouse.send(.dragged, 670, 1070)
        mouse.send(.up, 670, 1070)

        model.deactivate()
        #expect(!mouse.isWatching)
        #expect(!overlays.isShowing)
        // The snap that was about to happen is cancelled too.
        scheduler.advance(by: 1)
        #expect(windows.applied.isEmpty)
        #expect(scheduler.pendingCount == 0)
    }

    // MARK: - Keyboard

    private func press(_ command: SnapCommand) { keys.press(command.hotkey.defaultCombo!) }

    private func focus(_ frame: CGRect) -> FakeWindow {
        let window = FakeWindow(frame: frame)
        windows.focused = window
        return window
    }

    private let leftHalf = CGRect(x: 0, y: 40, width: 868, height: 1023)
    private let rightHalf = CGRect(x: 868, y: 40, width: 868, height: 1023)
    private let full = CGRect(x: 0, y: 40, width: 1736, height: 1023)
    private let normal = CGRect(x: 300, y: 200, width: 500, height: 400)

    @Test func upStepsFromBottomQuarterToFullSizeAndStops() {
        let model = makeModel()
        model.activate()
        let window = focus(normal)
        press(.bottomLeft)
        press(.up)
        #expect(window.frame == leftHalf)
        press(.up)
        #expect(window.frame == CGRect(x: 0, y: 40, width: 868, height: 512))
        press(.up)
        #expect(window.frame == full)
        let count = windows.applied.count
        press(.up)
        #expect(windows.applied.count == count)
    }

    @Test func upFillsTheScreenFromAnyOrdinaryPlace() {
        let model = makeModel()
        model.activate()
        let window = focus(normal)
        press(.up)
        #expect(window.frame == full)
    }

    @Test func downStepsBackRestoresAndFinallyMinimises() {
        let model = makeModel()
        model.activate()
        let window = focus(normal)
        press(.up)
        press(.down)
        #expect(window.frame == normal)

        press(.right)
        press(.down)
        #expect(window.frame == CGRect(x: 868, y: 552, width: 868, height: 511))
        #expect(!window.isMinimized)
        press(.down)
        #expect(window.isMinimized)

        // Straight back up again, in its old place.
        press(.up)
        #expect(!window.isMinimized)
        #expect(window.frame.minY == 552)
    }

    @Test func anotherShortcutForgetsTheMinimisedWindow() {
        let model = makeModel()
        model.activate()
        let first = focus(normal)
        press(.down)
        #expect(first.isMinimized)
        let second = focus(normal)
        press(.left)
        press(.up)
        #expect(first.isMinimized)
        #expect(second.frame.height == 512)
    }

    @Test func leftAndRightGoThroughTheNormalSizeAndWrapOnOneDisplay() {
        let model = makeModel()
        model.activate()
        let window = focus(normal)
        let frames = (0..<4).map { _ -> CGRect in press(.left); return window.frame }
        #expect(frames == [leftHalf, rightHalf, normal, leftHalf])
        press(.right)
        #expect(window.frame == normal)
        press(.right)
        #expect(window.frame == rightHalf)
    }

    @Test func quartersMoveSideways() {
        let model = makeModel()
        model.activate()
        let window = focus(normal)
        press(.topLeft)
        press(.right)
        #expect(window.frame == CGRect(x: 868, y: 40, width: 868, height: 512))
        press(.left)
        #expect(window.frame.minX == 0)
    }

    @Test func goingPastTheEdgeCrossesToTheNextDisplay() {
        displays.extra = [SnapScreen(
            frame: CGRect(x: 1736, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1736, y: 0, width: 1920, height: 1055)
        )]
        let model = makeModel()
        model.activate()
        let window = focus(normal)
        press(.right)
        press(.right)
        #expect(window.frame == CGRect(x: 1736, y: 78, width: 960, height: 1055))
        // Restoring keeps it on the new display.
        press(.right)
        #expect(window.frame.minX > 1736 && window.frame.width < 960)
    }

    @Test func aWindowMovedByHandStartsAfresh() {
        let model = makeModel()
        model.activate()
        let window = focus(normal)
        press(.left)
        window.frame = CGRect(x: 400, y: 300, width: 868, height: 700)
        press(.up)
        #expect(window.frame == full)
        press(.down)
        #expect(window.frame == CGRect(x: 400, y: 300, width: 868, height: 700))
    }

    @Test func aWindowFilledByHandStillSteps() {
        let model = makeModel()
        model.activate()
        let window = focus(full)
        press(.up)
        #expect(windows.applied.isEmpty)
        press(.down)
        #expect(window.isMinimized)
    }

    @Test func eachWindowRemembersItsOwnSize() {
        let model = makeModel()
        model.activate()
        let first = focus(CGRect(x: 10, y: 50, width: 500, height: 400))
        press(.left)
        let second = focus(CGRect(x: 700, y: 90, width: 600, height: 300))
        press(.right)
        windows.focused = first
        press(.right)
        #expect(first.frame == CGRect(x: 10, y: 50, width: 500, height: 400))
        #expect(second.frame.minX == 868)
    }

    @Test func aWindowSnappedByDraggingCanBeRestored() {
        let model = makeModel()
        model.activate()
        let window = beginWindowDrag()
        mouse.send(.dragged, 670, 1070)
        mouse.send(.up, 670, 1070)
        scheduler.advance(by: 0.1)
        windows.focused = window
        press(.right)
        #expect(window.frame == CGRect(x: 200, y: 500, width: 800, height: 600))
    }

    @Test func movingToAnotherDisplayKeepsTheWindowsShareOfIt() {
        displays.extra = [SnapScreen(
            frame: CGRect(x: 1736, y: 0, width: 1920, height: 1080),
            visibleFrame: CGRect(x: 1736, y: 0, width: 1920, height: 1055)
        )]
        let model = makeModel()
        model.activate()
        let window = focus(CGRect(x: 300, y: 200, width: 500, height: 400))
        press(.left)
        press(.nextDisplay)
        #expect(window.frame == CGRect(x: 1736, y: 78, width: 960, height: 1055))

        // Still counts as snapped there, so the arrows step on.
        press(.up)
        #expect(window.frame.minX == 1736 && window.frame.height < 600)
        press(.nextDisplay)
        #expect(window.frame.minX == 0)
    }

    @Test func withOneDisplayMovingDoesNothing() {
        let model = makeModel()
        model.activate()
        _ = focus(CGRect(x: 300, y: 200, width: 500, height: 400))
        press(.nextDisplay)
        #expect(windows.applied.isEmpty)
    }

    // MARK: - Switching windows

    private func openThree() -> [FakeWindow] {
        windows.open = (0..<3).map { FakeWindow(frame: CGRect(x: CGFloat($0) * 10, y: 50, width: 500, height: 400)) }
        windows.focused = windows.open[0]
        return windows.open
    }

    private func letGo() { modifiers.handler?([]) }

    @Test func aTapGoesBackToTheWindowUsedBefore() {
        let model = makeModel()
        model.activate()
        let all = openThree()
        press(.nextWindow)
        #expect(overlays.isShowing && windows.forward.isEmpty)
        letGo()
        #expect(windows.focused === all[1])
        #expect(!overlays.isShowing && model.switchList.isEmpty)
        press(.nextWindow)
        letGo()
        #expect(windows.focused === all[0])
        // Let go before Perch heard of the press.
        modifiers.held = []
        press(.nextWindow)
        #expect(windows.focused === all[1] && !overlays.isShowing)
    }

    @Test func holdingMovesTheHighlightAndOnlySwitchesOnce() {
        let model = makeModel()
        model.activate()
        let all = openThree()
        for _ in 0..<4 { press(.nextWindow) }
        #expect(model.switchIndex == 1)
        press(.previousWindow)
        press(.previousWindow)
        #expect(model.switchIndex == 2)
        // ⇧ coming and going does not count as letting go.
        modifiers.handler?([.option, .shift])
        #expect(windows.forward.isEmpty)
        letGo()
        #expect(windows.forward.count == 1 && windows.focused === all[2])
    }

    @Test func windowsUsedByClickingCountToo() {
        let model = makeModel()
        model.activate()
        let all = openThree()
        windows.activated?()
        windows.focused = all[2]
        windows.activated?()
        press(.nextWindow)
        letGo()
        #expect(windows.focused === all[0])
    }

    @Test func aWindowThatAppearsAfterItsAppIsStillCounted() {
        let model = makeModel()
        model.activate()
        let all = openThree()
        windows.focused = nil
        windows.activated?()
        windows.focused = all[2]
        scheduler.advance(by: 1)
        windows.focused = all[0]
        press(.nextWindow)
        letGo()
        #expect(windows.focused === all[2])
    }

    @Test func escCancelsAndTheBorrowedKeysAreGivenBack() {
        let model = makeModel()
        model.activate()
        _ = openThree()
        let before = keys.handlers.count
        press(.nextWindow)
        #expect(keys.handlers.count == before + 2)
        keys.press(KeyCombo(kVK_Escape, [.option]))
        #expect(windows.forward.isEmpty && !overlays.isShowing)
        #expect(keys.handlers.count == before && modifiers.handler == nil)

        press(.nextWindow)
        model.deactivate()
        #expect(keys.handlers.isEmpty && modifiers.handler == nil && windows.activated == nil)
    }

    private func pressAdd() { keys.press(KeyCombo(kVK_Return, [.option])) }

    @Test func returnAddsTheHighlightedWindowToTheGroup() {
        let model = makeModel()
        model.activate()
        let all = openThree()
        windows.atSide = [1]
        press(.nextWindow)
        pressAdd()
        #expect(windows.added == [1] && windows.forward.isEmpty)
        #expect(model.grouping == .added && overlays.isShowing)
        letGo()
        #expect(windows.focused === all[1])
    }

    @Test func aWindowAlreadyInTheGroupIsLeftAlone() {
        let model = makeModel()
        model.activate()
        _ = openThree()
        press(.nextWindow)
        pressAdd()
        #expect(model.grouping == .alreadyHere && windows.added.isEmpty)
    }

    @Test func aWindowThatCannotBePickedOutIsGroupedTheOtherWayRound() {
        let model = makeModel()
        model.activate()
        let all = openThree()
        // Two of the same app, neither used before.
        windows.atSide = [1, 2]
        press(.nextWindow)
        pressAdd()
        #expect(windows.focused === all[1] && model.grouping == .adding)
        windows.atSide = [0, 2]
        windows.groupAtSide = [0, 2]
        scheduler.advance(by: 4)
        #expect(windows.added == [0, 2])
        #expect(model.grouping == .added && windows.focused === all[1])
        #expect(scheduler.pendingCount == 0)

        letGo()
        scheduler.advance(by: 1)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func groupingGivesUpAndNeedsStageManager() {
        let model = makeModel()
        model.activate()
        _ = openThree()
        windows.atSide = [1, 2]
        press(.nextWindow)
        pressAdd()
        windows.atSide = []
        scheduler.advance(by: 4)
        #expect(model.grouping == .failed && scheduler.pendingCount == 0)
        letGo()

        windows.hasStages = false
        let before = keys.handlers.count
        press(.nextWindow)
        #expect(keys.handlers.count == before + 1)
    }

    @Test func theIconRowStaysAroundTheCurrentWindow() {
        #expect(WindowSwitcherView.shown(count: 4, index: 3) == 0..<4)
        #expect(WindowSwitcherView.shown(count: 30, index: 0) == 0..<11)
        #expect(WindowSwitcherView.shown(count: 30, index: 15) == 10..<21)
        #expect(WindowSwitcherView.shown(count: 30, index: 29) == 19..<30)
    }

    @Test func shortcutsAreReleasedWithTheModuleAndNeedPermission() {
        windows.isTrusted = false
        let model = makeModel()
        model.activate()
        #expect(keys.handlers.count == SnapCommand.allCases.count)
        _ = focus(CGRect(x: 300, y: 200, width: 500, height: 400))
        press(.left)
        #expect(windows.applied.isEmpty)
        model.deactivate()
        #expect(keys.handlers.isEmpty)
    }

    @Test func aLayoutButtonPlacesTheFrontWindow() {
        let model = makeModel()
        model.activate()
        windows.focused = FakeWindow(frame: CGRect(x: 300, y: 200, width: 500, height: 400))
        model.apply(SnapLayout.all.first { $0.id == "right-half" }!)
        #expect(windows.applied == [CGRect(x: 868, y: 40, width: 868, height: 1023)])

        windows.focused = nil
        model.apply(SnapLayout.all[0])
        #expect(windows.applied.count == 1)
    }
}

@MainActor
@Suite struct NotchOverlayTests {
    private let overlay = NotchOverlay(id: "windows", contentSize: CGSize(width: 424, height: 96)) { EmptyView() }

    @Test func overlayGeometryPutsTheContentBelowTheNotch() {
        let size = NotchGeometry.overlayPanelSize(content: overlay.contentSize, notchHeight: 40, screenWidth: 1736)
        #expect(size == CGSize(width: 468, height: 156))
        let panel = CGRect(x: 634, y: 977, width: 468, height: 156)
        let content = NotchGeometry.overlayContentRect(panelFrame: panel, content: overlay.contentSize, notchHeight: 40)
        #expect(content == CGRect(x: 656, y: 991, width: 424, height: 96))
    }

    @Test func hoverDoesNotOpenThePanelDuringOrJustAfterAnOverlay() {
        let scheduler = ManualScheduler()
        let model = NotchViewModel(scheduler: scheduler)
        var collapses = 0
        model.didCollapse = { collapses += 1 }

        model.showOverlay(overlay)
        model.pointerEntered()
        scheduler.advance(by: 1)
        #expect(!model.isExpanded)

        // The drag ends with the pointer still over the notch.
        model.hideOverlay(id: "windows")
        #expect(model.overlay == nil)
        model.pointerEntered()
        scheduler.advance(by: 0.2)
        #expect(!model.isExpanded)
        scheduler.advance(by: 1)
        #expect(collapses == 1)

        // Leaving and coming back works as usual.
        model.pointerExited()
        model.pointerEntered()
        scheduler.advance(by: NotchViewModel.Timing().hoverDwell)
        #expect(model.isExpanded)
    }

    @Test func hidingAnotherModulesOverlayDoesNothing() {
        let model = NotchViewModel(scheduler: ManualScheduler())
        model.showOverlay(overlay)
        model.hideOverlay(id: "media")
        #expect(model.overlay?.id == "windows")
    }
}
