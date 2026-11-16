import Foundation

// StructuredLog.swift — structured logging helpers (spec §10.4). Owned by ticket 11.
// Line formats (used by restore pipeline tickets 14/15/16/17; preserve spelling):
//   [restore] L<n> wid=<cgwindowid> app=<bundleID> action=<move-to-space|position|fullscreen|minimize>
//             target=<displayUUID/spaceIndex> before=<…> after=<…> result=ok|skip|fail
//   [degrade] layer=L<n> reason=<probe-miss|no-op> detail=<…>
//   [snapshot] action=<write|load|quarantine> path=<filename> result=ok|fail detail=<…>
//     ↑ Storage self-check line, added in ticket 11 and reused by ticket 12; spec §10.4 defines only the first two formats.
//   [preset] action=<add|overwrite|rename|delete|set-auto|alias|record-restored> topology=<topology key>
//            [preset=<id>] result=ok [detail=<…>]                                   (preset storage, display-presets ticket 02)
//   [preset] action=<load|quarantine> path=<filename> result=ok|fail detail=<…>      (preset version rejection / corruption quarantine)
//
// Registered pipeline-level extensions (review fix: not per-layer/per-window lines, absent from spec §10.4; spelling frozen for restore pipelines):
//   [restore] abort reason=no-active-display
//   [undo]    abort reason=no-active-display|undo-snapshot-missing|undo-snapshot-rejected|undo-snapshot-corrupt
//             path=<filename> [detail=<…>] [quarantine=<filename|failed>]
//   [restore] done ok=<n> skip=<n> fail=<n> matched=<n> untouched=<n>              (whole restore summary)
//   [undo]    done ok=<n> skip=<n> fail=<n> pending=<n> matched=<n> untouched=<n>  (whole undo summary)
//   [restore] space-merge wid=<cgwindowid> app=<bundleID> display=<displayUUID>
//             snapshotIndex=<n> mergedTo=<n>                                     (merge excess snapshot Spaces into the nearest target, §6.7)
//   [restore] detail wid=<cgwindowid> app=<bundleID> action=<action> error=<error> (separate failure detail line, §6.3;
//             idempotent success variant suffix: detail=already-at-target)
//   [undo]    action=load path=<filename> result=ok detail=<…>                    (undo entry point's Undo Snapshot load self-check)
//   [restore|undo] perf prep=<ms> l2=<ms> ax-index=<ms> l1=<ms> l3l4=<ms> total=<ms> (pipeline stage timings, immediately before done)
//   [restore|undo] action=exclusive-drain result=timeout detail=shared-in-flight=<n> waited=<ms>ms
//                                                       (exclusive work starts before in-flight shared work drains, SkyLightSession)
//   [restore] deferred wid=<cgwindowid> result=stale detail=pipeline-started-during-apply
//                                                       (pipeline starts during a pending AX write: neither consume nor count failure)
// Registered per-window extension keys (optionally appended by restoreLine after frozen fields):
//   skip lines may append reason=<skip reason> and detail=<additional details>; wid=0 = no paired live window (no cgwindowid during planning).
// File sink: prefix disk lines with ISO8601 timestamps; create the directory lazily on first write
// (default ~/Library/Application Support/Winductor/logs/).

public protocol LogWriting: Sendable {
    func write(_ line: String)
}

public enum RestoreAction: String, Sendable {
    case moveToSpace = "move-to-space"
    case position
    case fullscreen
    case minimize
}

public enum RestoreOutcome: String, Sendable {
    case ok
    case skip
    case fail
}

public enum StructuredLog {
    /// Restore line in the original spec §10.4 format. reason/detail are registered per-window skip extensions (see file header);
    /// with their default nil values, output is byte-for-byte identical to the frozen format.
    public static func restoreLine(layer: Int, wid: UInt32, app: String, action: RestoreAction,
                                   target: String, before: String, after: String, result: RestoreOutcome,
                                   reason: String? = nil, detail: String? = nil) -> String {
        var line = "[restore] L\(layer) wid=\(wid) app=\(app) action=\(action.rawValue)"
        + " target=\(target) before=\(before) after=\(after) result=\(result.rawValue)"
        if let reason { line += " reason=\(reason)" }
        if let detail { line += " detail=\(detail)" }
        return line
    }

    /// Degradation line in the original spec §10.4 format.
    public static func degradeLine(layer: Int, reason: String, detail: String) -> String {
        "[degrade] layer=L\(layer) reason=\(reason) detail=\(detail)"
    }
}

/// Log file sink: append to one file, create directory lazily; rotation policy deferred to wiring in tickets 10/19.
/// Thread safety: NSLock serializes writes and the directory-created flag.
public final class FileLogSink: LogWriting {
    private let lock = NSLock()
    private let fileURL: URL
    private let directory: URL
    // Protected by lock; the compiler cannot see that protection, hence nonisolated(unsafe) (Swift 5.10+).
    nonisolated(unsafe) private var directoryEnsured = false

    public init(directory: URL, fileName: String) {
        self.directory = directory
        self.fileURL = directory.appendingPathComponent(fileName)
    }

    public func write(_ line: String) {
        lock.lock()
        defer { lock.unlock() }
        if !directoryEnsured {
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            directoryEnsured = true
        }
        let stamped = "\(Self.timestampFormatter.string(from: Date())) \(line)\n"
        if let data = stamped.data(using: .utf8) {
            if let handle = try? FileHandle(forWritingTo: fileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                // First write: create the file if missing.
                try? data.write(to: fileURL)
            }
        }
    }

    private static let timestampFormatter: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
