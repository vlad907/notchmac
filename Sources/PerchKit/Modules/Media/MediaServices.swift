import AppKit

/// The result of running an AppleScript.
public enum ScriptOutcome: Equatable, Sendable {
    case success(text: String, data: Data)
    /// The user has not allowed Perch to control that app (Automation permission).
    case denied
    case failed
}

/// Runs AppleScript. A protocol so the view model can be tested without a player.
public protocol ScriptRunning: Sendable {
    func run(_ source: String) async -> ScriptOutcome
}

/// Runs scripts with `NSAppleScript` on a private serial queue, so a slow reply
/// or the system's permission prompt never blocks the interface.
final class AppleScriptRunner: ScriptRunning, @unchecked Sendable {
    private let queue = DispatchQueue(label: "app.perch.applescript", qos: .userInitiated)

    func run(_ source: String) async -> ScriptOutcome {
        await withCheckedContinuation { continuation in
            queue.async {
                continuation.resume(returning: Self.execute(source))
            }
        }
    }

    private static func execute(_ source: String) -> ScriptOutcome {
        guard let script = NSAppleScript(source: source) else { return .failed }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            // -1743: the user declined (or has not granted) Automation access.
            let number = error[NSAppleScript.errorNumber] as? Int
            return number == -1743 ? .denied : .failed
        }
        return .success(text: result.stringValue ?? "", data: result.data)
    }
}

/// Delivers the players' playback notifications.
@MainActor
protocol MediaNotificationSource: AnyObject {
    /// Returns a token; cancelling it stops delivery.
    func observe(_ player: MediaPlayer, handler: @escaping @MainActor ([AnyHashable: Any]) -> Void) -> ScheduledTask
}

@MainActor
final class DistributedMediaNotifications: MediaNotificationSource {
    private final class Token: ScheduledTask {
        private var observer: NSObjectProtocol?

        init(observer: NSObjectProtocol) { self.observer = observer }

        func cancel() {
            if let observer {
                DistributedNotificationCenter.default().removeObserver(observer)
            }
            observer = nil
        }

        deinit { cancel() }
    }

    func observe(_ player: MediaPlayer, handler: @escaping @MainActor ([AnyHashable: Any]) -> Void) -> ScheduledTask {
        let observer = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name(player.notificationName),
            object: nil,
            queue: .main
        ) { notification in
            let info = notification.userInfo ?? [:]
            MainActor.assumeIsolated { handler(info) }
        }
        return Token(observer: observer)
    }
}

enum MediaSystem {
    @MainActor
    static func isRunning(_ player: MediaPlayer) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: player.bundleID).isEmpty
    }

    /// Downloads artwork with a session that keeps no cookies, cache or credentials.
    @Sendable static func download(_ url: URL) async -> Data? {
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200,
              data.count < 5_000_000 else { return nil }
        return data
    }

    @MainActor
    static func pointerLocation() -> CGPoint { NSEvent.mouseLocation }

    /// Brings the player's own window forward.
    @MainActor
    static func open(_ player: MediaPlayer) {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: player.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
    }

    @MainActor
    static func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else { return }
        NSWorkspace.shared.open(url)
    }
}

/// Picks colours from album artwork.
enum MediaColor {
    /// The artwork's average colour, lifted so that dark or grey covers still give a visible tint.
    static func dominant(of image: NSImage) -> NSColor? {
        let side = 8
        guard let pixels = pixels(of: image, side: side) else { return nil }

        var red = 0.0, green = 0.0, blue = 0.0
        for index in stride(from: 0, to: pixels.count, by: 4) {
            red += Double(pixels[index])
            green += Double(pixels[index + 1])
            blue += Double(pixels[index + 2])
        }
        let count = Double(side * side) * 255
        let average = NSColor(srgbRed: red / count, green: green / count, blue: blue / count, alpha: 1)
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        average.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        return NSColor(
            hue: hue,
            saturation: min(1, saturation * 1.25),
            brightness: min(1, max(0.5, brightness)),
            alpha: 1
        )
    }

    /// The two colours that stand out most in the artwork, bright enough to read
    /// on black. A cover with one colour gives that colour and a paler version
    /// of it; a black and white cover gives greys.
    static func palette(of image: NSImage) -> [NSColor] {
        guard let pixels = pixels(of: image, side: 24) else { return [] }
        let bucketCount = 18
        var buckets = [(weight: Double, red: Double, green: Double, blue: Double)](
            repeating: (0, 0, 0, 0), count: bucketCount
        )
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let red = Double(pixels[index]) / 255
            let green = Double(pixels[index + 1]) / 255
            let blue = Double(pixels[index + 2]) / 255
            let high = max(red, green, blue), range = high - min(red, green, blue)
            // Greys and near-blacks have no hue worth using.
            guard high > 0.15, range / high > 0.2 else { continue }
            let sector = high == red ? (green - blue) / range : high == green ? 2 + (blue - red) / range : 4 + (red - green) / range
            let hue = (sector / 6 + 1).truncatingRemainder(dividingBy: 1)
            let bucket = min(bucketCount - 1, Int(hue * Double(bucketCount)))
            // Vivid pixels count for more than dull ones.
            buckets[bucket].weight += range
            buckets[bucket].red += red * range
            buckets[bucket].green += green * range
            buckets[bucket].blue += blue * range
        }
        let ranked = buckets.enumerated().filter { $0.element.weight > 0 }.sorted { $0.element.weight > $1.element.weight }
        func color(_ bucket: (weight: Double, red: Double, green: Double, blue: Double)) -> NSColor {
            readable(NSColor(
                srgbRed: bucket.red / bucket.weight, green: bucket.green / bucket.weight,
                blue: bucket.blue / bucket.weight, alpha: 1
            ))
        }
        // Too little colour to call it the cover's colour.
        guard let first = ranked.first, first.element.weight > 3 else {
            return [NSColor(srgbRed: 0.62, green: 0.62, blue: 0.62, alpha: 1), NSColor(srgbRed: 0.95, green: 0.95, blue: 0.95, alpha: 1)]
        }
        let main = color(first.element)
        let second = ranked.dropFirst().first { candidate in
            let apart = abs(candidate.offset - first.offset)
            return min(apart, bucketCount - apart) >= 2 && candidate.element.weight > first.element.weight * 0.15
        }
        return [main, second.map { color($0.element) } ?? blend([main, NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)], at: 0.45)]
    }

    /// The colour at `position`, from 0 to 1, along evenly spaced `colors`.
    static func blend(_ colors: [NSColor], at position: CGFloat) -> NSColor {
        guard let last = colors.last else { return .white }
        let place = min(1, max(0, position)) * CGFloat(colors.count - 1)
        let index = Int(place)
        guard index + 1 < colors.count else { return last }
        return colors[index].blended(withFraction: place - CGFloat(index), of: colors[index + 1]) ?? colors[index]
    }

    /// Lifts a colour until it is easy to see on black, keeping its hue.
    private static func readable(_ color: NSColor) -> NSColor {
        var hue: CGFloat = 0, saturation: CGFloat = 0, brightness: CGFloat = 0, alpha: CGFloat = 0
        color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        var result = NSColor(hue: hue, saturation: min(1, saturation * 1.1), brightness: max(0.85, brightness), alpha: 1)
        let white = NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        // Blue and purple look dark even at full brightness.
        for _ in 0..<8 where luminance(result) < 0.4 { result = result.blended(withFraction: 0.12, of: white) ?? result }
        return result
    }

    static func luminance(_ color: NSColor) -> CGFloat {
        guard let rgb = color.usingColorSpace(.sRGB) else { return 0 }
        return 0.2126 * rgb.redComponent + 0.7152 * rgb.greenComponent + 0.0722 * rgb.blueComponent
    }

    /// The image shrunk to `side` × `side`, as RGBA bytes.
    private static func pixels(of image: NSImage, side: Int) -> [UInt8]? {
        guard let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .medium
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))
        return pixels
    }
}
