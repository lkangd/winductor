import XCTest
@testable import Core

// SnapshotStoreTests — file primitive acceptance (atomic writes, corruption quarantine).
// Seam: SnapshotStore. live/history layout removed (display-presets ticket 02); see PresetStoreTests for preset layout.
// Capture logs through a LogWriting spy without writing them to disk.
final class SnapshotStoreTests: XCTestCase {
    private var root: URL!
    private var store: SnapshotStore!
    private var logLines: [String]!

    override func setUpWithError() throws {
        root = try makeTempDir()
        logLines = []
        store = SnapshotStore(directory: root, log: LogSpy { [weak self] in self?.logLines.append($0) })
    }
    override func tearDownWithError() throws {
        // Restore potentially tightened directory permissions to ensure cleanup succeeds.
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path)
        try? FileManager.default.removeItem(at: root)
    }

    private func snap(_ id: String) -> Snapshot {
        Snapshot(
            capturedAt: Date(timeIntervalSince1970: 0),
            topology: [TopologyDisplay(uuid: "U", localizedName: "d",
                                       frame: SnapshotDisplayFrame(x: 0, y: 0, w: 100, h: 100), orientation: 0)],
            spaces: [SnapshotSpace(displayUUID: "U", index: 1, kind: .user, fullscreenAppBundleID: nil)],
            windows: [SnapshotWindow(bundleID: "app.\(id)", title: id, siblingIndex: 0,
                                     displayUUID: "U", spaceIndex: 1,
                                     x: 0.1, y: 0.1, w: 0.5, h: 0.5, minimized: false)])
    }

    // MARK: Atomic writes

    /// Atomic-write contract: target contains complete new data; no temporary files remain; overwrite fully replaces content.
    func testAtomicWriteLeavesCompleteFileOnly() throws {
        let url = root.appendingPathComponent("k.json")
        let first = try snap("a").encoded()
        try SnapshotStore.atomicWrite(first, to: url)
        XCTAssertEqual(try Data(contentsOf: url), first)

        let second = try snap("b").encoded()
        try SnapshotStore.atomicWrite(second, to: url)
        XCTAssertEqual(try Data(contentsOf: url), second, "Overwrite must contain the complete new content")

        let leftovers = try FileManager.default.contentsOfDirectory(atPath: root.path)
            .filter { $0.contains(".tmp-") }
        XCTAssertTrue(leftovers.isEmpty, "No temporary files may remain: \(leftovers)")
    }

    /// On write failure (unwritable directory), preserve complete original target content without partial writes.
    func testFailedAtomicWritePreservesPreviousContent() throws {
        let url = root.appendingPathComponent("k.json")
        let first = try snap("a").encoded()
        try SnapshotStore.atomicWrite(first, to: url)

        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: root.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.path) }
        XCTAssertThrowsError(try SnapshotStore.atomicWrite(snap("b").encoded(), to: url))
        XCTAssertEqual(try Data(contentsOf: url), first, "Failed write must preserve original content unchanged")
    }

    // MARK: Corruption quarantine

    /// Quarantine = rename to "<original>.corrupt-<timestamp>", freeing original path; repeated same-second quarantine appends a number instead of overwriting.
    func testQuarantineRenamesAsideWithoutClobbering() throws {
        let url = root.appendingPathComponent("k.json")
        try Data("garbage".utf8).write(to: url)
        let first = try XCTUnwrap(store.quarantine(url))
        try Data("garbage2".utf8).write(to: url)
        let second = try XCTUnwrap(store.quarantine(url))

        XCTAssertTrue(first.lastPathComponent.hasPrefix("k.json.corrupt-"))
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path), "Original path must be absent after moving")
        XCTAssertEqual(try Data(contentsOf: first), Data("garbage".utf8))
    }
}

/// Test spy: capture log lines only, no disk writes.
final class LogSpy: LogWriting {
    private let handler: (String) -> Void
    init(_ handler: @escaping (String) -> Void) { self.handler = handler }
    func write(_ line: String) { handler(line) }
}
