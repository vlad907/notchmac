import Testing
@testable import PerchKit

@MainActor
@Suite struct NotchViewModelTests {
    private let scheduler = ManualScheduler()
    private let timing = NotchViewModel.Timing()

    private func makeModel() -> NotchViewModel {
        NotchViewModel(scheduler: scheduler, timing: timing)
    }

    @Test func hoverExpandsOnlyAfterTheDwell() {
        let model = makeModel()
        model.pointerEntered()
        #expect(!model.isExpanded)
        scheduler.advance(by: timing.hoverDwell)
        #expect(model.isExpanded)
    }

    @Test func pointerPassingThroughDoesNotExpand() {
        let model = makeModel()
        model.pointerEntered()
        scheduler.advance(by: timing.hoverDwell / 2)
        model.pointerExited()
        scheduler.advance(by: 5)
        #expect(!model.isExpanded)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func leavingCollapsesAfterTheGracePeriod() {
        let model = makeModel()
        model.activate()
        model.pointerExited()
        #expect(model.isExpanded)
        scheduler.advance(by: timing.exitGrace)
        #expect(!model.isExpanded)
    }

    @Test func reenteringDuringTheGracePeriodKeepsItOpen() {
        let model = makeModel()
        model.activate()
        model.pointerExited()
        scheduler.advance(by: timing.exitGrace / 2)
        model.pointerEntered()
        scheduler.advance(by: 5)
        #expect(model.isExpanded)
    }

    @Test func hoverDoesNothingWhenHoverExpansionIsOff() {
        let model = makeModel()
        model.expandOnHover = false
        model.pointerEntered()
        scheduler.advance(by: 5)
        #expect(!model.isExpanded)
        model.activate()
        #expect(model.isExpanded)
    }

    @Test func interactionLockHoldsTheNotchOpen() {
        let model = makeModel()
        model.activate()
        model.beginInteractionLock()
        model.pointerExited()
        scheduler.advance(by: 5)
        #expect(model.isExpanded)

        model.endInteractionLock()
        scheduler.advance(by: timing.exitGrace)
        #expect(!model.isExpanded)
    }

    @Test func windowCallbacksBracketTheAnimation() {
        let model = makeModel()
        var events: [String] = []
        model.willExpand = { [weak model] in
            events.append("willExpand:\(model?.isExpanded == true)")
        }
        model.didCollapse = { events.append("didCollapse") }

        model.activate()
        #expect(events == ["willExpand:false"])

        model.collapse()
        #expect(events == ["willExpand:false"])
        scheduler.advance(by: timing.collapseSettle)
        #expect(events == ["willExpand:false", "didCollapse"])
    }

    @Test func reexpandingBeforeSettleSkipsTheShrink() {
        let model = makeModel()
        var collapses = 0
        model.didCollapse = { collapses += 1 }

        model.activate()
        model.collapse()
        scheduler.advance(by: timing.collapseSettle / 2)
        model.activate()
        scheduler.advance(by: 5)

        #expect(model.isExpanded)
        #expect(collapses == 0)
    }

    @Test func idleModelSchedulesNothing() {
        _ = makeModel()
        #expect(scheduler.pendingCount == 0)
    }
}
