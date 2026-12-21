import CoreGraphics

/// The facts about a display that notch layout depends on. A plain value so the
/// maths can be tested without a real screen. Coordinates are AppKit global
/// coordinates (origin bottom-left, y up).
public struct ScreenMetrics: Equatable {
    public var frame: CGRect
    /// Height of the top safe-area inset; greater than zero on a notched display.
    public var safeAreaTop: CGFloat
    /// Widths of the unobscured areas to the left and right of a hardware notch.
    public var topLeftAuxWidth: CGFloat?
    public var topRightAuxWidth: CGFloat?
    public var menuBarHeight: CGFloat

    public init(
        frame: CGRect,
        safeAreaTop: CGFloat,
        topLeftAuxWidth: CGFloat?,
        topRightAuxWidth: CGFloat?,
        menuBarHeight: CGFloat
    ) {
        self.frame = frame
        self.safeAreaTop = safeAreaTop
        self.topLeftAuxWidth = topLeftAuxWidth
        self.topRightAuxWidth = topRightAuxWidth
        self.menuBarHeight = menuBarHeight
    }
}

public struct NotchLayout: Equatable {
    /// The hardware notch, or the simulated one, in global coordinates.
    public var notchRect: CGRect
    public var hasHardwareNotch: Bool
}

/// Pure layout maths for the notch and the panel that covers it.
public enum NotchGeometry {
    public static let simulatedWidth: CGFloat = 190
    public static let fallbackHeight: CGFloat = 28
    public static let maxSimulatedHeight: CGFloat = 38
    /// A simulated notch never takes more than this share of the screen width.
    public static let maxSimulatedWidthShare: CGFloat = 0.4

    public static func layout(for metrics: ScreenMetrics, forceSimulated: Bool = false) -> NotchLayout {
        let frame = metrics.frame

        if !forceSimulated,
           metrics.safeAreaTop > 0,
           let left = metrics.topLeftAuxWidth,
           let right = metrics.topRightAuxWidth {
            let width = frame.width - left - right
            if width > 0 {
                let rect = CGRect(
                    x: frame.minX + left,
                    y: frame.maxY - metrics.safeAreaTop,
                    width: width,
                    height: metrics.safeAreaTop
                )
                return NotchLayout(notchRect: rect, hasHardwareNotch: true)
            }
        }

        // Simulated notch: as tall as the menu bar so it reads as part of it.
        let rawHeight = max(metrics.safeAreaTop, metrics.menuBarHeight)
        let height = rawHeight > 0 ? min(rawHeight, maxSimulatedHeight) : fallbackHeight
        let width = min(simulatedWidth, frame.width * maxSimulatedWidthShare)
        let rect = CGRect(
            x: frame.midX - width / 2,
            y: frame.maxY - height,
            width: width,
            height: height
        )
        return NotchLayout(notchRect: rect, hasHardwareNotch: false)
    }

    /// Size of the collapsed strip. `flare` is the outward curve at each top corner.
    public static func collapsedSize(
        notch: CGSize,
        flare: CGFloat,
        earWidth: CGFloat,
        hasLiveActivity: Bool
    ) -> CGSize {
        let ears = hasLiveActivity ? earWidth * 2 : 0
        return CGSize(width: notch.width + flare * 2 + ears, height: notch.height)
    }

    /// Size of the expanded panel: a header band as tall as the notch, then content.
    public static func expandedSize(
        screenWidth: CGFloat,
        notchHeight: CGFloat,
        content: CGSize,
        margin: CGFloat
    ) -> CGSize {
        let width = max(0, min(content.width, screenWidth - margin * 2))
        return CGSize(width: width, height: notchHeight + content.height)
    }

    public static let overlayHorizontalInset: CGFloat = 22
    public static let overlayTopGap: CGFloat = 6
    public static let overlayBottomInset: CGFloat = 14

    /// Size of the panel that shows a module overlay of `content` size below the notch.
    public static func overlayPanelSize(content: CGSize, notchHeight: CGFloat, screenWidth: CGFloat) -> CGSize {
        let width = min(content.width + overlayHorizontalInset * 2, screenWidth)
        return CGSize(width: max(0, width), height: notchHeight + overlayTopGap + content.height + overlayBottomInset)
    }

    /// Where an overlay's content sits on screen (global AppKit coordinates),
    /// given the frame of the panel showing it.
    public static func overlayContentRect(panelFrame: CGRect, content: CGSize, notchHeight: CGFloat) -> CGRect {
        CGRect(
            x: panelFrame.midX - content.width / 2,
            y: panelFrame.maxY - notchHeight - overlayTopGap - content.height,
            width: content.width,
            height: content.height
        )
    }

    /// Window frame for a panel of `size`: flush with the top of the screen,
    /// centred on the notch, and kept inside the screen horizontally.
    public static func panelFrame(size: CGSize, layout: NotchLayout, screenFrame: CGRect) -> CGRect {
        var x = layout.notchRect.midX - size.width / 2
        x = min(x, screenFrame.maxX - size.width)
        x = max(x, screenFrame.minX)
        return CGRect(x: x, y: screenFrame.maxY - size.height, width: size.width, height: size.height)
    }
}
