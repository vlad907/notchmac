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
/// - Hover expands after a short dwell, so a pointer passing over does nothing.
/// - Leaving collapses after a grace period, so grazing the edge does not flicker.
/// - `willExpand` runs before the state changes and `didCollapse` after the
///   collapse animation has settled; the window controller uses them to grow
///   and shrink the window around the animation.
@MainActor
public final class NotchViewModel: ObservableObject {
    public struct Timing: Equatable {
        public var hoverDwell: TimeInterval = 0.08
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
    public var willExpand: (() -> Void)?
    public var didCollapse: (() -> Void)?

    private let scheduler: Scheduling
    private let timing: Timing
    private var isHovering = false
    private var hoverSuppressed = false
    private var lockCount = 0
    private var pending: ScheduledTask?
    private var settle: ScheduledTask?

    public init(scheduler: Scheduling, timing: Timing = Timing()) {
        self.scheduler = scheduler
        self.timing = timing
    }

    public func pointerEntered() {
        isHovering = true
        cancelPending()
        // An overlay means something else is going on (a window drag); do not
        // open the panel underneath it.
        guard !isExpanded, expandOnHover, overlay == nil, !hoverSuppressed else { return }
        pending = scheduler.schedule(after: timing.hoverDwell) { [weak self] in
            self?.setExpanded(true)
        }
    }

    public func pointerExited() {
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
