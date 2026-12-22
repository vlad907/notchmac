import Combine
import SwiftUI

/// Sizes the root view needs to draw one notch.
public struct NotchMetrics: Equatable {
    public var notchSize: CGSize
    public var collapsedSize: CGSize
    public var expandedSize: CGSize
    public var hasHardwareNotch: Bool
    /// Size of the panel while a module overlay is showing.
    public var overlaySize: CGSize = .zero

    public static let zero = NotchMetrics(
        notchSize: .zero,
        collapsedSize: .zero,
        expandedSize: .zero,
        hasHardwareNotch: false
    )
}

/// Collapsed/expanded state for one notch, driven by pointer events.
///
/// - Hover expands only once the pointer rests on the notch. Browser tabs start
///   right below it, and a pointer that overshoots one must not open a panel
///   over the tabs.
/// - Leaving collapses after a grace period, so grazing the edge does not flicker.
/// - `willExpand` runs before the state changes and `didCollapse` after the
///   collapse animation has settled; the window controller uses them to grow
///   and shrink the window around the animation.
@MainActor
public final class NotchViewModel: ObservableObject {
    public struct Timing: Equatable {
        /// How long the pointer has to stay still on the notch.
        public var hoverDwell: TimeInterval = 0.35
        /// Movement, in points, that still counts as staying still.
        public var hoverSlop: CGFloat = 4
        /// How often to look for the pointer after a false exit.
        public var exitCheck: TimeInterval = 0.1
        public var exitGrace: TimeInterval = 0.30
        public var collapseSettle: TimeInterval = 0.45

        public init() {}
    }

    @Published public private(set) var isExpanded = false
    @Published public var metrics: NotchMetrics = .zero
    @Published public var selectedModuleID: String?
    /// A module-driven overlay; while set it replaces the strip and the panel.
    @Published public private(set) var overlay: NotchOverlay?

    public var expandOnHover = true
    /// The pointer's position while it is really over the notch, otherwise nil.
    /// macOS keeps a layer of its own over a hardware notch and reports that the
    /// pointer has left although it is still there, so an exit is checked here.
    public var pointerOverNotch: (() -> CGPoint?)?
    public var willExpand: (() -> Void)?
    public var didCollapse: (() -> Void)?

    private let scheduler: Scheduling
    private let timing: Timing
    private var isHovering = false
    /// Where the pointer was when the current dwell began.
    private var restPoint: CGPoint = .zero
    private var hoverSuppressed = false
    private var lockCount = 0
    private var pending: ScheduledTask?
    /// Runs only between a false exit and the pointer really leaving.
    private var exitWatch: ScheduledTask?
    private var settle: ScheduledTask?

    public init(scheduler: Scheduling, timing: Timing = Timing()) {
        self.scheduler = scheduler
        self.timing = timing
    }

    public func pointerEntered(at point: CGPoint = .zero) {
        stopExitWatch()
        // Coming back from a false exit; the dwell is still running.
        if isHovering, pending != nil { return pointerMoved(to: point) }
        isHovering = true
        cancelPending()
        // An overlay means something else is going on (a window drag); do not
        // open the panel underneath it.
        guard !isExpanded, expandOnHover, overlay == nil, !hoverSuppressed else { return }
        startDwell(at: point)
    }

    /// Movement over the notch. Starts the dwell again, if one is running.
    public func pointerMoved(to point: CGPoint) {
        guard pending != nil, !isExpanded,
              hypot(point.x - restPoint.x, point.y - restPoint.y) > timing.hoverSlop else { return }
        cancelPending()
        startDwell(at: point)
    }

    private func startDwell(at point: CGPoint) {
        restPoint = point
        pending = scheduler.schedule(after: timing.hoverDwell) { [weak self] in
            self?.pending = nil
            self?.setExpanded(true)
        }
    }

    public func pointerExited() {
        stopExitWatch()
        if isHovering, let point = pointerOverNotch?() {
            pointerMoved(to: point)
            exitWatch = scheduler.schedule(after: timing.exitCheck) { [weak self] in
                self?.pointerExited()
            }
            return
        }
        isHovering = false
        hoverSuppressed = false
        cancelPending()
        scheduleCollapseIfIdle()
    }

    /// A click on the collapsed strip.
    public func activate() {
        cancelPending()
        setExpanded(true)
    }

    public func collapse() {
        cancelPending()
        setExpanded(false)
    }

    /// Keeps the notch open while something is in progress that the pointer may
    /// leave the panel for, such as a menu or a drag. Balance with `endInteractionLock`.
    public func beginInteractionLock() {
        lockCount += 1
    }

    public func endInteractionLock() {
        lockCount = max(0, lockCount - 1)
        if lockCount == 0, !isHovering {
            scheduleCollapseIfIdle()
        }
    }

    /// Shows a module overlay. The window controller sizes the window first.
    public func showOverlay(_ overlay: NotchOverlay) {
        settle?.cancel()
        settle = nil
        withAnimation(DesignTokens.spring) { self.overlay = overlay }
    }

    public func hideOverlay(id: String) {
        guard overlay?.id == id else { return }
        withAnimation(DesignTokens.spring) { overlay = nil }
        // The pointer is usually still over the notch when a drag ends there;
        // that must not open the panel.
        hoverSuppressed = true
        settle?.cancel()
        settle = scheduler.schedule(after: timing.collapseSettle) { [weak self] in
            guard let self, self.overlay == nil else { return }
            self.hoverSuppressed = false
            self.didCollapse?()
        }
    }

    private func scheduleCollapseIfIdle() {
        guard isExpanded else { return }
        pending = scheduler.schedule(after: timing.exitGrace) { [weak self] in
            guard let self, !self.isHovering, self.lockCount == 0 else { return }
            self.setExpanded(false)
        }
    }

    private func stopExitWatch() {
        exitWatch?.cancel()
        exitWatch = nil
    }

    private func cancelPending() {
        pending?.cancel()
        pending = nil
    }

    private func setExpanded(_ expanded: Bool) {
        guard expanded != isExpanded else { return }
        settle?.cancel()
        settle = nil

        if expanded {
            willExpand?()
            withAnimation(DesignTokens.spring) { isExpanded = true }
        } else {
            withAnimation(DesignTokens.spring) { isExpanded = false }
            settle = scheduler.schedule(after: timing.collapseSettle) { [weak self] in
                guard let self, !self.isExpanded else { return }
                self.didCollapse?()
            }
        }
    }
}
