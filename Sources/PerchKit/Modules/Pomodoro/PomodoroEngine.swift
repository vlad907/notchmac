import Foundation

public enum PomodoroPhase: String, Equatable, Sendable {
    case work, shortBreak, longBreak

    public var title: String {
        switch self {
        case .work: return "Focus"
        case .shortBreak: return "Short break"
        case .longBreak: return "Long break"
        }
    }

    public var isBreak: Bool { self != .work }
}

public struct PomodoroConfig: Equatable, Sendable {
    public var workMinutes = 25
    public var shortBreakMinutes = 5
    public var longBreakMinutes = 15
    /// Focus sessions before a long break.
    public var cyclesBeforeLongBreak = 4
    /// Start the next phase automatically when one finishes.
    public var autoStartNext = false

    public init() {}

    public func duration(of phase: PomodoroPhase) -> TimeInterval {
        let minutes: Int
        switch phase {
        case .work: minutes = workMinutes
        case .shortBreak: minutes = shortBreakMinutes
        case .longBreak: minutes = longBreakMinutes
        }
        return TimeInterval(max(1, minutes) * 60)
    }
}

/// The Pomodoro timer as a pure state machine. It holds no timer of its own:
/// callers pass the current time in, which makes every transition testable.
public struct PomodoroEngine: Equatable {
    public enum Status: Equatable {
        case idle
        case running(endsAt: Date)
        case paused(remaining: TimeInterval)
    }

    public var config: PomodoroConfig
    public private(set) var phase: PomodoroPhase = .work
    public private(set) var status: Status = .idle
    public private(set) var completedFocusSessions = 0

    public init(config: PomodoroConfig = PomodoroConfig()) {
        self.config = config
    }

    public var isRunning: Bool {
        if case .running = status { return true }
        return false
    }

    public var isIdle: Bool { status == .idle }

    /// Focus sessions done in the current cycle, for the progress dots.
    public var sessionsInCycle: Int {
        let cycle = max(1, config.cyclesBeforeLongBreak)
        if phase == .longBreak { return cycle }
        return completedFocusSessions % cycle
    }

    public func remaining(now: Date) -> TimeInterval {
        switch status {
        case .idle: return config.duration(of: phase)
        case .running(let endsAt): return max(0, endsAt.timeIntervalSince(now))
        case .paused(let remaining): return remaining
        }
    }

    /// Fraction of the current phase that has elapsed, 0 to 1.
    public func progress(now: Date) -> Double {
        let total = config.duration(of: phase)
        guard total > 0 else { return 0 }
        return min(1, max(0, 1 - remaining(now: now) / total))
    }

    /// Starts the current phase, or resumes it if paused.
    public mutating func start(now: Date) {
        switch status {
        case .idle:
            status = .running(endsAt: now.addingTimeInterval(config.duration(of: phase)))
        case .paused(let remaining):
            status = .running(endsAt: now.addingTimeInterval(remaining))
        case .running:
            break
        }
    }

    public mutating func pause(now: Date) {
        guard case .running(let endsAt) = status else { return }
        status = .paused(remaining: max(0, endsAt.timeIntervalSince(now)))
    }

    /// Stops the current phase and rewinds it to its full length.
    public mutating func reset() {
        status = .idle
    }

    /// Abandons the current phase and moves to the next one, stopped.
    /// A skipped focus session does not count as completed.
    public mutating func skip() {
        phase = phase == .work ? nextBreak() : .work
        status = .idle
    }

    /// Call whenever time has passed. Returns the phase that just finished, if any.
    @discardableResult
    public mutating func tick(now: Date) -> PomodoroPhase? {
        guard case .running(let endsAt) = status, now >= endsAt else { return nil }

        let finished = phase
        if finished == .work {
            completedFocusSessions += 1
            phase = nextBreak()
        } else {
            phase = .work
        }
        status = config.autoStartNext
            ? .running(endsAt: now.addingTimeInterval(config.duration(of: phase)))
            : .idle
        return finished
    }

    private func nextBreak() -> PomodoroPhase {
        let cycle = max(1, config.cyclesBeforeLongBreak)
        let dueForLong = completedFocusSessions > 0 && completedFocusSessions % cycle == 0
        return dueForLong ? .longBreak : .shortBreak
    }
}
