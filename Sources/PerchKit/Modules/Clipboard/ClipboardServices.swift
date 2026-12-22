import AppKit
import ApplicationServices
import Carbon.HIToolbox
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import os

private let clipLog = Logger(subsystem: "app.perch.Perch", category: "clipboard")

/// The system clipboard. A protocol so the history can be tested without
/// touching what the user has copied.
@MainActor
protocol ClipboardAccess: AnyObject {
    /// Goes up whenever anything is copied. Reading it does not read the contents.
    var changeCount: Int { get }
    /// macOS is set to refuse Perch the clipboard.
    var isBlocked: Bool { get }
    /// The kinds of data present, which is enough to spot private contents.
    func types() -> [String]
    func read() -> ClipboardContent?
    /// Replaces the clipboard contents. Returns false if there was nothing usable to write.
    func write(_ content: ClipboardContent) -> Bool
}

@MainActor
final class SystemClipboard: ClipboardAccess {
    private let pasteboard = NSPasteboard.general

    var changeCount: Int { pasteboard.changeCount }

    var isBlocked: Bool {
        if #available(macOS 15.4, *) { return pasteboard.accessBehavior == .alwaysDeny }
        return false
    }

    func types() -> [String] {
        (pasteboard.types ?? []).map(\.rawValue)
    }

    /// Files first: Finder adds their names as text and their icons as images.
    /// Then text: office apps add a picture of what was copied.
    func read() -> ClipboardContent? {
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            return .files(urls.map(\.path))
        }
        if let text = pasteboard.string(forType: .string), !text.isEmpty { return .text(text) }
        if let data = pasteboard.data(forType: .png) ?? pasteboard.data(forType: .tiff) { return .image(data) }
        return nil
    }

    func write(_ content: ClipboardContent) -> Bool {
        switch content {
        case .text(let text):
            pasteboard.clearContents()
            return pasteboard.setString(text, forType: .string)
        case .files(let paths):
            let urls = paths.filter(FileManager.default.fileExists).map { NSURL(fileURLWithPath: $0) }
            guard !urls.isEmpty else { return false }
            pasteboard.clearContents()
            return pasteboard.writeObjects(urls)
        case .image(let png):
            guard let bitmap = NSBitmapImageRep(data: png) else { return false }
            pasteboard.clearContents()
            pasteboard.declareTypes([.png, .tiff], owner: nil)
            // Older apps only take TIFF.
            if let tiff = bitmap.tiffRepresentation { pasteboard.setData(tiff, forType: .tiff) }
            return pasteboard.setData(png, forType: .png)
        }
    }
}

/// Presses ⌘V in the app in front.
@MainActor
protocol PasteSending: AnyObject {
    /// Sending key presses needs the Accessibility permission.
    var isAllowed: Bool { get }
    func paste()
}

@MainActor
final class SystemPaster: PasteSending {
    var isAllowed: Bool { AXIsProcessTrusted() }

    func paste() {
        let source = CGEventSource(stateID: .privateState)
        for down in [true, false] {
            let event = CGEvent(keyboardEventSource: source, virtualKey: CGKeyCode(kVK_ANSI_V), keyDown: down)
            // Set outright, so keys the user is still holding do not change it.
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
    }
}

struct ClipboardSource: Equatable {
    var bundleID: String?
    var name: String?

    @MainActor
    static func frontmost() -> ClipboardSource {
        let app = NSWorkspace.shared.frontmostApplication
        return ClipboardSource(bundleID: app?.bundleIdentifier, name: app?.localizedName)
    }
}

enum ClipboardImage {
    struct Prepared: Sendable {
        var png: Data
        var width: Int
        var height: Int
    }

    /// Converts a copied image to PNG and measures it. Slow for large images,
    /// so it is called off the main thread.
    static func prepare(_ data: Data) -> Prepared? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var png = data
        if CGImageSourceGetType(source) as String? != UTType.png.identifier {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            png = output as Data
        }
        return Prepared(png: png, width: image.width, height: image.height)
    }

    static func thumbnail(_ data: Data, maxPixels: Int = 96) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixels,
        ]
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return NSImage(cgImage: image, size: .zero)
    }

    static func fingerprint(_ prefix: String, _ data: Data) -> String {
        prefix + ":" + SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// Keeps the history on disk, or only in memory if the user prefers. Files are
/// readable by this user alone and left out of backups.
@MainActor
final class ClipboardStorage {
    private let directory: URL
    private(set) var isPersistent: Bool
    /// Image data when nothing is written to disk.
    private var memory: [UUID: Data] = [:]

    private var index: URL { directory.appendingPathComponent("history.json") }
    private func imageURL(_ id: UUID) -> URL { directory.appendingPathComponent("\(id.uuidString).png") }

    init(directory: URL, isPersistent: Bool) {
        self.directory = directory
        self.isPersistent = isPersistent
    }

    func load() -> [ClipboardItem] {
        guard isPersistent, let data = try? Data(contentsOf: index) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode([ClipboardItem].self, from: data)
        } catch {
            clipLog.error("history could not be read: \(error.localizedDescription)")
            return []
        }
    }

    func save(_ items: [ClipboardItem]) {
        let ids = Set(items.map(\.id))
        memory = memory.filter { ids.contains($0.key) }
        guard isPersistent else { return }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try write(encoder.encode(items), to: index)
        } catch {
            clipLog.error("history could not be saved: \(error.localizedDescription)")
        }
        // Drop images whose items are gone.
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        for file in files where file.pathExtension == "png" {
            let id = UUID(uuidString: file.deletingPathExtension().lastPathComponent)
            if id.map({ !ids.contains($0) }) ?? false { try? FileManager.default.removeItem(at: file) }
        }
    }

    func image(for id: UUID) -> Data? {
        memory[id] ?? (isPersistent ? try? Data(contentsOf: imageURL(id)) : nil)
    }

    func setImage(_ data: Data, for id: UUID) {
        guard isPersistent else {
            memory[id] = data
            return
        }
        do {
            try write(data, to: imageURL(id))
        } catch {
            clipLog.error("image could not be saved: \(error.localizedDescription)")
            memory[id] = data
        }
    }

    /// Switches between disk and memory, carrying the current items across.
    /// Going to memory deletes the files.
    func setPersistent(_ persistent: Bool, items: [ClipboardItem]) {
        guard persistent != isPersistent else { return }
        let images = items.filter { $0.kind == .image }.compactMap { item in
            image(for: item.id).map { (item.id, $0) }
        }
        if !persistent { try? FileManager.default.removeItem(at: directory) }
        isPersistent = persistent
        memory = [:]
        for (id, data) in images { setImage(data, for: id) }
        save(items)
    }

    private func write(_ data: Data, to url: URL) throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: directory.path) {
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            var folder = directory
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
        }
        try data.write(to: url, options: .atomic)
        try manager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
