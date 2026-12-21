import Foundation
import Testing
@testable import PerchKit

@Suite struct PomodoroEngineTests {
    private let t0 = Date(timeIntervalSinceReferenceDate: 1_000_000)

    private func at(_ seconds: TimeInterval) -> Date { t0.addingTimeInterval(seconds) }

    private func makeEngine(autoStart: Bool = false, cycles: Int = 4) -> PomodoroEngine {
        var config = PomodoroConfig()
        config.workMinutes = 25
        config.shortBreakMinutes = 5
        config.longBreakMinutes = 15
        config.cyclesBeforeLongBreak = cycles
        config.autoStartNext = autoStart
        return PomodoroEngine(config: config)
    }

    /// Runs one whole phase from `start`, returning the time it finished.
    private func runPhase(_ engine: inout PomodoroEngine, from start: Date) -> Date {
        let end = start.addingTimeInterval(engine.remaining(now: start))
        engine.start(now: start)
        engine.tick(now: end)
        return end
    }

    @Test func startsIdleInFocusWithFullTime() {
        let engine = makeEngine()
        #expect(engine.phase == .work)
        #expect(engine.isIdle)
        #expect(engine.remaining(now: t0) == 1500)
        #expect(engine.progress(now: t0) == 0)
    }

    @Test func runningCountsDown() {
        var engine = makeEngine()
        engine.start(now: t0)
        #expect(engine.isRunning)
        #expect(engine.remaining(now: at(300)) == 1200)
        #expect(engine.progress(now: at(750)) == 0.5)
    }

    @Test func tickBeforeTheEndChangesNothing() {
        var engine = makeEngine()
        engine.start(now: t0)
        #expect(engine.tick(now: at(1499)) == nil)
        #expect(engine.phase == .work)
        #expect(engine.isRunning)
    }

    @Test func finishingFocusMovesToAShortBreak() {
        var engine = makeEngine()
        engine.start(now: t0)
        #expect(engine.tick(now: at(1500)) == .work)
        #expect(engine.phase == .shortBreak)
        #expect(engine.isIdle)
        #expect(engine.completedFocusSessions == 1)
        #expect(engine.remaining(now: at(1500)) == 300)
    }

    @Test func finishingABreakReturnsToFocus() {
        var engine = makeEngine()
        var time = runPhase(&engine, from: t0)
        time = runPhase(&engine, from: time)
        #expect(engine.phase == .work)
        #expect(engine.completedFocusSessions == 1)
    }

    @Test func longBreakComesAfterTheConfiguredNumberOfSessions() {
        var engine = makeEngine(cycles: 2)
        var time = runPhase(&engine, from: t0)
        #expect(engine.phase == .shortBreak)
        time = runPhase(&engine, from: time)
        time = runPhase(&engine, from: time)
        #expect(engine.phase == .longBreak)
        #expect(engine.remaining(now: time) == 900)
        #expect(engine.sessionsInCycle == 2)

        time = runPhase(&engine, from: time)
        #expect(engine.phase == .work)
        #expect(engine.sessionsInCycle == 0)
        _ = runPhase(&engine, from: time)
        #expect(engine.phase == .shortBreak)
    }

    @Test func pauseFreezesTheRemainingTimeAndResumeContinues() {
        var engine = makeEngine()
        engine.start(now: t0)
        engine.pause(now: at(600))
        #expect(engine.status == .paused(remaining: 900))
        #expect(engine.remaining(now: at(5000)) == 900)
        #expect(engine.tick(now: at(5000)) == nil)

        engine.start(now: at(5000))
        #expect(engine.remaining(now: at(5100)) == 800)
        #expect(engine.tick(now: at(5900)) == .work)
    }

    @Test func pauseAndStartAreNoOpsInTheWrongState() {
        var engine = makeEngine()
        engine.pause(now: t0)
        #expect(engine.isIdle)

        engine.start(now: t0)
        engine.start(now: at(100))
        #expect(engine.remaining(now: at(100)) == 1400)
    }

    @Test func resetRewindsTheCurrentPhase() {
        var engine = makeEngine()
        engine.start(now: t0)
        engine.reset()
        #expect(engine.isIdle)
        #expect(engine.phase == .work)
        #expect(engine.remaining(now: at(700)) == 1500)
        #expect(engine.completedFocusSessions == 0)
    }

    @Test func skippingFocusDoesNotCountItAsCompleted() {
        var engine = makeEngine()
        engine.start(now: t0)
        engine.skip()
        #expect(engine.phase == .shortBreak)
        #expect(engine.isIdle)
        #expect(engine.completedFocusSessions == 0)

        engine.skip()
        #expect(engine.phase == .work)
    }

    @Test func autoStartRunsTheNextPhaseFromTheCompletionTime() {
        var engine = makeEngine(autoStart: true)
        engine.start(now: t0)
        // The Mac slept through the end; the break starts when it is noticed.
        #expect(engine.tick(now: at(2000)) == .work)
        #expect(engine.phase == .shortBreak)
        #expect(engine.status == .running(endsAt: at(2300)))
    }

    @Test func changingLengthsAffectsOnlyPhasesNotYetStarted() {
        var engine = makeEngine()
        engine.start(now: t0)
        engine.config.workMinutes = 50
        #expect(engine.remaining(now: at(60)) == 1440)

        engine.reset()
        #expect(engine.remaining(now: at(60)) == 3000)
    }

    @Test func nonsenseLengthsAreClampedToOneMinute() {
        var config = PomodoroConfig()
        config.workMinutes = 0
        config.cyclesBeforeLongBreak = 0
        var engine = PomodoroEngine(config: config)
        #expect(engine.remaining(now: t0) == 60)
        engine.start(now: t0)
        engine.tick(now: at(60))
        #expect(engine.phase == .longBreak)
    }
}
