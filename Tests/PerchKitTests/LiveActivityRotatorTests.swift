import SwiftUI
import Testing
@testable import PerchKit

@MainActor
@Suite struct LiveActivityRotatorTests {
    private let scheduler = ManualScheduler()

    private func makeRotator(order: [String] = ["a", "b", "c"]) -> LiveActivityRotator {
        let rotator = LiveActivityRotator(scheduler: scheduler, interval: 5)
        rotator.setOrder(order)
        return rotator
    }

    private func activity(_ id: String, priority: Int = 0, expiresAfter: TimeInterval? = nil) -> LiveActivity {
        LiveActivity(id: id, priority: priority, expiresAfter: expiresAfter) {
            EmptyView()
        } trailing: {
            EmptyView()
        }
    }

    @Test func emptyRotatorShowsNothingAndSchedulesNothing() {
        let rotator = makeRotator()
        #expect(rotator.current == nil)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func singleActivityIsShownWithoutATimer() {
        let rotator = makeRotator()
        rotator.update(moduleID: "b", activity: activity("b"))
        #expect(rotator.current?.id == "b")
        #expect(scheduler.pendingCount == 0)
    }

    @Test func severalActivitiesTakeTurnsInModuleOrder() {
        let rotator = makeRotator()
        rotator.update(moduleID: "c", activity: activity("c"))
        rotator.update(moduleID: "a", activity: activity("a"))
        #expect(rotator.current?.id == "c")
        #expect(scheduler.pendingCount == 1)

        scheduler.advance(by: 5)
        #expect(rotator.current?.id == "a")
        scheduler.advance(by: 5)
        #expect(rotator.current?.id == "c")
    }

    @Test func removingAnActivityStopsTheTimerWhenOneIsLeft() {
        let rotator = makeRotator()
        rotator.update(moduleID: "a", activity: activity("a"))
        rotator.update(moduleID: "b", activity: activity("b"))
        rotator.update(moduleID: "a", activity: nil)

        #expect(rotator.current?.id == "b")
        #expect(scheduler.pendingCount == 0)

        rotator.update(moduleID: "b", activity: nil)
        #expect(rotator.current == nil)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func updatingContentDoesNotResetTheRotation() {
        let rotator = makeRotator()
        rotator.update(moduleID: "a", activity: activity("a"))
        rotator.update(moduleID: "b", activity: activity("b"))

        scheduler.advance(by: 3)
        rotator.update(moduleID: "a", activity: activity("a"))
        rotator.update(moduleID: "b", activity: activity("b"))
        #expect(rotator.current?.id == "a")
        #expect(scheduler.pendingCount == 1)

        scheduler.advance(by: 2)
        #expect(rotator.current?.id == "b")
    }

    @Test func higherPriorityPreemptsThenExpires() {
        let rotator = makeRotator()
        rotator.update(moduleID: "a", activity: activity("a"))
        rotator.update(moduleID: "b", activity: activity("b"))

        rotator.update(moduleID: "c", activity: activity("c", priority: 10, expiresAfter: 2))
        #expect(rotator.current?.id == "c")

        scheduler.advance(by: 2)
        #expect(rotator.current?.id == "a")
        #expect(rotator.activityCount == 2)

        scheduler.advance(by: 5)
        #expect(rotator.current?.id == "b")
    }

    @Test func replacingATransientActivityCancelsItsExpiry() {
        let rotator = makeRotator()
        rotator.update(moduleID: "a", activity: activity("a", expiresAfter: 2))
        rotator.update(moduleID: "a", activity: activity("a"))
        scheduler.advance(by: 10)
        #expect(rotator.current?.id == "a")
    }

    @Test func removeAllClearsEverything() {
        let rotator = makeRotator()
        rotator.update(moduleID: "a", activity: activity("a", expiresAfter: 30))
        rotator.update(moduleID: "b", activity: activity("b"))
        rotator.removeAll()
        #expect(rotator.current == nil)
        #expect(scheduler.pendingCount == 0)
    }

    @Test func activitiesFromUnorderedModulesStillShow() {
        let rotator = makeRotator(order: [])
        rotator.update(moduleID: "z", activity: activity("z"))
        #expect(rotator.current?.id == "z")
    }
}
