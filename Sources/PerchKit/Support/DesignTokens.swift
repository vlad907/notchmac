import SwiftUI

/// Perch's visual language in one place. Views take every size, colour and
/// animation from here so the look can be changed without touching layout code.
public enum DesignTokens {
    // Motion
    public static let spring = Animation.spring(response: 0.36, dampingFraction: 0.8)
    public static let quick = Animation.easeOut(duration: 0.18)

    // Notch outline
    public static let collapsedTopRadius: CGFloat = 6
    public static let collapsedBottomRadius: CGFloat = 10
    public static let expandedTopRadius: CGFloat = 10
    public static let expandedBottomRadius: CGFloat = 24

    // Layout
    /// Extra width on each side of the notch when a live activity is showing.
    public static let earWidth: CGFloat = 46
    /// Size of the module area below the header band.
    public static let expandedContentSize = CGSize(width: 580, height: 190)
    public static let railWidth: CGFloat = 44
    public static let screenMargin: CGFloat = 16
    public static let padding: CGFloat = 12

    // Colour
    public static let body = Color.black
    public static let surface = Color.white.opacity(0.07)
    public static let surfaceStrong = Color.white.opacity(0.14)
    public static let textPrimary = Color.white.opacity(0.95)
    public static let textSecondary = Color.white.opacity(0.55)

    // Type
    public static let titleFont = Font.system(size: 12, weight: .semibold, design: .rounded)
    public static let bodyFont = Font.system(size: 12, weight: .regular, design: .rounded)
    public static let stripFont = Font.system(size: 11, weight: .medium, design: .rounded).monospacedDigit()
}

private struct PerchAccentKey: EnvironmentKey {
    static let defaultValue = AccentChoice.amber.color
}

public extension EnvironmentValues {
    /// The user's chosen accent colour. Module views read it from the environment.
    var perchAccent: Color {
        get { self[PerchAccentKey.self] }
        set { self[PerchAccentKey.self] = newValue }
    }
}

/// Accent colours the user can pick in Settings → Appearance.
public enum AccentChoice: String, CaseIterable, Identifiable {
    case amber, mint, sky, coral, lilac

    public var id: String { rawValue }

    public var title: String { rawValue.capitalized }

    public var color: Color {
        switch self {
        case .amber: return Color(red: 1.00, green: 0.72, blue: 0.25)
        case .mint: return Color(red: 0.40, green: 0.90, blue: 0.70)
        case .sky: return Color(red: 0.40, green: 0.72, blue: 1.00)
        case .coral: return Color(red: 1.00, green: 0.50, blue: 0.45)
        case .lilac: return Color(red: 0.74, green: 0.62, blue: 1.00)
        }
    }
}
