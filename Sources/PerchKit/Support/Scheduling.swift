import Foundation

/// A handle to delayed work that can be cancelled.
public protocol ScheduledTask: AnyObject {
    func cancel()
}

/// Abstraction over "run this later" so time-based logic can be unit-tested
/// with a fake clock. Nothing in Perch creates a `Timer` directly.
@MainActor
public protocol Scheduling: AnyObject {
    @discardableResult
    func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> ScheduledTask
}

/// Real scheduler backed by the main dispatch queue.
@MainActor
public final class MainScheduler: Scheduling {
    private final class WorkItemTask: ScheduledTask {
        let item: DispatchWorkItem
        init(item: DispatchWorkItem) { self.item = item }
        func cancel() { item.cancel() }
    }

    public init() {}

    @discardableResult
    public func schedule(after delay: TimeInterval, _ work: @escaping @MainActor () -> Void) -> ScheduledTask {
        let item = DispatchWorkItem {
            MainActor.assumeIsolated { work() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
        return WorkItemTask(item: item)
    }
}
