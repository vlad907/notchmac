import Combine
import Foundation

/// Decides which module's live activity the collapsed strip shows.
///
/// - With none, the strip is empty and nothing is scheduled.
/// - With one, it is shown and nothing is scheduled.
/// - With several, they take turns every `interval` seconds, in module order.
/// - Only the highest priority present takes part, so a transient high-priority
///   item (a later HUD or notice) pre-empts the rotation until it expires.
@MainActor
public final class LiveActivityRotator: ObservableObject {
    @Published public private(set) var current: LiveActivity?

    public var interval: TimeInterval

    private let scheduler: Scheduling
    private var activities: [String: LiveActivity] = [:]
    private var order: [String] = []
    private var currentID: String?
    private var rotation: ScheduledTask?
    private var expiries: [String: ScheduledTask] = [:]

    public init(scheduler: Scheduling, interval: TimeInterval = 6) {
        self.scheduler = scheduler
        self.interval = interval
    }

    public var activityCount: Int { activities.count }

    /// Module ids in display order; rotation follows it.
    public func setOrder(_ order: [String]) {
        self.order = order
        reconcile()
    }

    /// Sets, replaces or (with `nil`) removes a module's live activity.
    public func update(moduleID: String, activity: LiveActivity?) {
        expiries[moduleID]?.cancel()
        expiries[moduleID] = nil
        activities[moduleID] = activity

        if let lifetime = activity?.expiresAfter {
            expiries[moduleID] = scheduler.schedule(after: lifetime) { [weak self] in
                self?.update(moduleID: moduleID, activity: nil)
            }
        }
        reconcile()
    }

    public func removeAll() {
        expiries.values.forEach { $0.cancel() }
        expiries.removeAll()
        activities.removeAll()
        reconcile()
    }

    // MARK: - Private

    /// Ids taking part in the rotation: those at the highest priority present.
    private var candidates: [String] {
        guard let top = activities.values.map(\.priority).max() else { return [] }
        let ids = activities.filter { $0.value.priority == top }.keys
        let ordered = order.filter(ids.contains)
        let unordered = ids.filter { !order.contains($0) }.sorted()
        return ordered + unordered
    }

    private func reconcile() {
        let candidates = candidates

        if let currentID, candidates.contains(currentID) {
            // Same item, possibly with new content. The rotation keeps its pace.
            current = activities[currentID]
        } else {
            currentID = candidates.first
            current = currentID.flatMap { activities[$0] }
            stopRotation()
        }

        if candidates.count >= 2 {
            if rotation == nil { scheduleRotation() }
        } else {
            stopRotation()
        }
    }

    private func scheduleRotation() {
        rotation = scheduler.schedule(after: interval) { [weak self] in
            self?.advance()
        }
    }

    private func stopRotation() {
        rotation?.cancel()
        rotation = nil
    }

    private func advance() {
        rotation = nil
        let candidates = candidates
        guard candidates.count >= 2 else { return }
        let index = currentID.flatMap(candidates.firstIndex) ?? -1
        let next = candidates[(index + 1) % candidates.count]
        currentID = next
        current = activities[next]
        scheduleRotation()
    }
}
