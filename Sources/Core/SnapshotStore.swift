import Darwin
import Foundation

// SnapshotStore.swift — snapshot file primitives: atomic writes, corruption quarantine, application-support directory. Started in ticket 11; display-presets ticket 02
// removed the live/history layout and UUID-set topology keys: see PresetStore.swift for preset and Undo Snapshot disk layout.
// Old live-*/history-*/undo-* files are no longer read (no compatibility or migration).
// Corruption quarantine appends ".corrupt-<ISO8601 timestamp>" to the original filename (replace timestamp colons with "-" for Finder).

public struct SnapshotStore: Sendable {
    private static let applicationSupportDirectoryName = "Winductor"

    /// Managed directory (for quarantine logs and relative paths).
    public let directory: URL
    private let log: LogWriting?

    public init(directory: URL, log: LogWriting? = nil) {
        self.directory = directory
        self.log = log
    }

    /// Default log directory: ~/Library/Application Support/Winductor/logs/
    public static var defaultLogDirectory: URL {
        applicationSupportRoot()
            .appendingPathComponent("logs", isDirectory: true)
    }

    static func applicationSupportRoot() -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(applicationSupportDirectoryName, isDirectory: true)
    }

    // MARK: Writing

    /// Atomic write = temporary file in the same directory + rename(2) (atomic replacement on the same volume):
    /// termination mid-write can leave only a temporary file; the target contains either the complete old or complete new content.
    public static func atomicWrite(_ data: Data, to url: URL) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let tmp = dir.appendingPathComponent(".tmp-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: tmp) }  // Harmless after a successful rename.
        try data.write(to: tmp)
        try rename(tmp, to: url)
    }

    /// rename(2): POSIX atomically replaces an existing same-volume target; cross-device moves fall back to remove+move.
    private static func rename(_ from: URL, to: URL) throws {
        if Darwin.rename(from.path, to.path) == 0 { return }
        let err = errno
        guard err == EXDEV else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(err),
                          userInfo: [NSLocalizedDescriptionKey: "rename(\(from.lastPathComponent) → \(to.lastPathComponent)) failed"])
        }
        try? FileManager.default.removeItem(at: to)
        try FileManager.default.moveItem(at: from, to: to)
    }

    // MARK: Corruption quarantine

    /// Quarantine: rename to "<original>.corrupt-<ISO8601 timestamp>"; append -2/-3… on timestamp collisions.
    /// Return the destination path (nil on failure, with a log).
    @discardableResult
    public func quarantine(_ url: URL) -> URL? {
        let stamp = Self.corruptTimestampFormatter.string(from: Date())
        let base = url.lastPathComponent + ".corrupt-" + stamp
        let dir = url.deletingLastPathComponent()
        var target = dir.appendingPathComponent(base)
        var n = 1
        while FileManager.default.fileExists(atPath: target.path) {
            n += 1
            target = dir.appendingPathComponent("\(base)-\(n)")
        }
        do {
            try Self.rename(url, to: target)
            return target
        } catch {
            log?.write("[snapshot] action=quarantine path=\(url.lastPathComponent) result=fail detail=\(error)")
            return nil
        }
    }

    /// Quarantine filename timestamp: ISO8601 with colons replaced by "-" (Finder displays ":" as "/").
    private static let corruptTimestampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd'T'HH-mm-ssZ"
        f.locale = Locale(identifier: "en_US_POSIX")
        return f
    }()
}
