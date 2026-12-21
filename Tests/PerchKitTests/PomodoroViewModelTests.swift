import Foundation
import Testing
@testable import PerchKit

@MainActor
@Suite struct PomodoroViewModelTests {
    @MainActor
    final class Recorder {
        var liveActivities: [Bool] = []
        var sounds: [String] = []
    }

    private let suiteName = "perch.tests.\(UUID().uuidString)"
    private let defaults: UserDefaults
    private let scheduler = ManualScheduler()
    private let recorder = Recorder()
    private let t0 = Date(timeIntervalSinceReferenceDate: 2_000_000)

    init() {
        defaults = UserDefaults(suiteName: suiteName)!
        defaults.removePersistentDomain(forName: suiteName)
    }

    private func makeModel() -> PomodoroViewModel {
        let recorder = recorder
        let scheduler = scheduler
        let t0 = t0
        let context = ModuleContext(
            moduleID: "pomodoro",
            defaults: defaults,
            storageDirectory: URL(fileURLWithPath: NSTemporaryDirectory()),
            scheduler: scheduler,
            now: { t0.addingTimeInterval(scheduler.now) },
            liveActivitySink: { recorder.liveActivities.append($0 != nil) }
        )
        return PomodoroViewModel(context: context, playSound: { recorder.sounds.append($0) })
    }

    @Test func anIdleTimerSchedulesNothingAndShowsNothing() {
        let model = makeModel()
        model.activate()
        #expect(scheduler.pendingCount == 0)
        #expect(recorder.liveActivities == [false])
        #expect(model.timeText == "25:00")
    }

    @Test func runningTicksOncePerSecond() {
        let model = makeModel()
        model.activate()
        model.toggle()
        #expect(scheduler.pendingCount == 1)
        #expect(recorder.liveActivities.last == true)

        scheduler.advance(by: 1)
        #expect(model.timeText == "24:59")
        #expect(scheduler.pendingCount == 1)

        scheduler.advance(by: 59)
        #expect(model.timeText == "24:00")
    }

    @Test func pausingStopsTheTicksButKeepsTheStripItem() {
        let model = makeModel()
        model.activate()
        model.toggle()
        scheduler.advance(by: 10)
        model.toggle()

        #expect(scheduler.pendingCount == 0)
        #expect(recorder.liveActivities.last == true)
        scheduler.advance(by: 600)
        #expect(model.timeText == "24:50")
    }

    @Test func completingAPhasePlaysTheSoundOnceAndStops() {
        let model = makeModel()
        model.activate()
        model.toggle()
        scheduler.advance(by: 25 * 60)

        #expect(recorder.sounds == ["Glass"])
        #expect(model.engine.phase == .shortBreak)
        #expect(model.engine.isIdle)
        #expect(scheduler.pendingCount == 0)
        #expect(recorder.liveActivities.last == false)
    }

    @Test func soundCanBeTurnedOff() {
        let model = makeModel()
        model.soundEnabled = false
        model.activate()
        model.toggle()
        scheduler.advance(by: 25 * 60)
        #expect(recorder.sounds.isEmpty)
    }

    @Test func autoStartKeepsTickingIntoTheBreak() {
        let model = makeModel()
        var config = model.config
        config.autoStartNext = true
        model.config = config
        model.activate()
        model.toggle()
        scheduler.advance(by: 25 * 60)

        #expect(model.engine.phase == .shortBreak)
        #expect(model.engine.isRunning)
        #expect(scheduler.pendingCount == 1)
    }

    @Test func deactivatingLeavesNoScheduledWork() {
        let model = makeModel()
        model.activate()
        model.toggle()
        model.deactivate()

        #expect(scheduler.pendingCount == 0)
        #expect(recorder.liveActivities.last == false)
        let posts = recorder.liveActivities.count
        scheduler.advance(by: 3600)
        #expect(recorder.liveActivities.count == posts)
        #expect(recorder.sounds.isEmpty)
    }

    @Test func resetAndSkipStopTheTicks() {
        let model = makeModel()
        model.activate()
        model.toggle()
        model.reset()
        #expect(scheduler.pendingCount == 0)
        #expect(model.timeText == "25:00")

        model.toggle()
        model.skip()
        #expect(scheduler.pendingCount == 0)
        #expect(model.engine.phase == .shortBreak)
        #expect(model.timeText == "05:00")
    }

    @Test func settingsPersistAcrossInstances() {
        let first = makeModel()
        var config = first.config
        config.workMinutes = 40
        config.cyclesBeforeLongBreak = 3
        config.autoStartNext = true
        first.config = config
        first.soundEnabled = false
        first.soundName = "Hero"

        let second = makeModel()
        #expect(second.config == config)
        #expect(second.soundEnabled == false)
        #expect(second.soundName == "Hero")
        #expect(second.timeText == "40:00")
    }

    @Test func timeIsFormattedRoundingUpToTheSecond() {
        #expect(PomodoroViewModel.format(0) == "00:00")
        #expect(PomodoroViewModel.format(0.2) == "00:01")
        #expect(PomodoroViewModel.format(59.9) == "01:00")
        #expect(PomodoroViewModel.format(1500) == "25:00")
        #expect(PomodoroViewModel.format(6000) == "100:00")
    }
}
