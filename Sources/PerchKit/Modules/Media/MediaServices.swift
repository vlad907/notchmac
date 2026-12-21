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
    static func openAutomationSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") else { return }
        NSWorkspace.shared.open(url)
    }
}
