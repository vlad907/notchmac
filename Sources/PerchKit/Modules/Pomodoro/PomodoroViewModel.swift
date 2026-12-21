import AppKit
import Combine

/// Drives the Pomodoro engine with real time. It schedules a tick only while
/// the timer is running; idle, paused or deactivated, nothing is scheduled.
@MainActor
final class PomodoroViewModel: ObservableObject {
    static let soundNames = ["Glass", "Ping", "Hero", "Submarine", "Purr"]

    @Published private(set) var engine: PomodoroEngine
    @Published private(set) var now: Date
    @Published var soundEnabled: Bool {
        didSet { context.defaults.set(soundEnabled, for: "soundEnabled") }
    }
    @Published var soundName: String {
        didSet { context.defaults.set(soundName, for: "soundName") }
    }

    private let context: ModuleContext
    private let playSound: @MainActor (String) -> Void
    private var tickTask: ScheduledTask?
    private var isActive = false

    init(context: ModuleContext, playSound: @escaping @MainActor (String) -> Void = PomodoroViewModel.playSystemSound) {
        self.context = context
        self.playSound = playSound

        var config = PomodoroConfig()
        let defaults = context.defaults
        config.workMinutes = Int(defaults.double("workMinutes", default: Double(config.workMinutes)))
        config.shortBreakMinutes = Int(defaults.double("shortBreakMinutes", default: Double(config.shortBreakMinutes)))
        config.longBreakMinutes = Int(defaults.double("longBreakMinutes", default: Double(config.longBreakMinutes)))
        config.cyclesBeforeLongBreak = Int(defaults.double("cyclesBeforeLongBreak", default: Double(config.cyclesBeforeLongBreak)))
        config.autoStartNext = defaults.bool("autoStartNext", default: config.autoStartNext)

        engine = PomodoroEngine(config: config)
        now = context.now()
        soundEnabled = defaults.bool("soundEnabled", default: true)
        soundName = defaults.string("soundName", default: Self.soundNames[0])
    }

    // MARK: - Derived state

    var config: PomodoroConfig {
        get { engine.config }
        set {
            guard newValue != engine.config else { return }
            engine.config = newValue
            let defaults = context.defaults
            defaults.set(newValue.workMinutes, for: "workMinutes")
            defaults.set(newValue.shortBreakMinutes, for: "shortBreakMinutes")
            defaults.set(newValue.longBreakMinutes, for: "longBreakMinutes")
            defaults.set(newValue.cyclesBeforeLongBreak, for: "cyclesBeforeLongBreak")
            defaults.set(newValue.autoStartNext, for: "autoStartNext")
            refresh()
        }
    }

    var remaining: TimeInterval { engine.remaining(now: now) }
    var progress: Double { engine.progress(now: now) }
    var timeText: String { Self.format(remaining) }

    static func format(_ interval: TimeInterval) -> String {
        let seconds = Int(interval.rounded(.up))
        return String(format: "%02d:%02d", seconds / 60, seconds % 60)
    }

    // MARK: - Module lifecycle

    func activate() {
        isActive = true
        refresh()
    }

    func deactivate() {
        isActive = false
        tickTask?.cancel()
        tickTask = nil
        context.setLiveActivity(nil)
    }

    // MARK: - User actions

    func toggle() {
        let current = context.now()
        if engine.isRunning {
            engine.pause(now: current)
        } else {
            engine.start(now: current)
        }
        refresh()
    }

    func reset() {
        engine.reset()
        refresh()
    }

    func skip() {
        engine.skip()
        refresh()
    }

    // MARK: - Private

    private func refresh() {
        now = context.now()
        publishLiveActivity()
        scheduleTick()
    }

    private func scheduleTick() {
        tickTask?.cancel()
        tickTask = nil
        guard isActive, engine.isRunning else { return }

        // Wake on the next whole second so the display changes on the beat.
        let remaining = engine.remaining(now: now)
        let fraction = remaining - remaining.rounded(.down)
        let delay = fraction > 0.05 ? fraction : min(1, max(remaining, 0.05))
        tickTask = context.scheduler.schedule(after: delay) { [weak self] in
            self?.tick()
        }
    }

    private func tick() {
        tickTask = nil
        if engine.tick(now: context.now()) != nil, soundEnabled {
            playSound(soundName)
        }
        refresh()
    }

    private func publishLiveActivity() {
        guard isActive else { return }
        guard !engine.isIdle else {
            context.setLiveActivity(nil)
            return
        }
        let progress = progress
        let text = timeText
        let dimmed = !engine.isRunning
        context.setLiveActivity(
            LiveActivity(id: context.moduleID) {
                ProgressRing(progress: progress, lineWidth: 2.5)
                    .frame(width: 15, height: 15)
            } trailing: {
                PomodoroStripLabel(text: text, dimmed: dimmed)
            }
        )
    }

    private static func playSystemSound(_ name: String) {
        NSSound(named: NSSound.Name(name))?.play()
    }
}
