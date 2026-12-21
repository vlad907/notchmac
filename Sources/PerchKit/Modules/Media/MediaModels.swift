import Foundation

/// The players Perch can show and control through public interfaces.
public enum MediaPlayer: String, CaseIterable, Sendable {
    case spotify, music

    public var appName: String {
        switch self {
        case .spotify: return "Spotify"
        case .music: return "Music"
        }
    }

    public var displayName: String {
        switch self {
        case .spotify: return "Spotify"
        case .music: return "Apple Music"
        }
    }

    public var bundleID: String {
        switch self {
        case .spotify: return "com.spotify.client"
        case .music: return "com.apple.Music"
        }
    }

    /// The distributed notification each player posts when playback changes.
    public var notificationName: String {
        switch self {
        case .spotify: return "com.spotify.client.PlaybackStateChanged"
        case .music: return "com.apple.Music.playerInfo"
        }
    }
}

public enum MediaCommand: String, Sendable {
    case playPause, next, previous
}

public struct MediaTrack: Equatable, Sendable {
    public var player: MediaPlayer
    public var title: String
    public var artist: String
    public var album: String
    public var isPlaying: Bool

    /// Identifies a track regardless of where the information came from.
    public var key: String {
        [player.rawValue, title, artist, album].joined(separator: "\u{1F}")
    }
}

/// Turns what the players report into `MediaTrack` values. Pure, so it is tested directly.
public enum MediaParsing {
    static let separator = "\u{1F}"

    /// Parses a playback-changed notification. Returns `nil` when playback has stopped.
    public static func track(fromNotification info: [AnyHashable: Any], player: MediaPlayer) -> MediaTrack? {
        guard let state = (info["Player State"] as? String)?.lowercased(), state != "stopped" else { return nil }
        guard let title = info["Name"] as? String, !title.isEmpty else { return nil }
        return MediaTrack(
            player: player,
            title: title,
            artist: info["Artist"] as? String ?? "",
            album: info["Album"] as? String ?? "",
            isPlaying: state == "playing"
        )
    }

    /// Parses the reply of `MediaScripts.state`. Returns `nil` when playback has stopped.
    public static func track(fromScript reply: String, player: MediaPlayer) -> (track: MediaTrack, artworkURL: String?)? {
        let fields = reply.components(separatedBy: separator)
        guard fields.count >= 4, !fields[1].isEmpty else { return nil }
        let state = fields[0].lowercased()
        guard state == "playing" || state == "paused" else { return nil }
        let track = MediaTrack(
            player: player,
            title: fields[1],
            artist: fields[2],
            album: fields[3],
            isPlaying: state == "playing"
        )
        let artwork = fields.count > 4 && !fields[4].isEmpty ? fields[4] : nil
        return (track, artwork)
    }

    /// Accepts only HTTPS artwork addresses on Spotify's own image hosts.
    public static func allowedArtworkURL(_ string: String) -> URL? {
        guard let url = URL(string: string), url.scheme == "https", let host = url.host?.lowercased() else { return nil }
        let allowed = ["scdn.co", "spotifycdn.com"]
        return allowed.contains { host == $0 || host.hasSuffix("." + $0) } ? url : nil
    }
}

/// AppleScript sources. Only ever run against a player that is already running,
/// so Perch never launches a player by itself.
public enum MediaScripts {
    public static func state(_ player: MediaPlayer) -> String {
        let artwork = player == .spotify ? "(artwork url of t)" : "\"\""
        return """
        tell application "\(player.appName)"
            if player state is stopped then return "stopped"
            set sep to (ASCII character 31)
            set t to current track
            return (player state as text) & sep & (name of t) & sep & (artist of t) & sep & (album of t) & sep & \(artwork)
        end tell
        """
    }

    public static func command(_ command: MediaCommand, _ player: MediaPlayer) -> String {
        let verb: String
        switch command {
        case .playPause: verb = "playpause"
        case .next: verb = "next track"
        case .previous: verb = "previous track"
        }
        return "tell application \"\(player.appName)\" to \(verb)"
    }

    /// Apple Music hands artwork over as image data, with no network involved.
    public static let musicArtwork = """
    tell application "Music"
        return data of artwork 1 of current track
    end tell
    """
}
