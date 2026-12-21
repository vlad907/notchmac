import Foundation
@testable import PerchKit

/// A fake clock: scheduled work runs only when the test advances time.
@MainActor
final class ManualScheduler: Scheduling {
    private final class Entry: ScheduledTask {
        let fireAt: TimeInterval
        var work: (@MainActor () -> Void)?

        init(fireAt: TimeInterval, work: @escaping @MainActor () -> Void) {
            self.fireAt = fireAt
            self.work = work
        }

        func cancel() { work = nil }
    }

    private(set) var now: TimeInterval = 0
    private var entries: [Entry] = []

    /// Scheduled work that has neither run nor been cancelled.
    var pendingCount: Int {
        entries.filter { $0.work != nil }.count
    }

    @discardableResult
    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> ScheduledTask {
        let entry = Entry(fireAt: now + delay, work: work)
        entries.append(entry)
        return entry
    }

    func advance(by interval: TimeInterval) {
        let target = now + interval
        while let next = entries
            .filter({ $0.work != nil && $0.fireAt <= target })
            .min(by: { $0.fireAt < $1.fireAt }) {
            now = next.fireAt
            let work = next.work
            next.work = nil
            work?()
        }
        entries.removeAll { $0.work == nil }
        now = target
    }
}
