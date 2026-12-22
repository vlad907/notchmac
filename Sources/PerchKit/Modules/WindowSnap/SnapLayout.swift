import Carbon.HIToolbox
import CoreGraphics

/// A place a window can be snapped to, as a fraction of the screen's usable area.
public struct SnapLayout: Identifiable, Equatable, Sendable {
    public let id: String
    public let title: String
    /// Unit rectangle with its origin at the top-left of the usable area.
    public let unit: CGRect

    init(_ id: String, _ title: String, x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat) {
        self.id = id
        self.title = title
        self.unit = CGRect(x: x, y: y, width: w, height: h)
    }

    private static let third: CGFloat = 1.0 / 3.0

    /// Shown in this order, `SnapGeometry.columns` to a row.
    public static let all: [SnapLayout] = [
        SnapLayout("left-half", "Left half", x: 0, y: 0, w: 0.5, h: 1),
        SnapLayout("right-half", "Right half", x: 0.5, y: 0, w: 0.5, h: 1),
        SnapLayout("maximize", "Fill screen", x: 0, y: 0, w: 1, h: 1),
        SnapLayout("left-third", "Left third", x: 0, y: 0, w: third, h: 1),
        SnapLayout("center-third", "Centre third", x: third, y: 0, w: third, h: 1),
        SnapLayout("right-third", "Right third", x: 2 * third, y: 0, w: third, h: 1),
        SnapLayout("top-left", "Top left", x: 0, y: 0, w: 0.5, h: 0.5),
        SnapLayout("top-right", "Top right", x: 0.5, y: 0, w: 0.5, h: 0.5),
        SnapLayout("bottom-left", "Bottom left", x: 0, y: 0.5, w: 0.5, h: 0.5),
        SnapLayout("bottom-right", "Bottom right", x: 0.5, y: 0.5, w: 0.5, h: 0.5),
        SnapLayout("left-two-thirds", "Left two thirds", x: 0, y: 0, w: 2 * third, h: 1),
        SnapLayout("right-two-thirds", "Right two thirds", x: third, y: 0, w: 2 * third, h: 1),
    ]
}

/// What can be done to the focused window from the keyboard.
public enum SnapCommand: String, CaseIterable, Sendable {
    case left, right, fill, restore
    case topLeft, topRight, bottomLeft, bottomRight
    case previousDisplay, nextDisplay

    /// The layouts this command steps through when it is repeated.
    var layoutIDs: [String] {
        switch self {
        case .left: return ["left-half", "left-third", "left-two-thirds"]
        case .right: return ["right-half", "right-third", "right-two-thirds"]
        case .fill: return ["maximize"]
        case .topLeft: return ["top-left"]
        case .topRight: return ["top-right"]
        case .bottomLeft: return ["bottom-left"]
        case .bottomRight: return ["bottom-right"]
        case .restore, .previousDisplay, .nextDisplay: return []
        }
    }

    var hotkey: HotkeyAction {
        HotkeyAction(id: rawValue, title: title, defaultCombo: defaultCombo)
    }

    private var title: String {
        switch self {
        case .left: return "Left side (repeat for ⅓, ⅔)"
        case .right: return "Right side (repeat for ⅓, ⅔)"
        case .fill: return "Fill screen"
        case .restore: return "Restore previous size"
        case .topLeft: return "Top left corner"
        case .topRight: return "Top right corner"
        case .bottomLeft: return "Bottom left corner"
        case .bottomRight: return "Bottom right corner"
        case .previousDisplay: return "Move to previous display"
        case .nextDisplay: return "Move to next display"
        }
    }

    private var defaultCombo: KeyCombo {
        switch self {
        case .left: return KeyCombo(kVK_LeftArrow, [.control, .option])
        case .right: return KeyCombo(kVK_RightArrow, [.control, .option])
        case .fill: return KeyCombo(kVK_UpArrow, [.control, .option])
        case .restore: return KeyCombo(kVK_DownArrow, [.control, .option])
        // U I over J K: the corners, as they sit on the keyboard.
        case .topLeft: return KeyCombo(kVK_ANSI_U, [.control, .option])
        case .topRight: return KeyCombo(kVK_ANSI_I, [.control, .option])
        case .bottomLeft: return KeyCombo(kVK_ANSI_J, [.control, .option])
        case .bottomRight: return KeyCombo(kVK_ANSI_K, [.control, .option])
        case .previousDisplay: return KeyCombo(kVK_LeftArrow, [.control, .option, .shift])
        case .nextDisplay: return KeyCombo(kVK_RightArrow, [.control, .option, .shift])
        }
    }
}

/// A display, in global AppKit coordinates (origin at the bottom-left of the primary display).
public struct SnapScreen: Equatable, Sendable {
    public var frame: CGRect
    /// The frame without the menu bar and Dock.
    public var visibleFrame: CGRect

    public init(frame: CGRect, visibleFrame: CGRect) {
        self.frame = frame
        self.visibleFrame = visibleFrame
    }
}

/// The arithmetic of snapping. Pure, so it is tested directly.
///
/// Two coordinate spaces are involved. AppKit puts the origin at the bottom-left
/// of the primary display; the Accessibility API, which moves windows, puts it
/// at the top-left. `primaryHeight` converts between them.
public enum SnapGeometry {
    public static let tileSize = CGSize(width: 64, height: 44)
    public static let spacing: CGFloat = 8
    public static let columns = 6
    /// How far below the top of the screen, and to each side of the tiles,
    /// a dragged window brings the tiles up.
    public static let activationDepth: CGFloat = 230
    public static let activationSideMargin: CGFloat = 180

    public static func contentSize(count: Int) -> CGSize {
        let cols = CGFloat(min(count, columns))
        let rows = CGFloat((count + columns - 1) / columns)
        return CGSize(
            width: max(0, cols * tileSize.width + (cols - 1) * spacing),
            height: max(0, rows * tileSize.height + (rows - 1) * spacing)
        )
    }

    /// Tile frames inside the content area, origin at its top-left.
    public static func tileFrames(count: Int) -> [CGRect] {
        (0..<count).map { index in
            CGRect(
                x: CGFloat(index % columns) * (tileSize.width + spacing),
                y: CGFloat(index / columns) * (tileSize.height + spacing),
                width: tileSize.width,
                height: tileSize.height
            )
        }
    }

    /// The tile under `point` (global AppKit coordinates), given where the
    /// content area sits on screen. Gaps between tiles belong to the nearest tile.
    public static func tileIndex(at point: CGPoint, contentRect: CGRect, count: Int) -> Int? {
        let local = CGPoint(x: point.x - contentRect.minX, y: contentRect.maxY - point.y)
        return tileFrames(count: count).firstIndex {
            $0.insetBy(dx: -spacing / 2, dy: -spacing / 2).contains(local)
        }
    }

    /// The area at the top centre of a display where a dragged window brings the tiles up.
    public static func activationZone(screenFrame: CGRect, contentWidth: CGFloat) -> CGRect {
        let width = min(screenFrame.width, contentWidth + activationSideMargin * 2)
        let depth = min(screenFrame.height, activationDepth)
        return CGRect(x: screenFrame.midX - width / 2, y: screenFrame.maxY - depth, width: width, height: depth)
    }

    public static func toTopLeft(_ point: CGPoint, primaryHeight: CGFloat) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    /// The window frame for `layout`, in top-left (Accessibility) coordinates.
    public static func targetFrame(for layout: SnapLayout, visibleFrame: CGRect, primaryHeight: CGFloat) -> CGRect {
        let top = primaryHeight - visibleFrame.maxY
        let minX = (visibleFrame.minX + layout.unit.minX * visibleFrame.width).rounded()
        let maxX = (visibleFrame.minX + layout.unit.maxX * visibleFrame.width).rounded()
        let minY = (top + layout.unit.minY * visibleFrame.height).rounded()
        let maxY = (top + layout.unit.maxY * visibleFrame.height).rounded()
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// True when a window has been moved rather than resized: its origin
    /// changed and its size did not.
    public static func isMove(from old: CGRect, to new: CGRect) -> Bool {
        let moved = hypot(new.minX - old.minX, new.minY - old.minY) > 2
        let sameSize = abs(new.width - old.width) < 1 && abs(new.height - old.height) < 1
        return moved && sameSize
    }

    public static func isResize(from old: CGRect, to new: CGRect) -> Bool {
        abs(new.width - old.width) >= 1 || abs(new.height - old.height) >= 1
    }

    /// A frame of (at most) `size`, centred under the notch at the top of the
    /// usable area, in top-left coordinates. Used to dock an app's window there.
    public static func dockedFrame(size: CGSize, screen: SnapScreen, primaryHeight: CGFloat) -> CGRect {
        let visible = screen.visibleFrame
        let width = min(size.width, visible.width)
        let height = min(size.height, visible.height)
        let x = min(max(screen.frame.midX - width / 2, visible.minX), visible.maxX - width)
        return CGRect(x: x.rounded(), y: (primaryHeight - visible.maxY).rounded(), width: width, height: height)
    }

    /// Whether two frames are the same for practical purposes. Some apps round
    /// their size (terminals to whole characters), so an exact match is too strict.
    public static func isNear(_ a: CGRect, _ b: CGRect, tolerance: CGFloat = 30) -> Bool {
        abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
            && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
    }

    /// Carries a window's frame (top-left coordinates) to another display,
    /// keeping its place and share of the usable area.
    public static func movedFrame(_ frame: CGRect, from: SnapScreen, to: SnapScreen, primaryHeight: CGFloat) -> CGRect {
        let source = from.visibleFrame, target = to.visibleFrame
        guard source.width > 0, source.height > 0 else { return frame }
        let scaleX = target.width / source.width, scaleY = target.height / source.height
        let width = min(frame.width * scaleX, target.width)
        let height = min(frame.height * scaleY, target.height)
        let targetTop = primaryHeight - target.maxY
        let x = target.minX + (frame.minX - source.minX) * scaleX
        let y = targetTop + (frame.minY - (primaryHeight - source.maxY)) * scaleY
        return CGRect(
            x: min(max(x, target.minX), target.maxX - width).rounded(),
            y: min(max(y, targetTop), targetTop + target.height - height).rounded(),
            width: width.rounded(),
            height: height.rounded()
        )
    }

    /// The display `offset` places along from `screen`, ordered left to right
    /// and wrapping round. `nil` when there is only one.
    public static func neighbour(of screen: SnapScreen, offset: Int, in screens: [SnapScreen]) -> SnapScreen? {
        let ordered = screens.sorted { ($0.frame.minX, $0.frame.minY) < ($1.frame.minX, $1.frame.minY) }
        guard ordered.count > 1, let index = ordered.firstIndex(of: screen) else { return nil }
        return ordered[(index + offset + ordered.count) % ordered.count]
    }

    /// The display holding the centre of a window given in top-left coordinates.
    /// The first screen is the primary one.
    public static func screen(forWindow frame: CGRect, in screens: [SnapScreen]) -> SnapScreen? {
        guard let primary = screens.first else { return nil }
        let centre = CGPoint(x: frame.midX, y: primary.frame.height - frame.midY)
        return screens.first { $0.frame.contains(centre) } ?? primary
    }
}
