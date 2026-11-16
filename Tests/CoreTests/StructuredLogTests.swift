import XCTest
@testable import Core

// StructuredLogTests — log format (spec §10.4) and file sink (lazy directory creation) acceptance.
// Seams: StructuredLog.restoreLine/degradeLine, FileLogSink(LogWriting).
final class StructuredLogTests: XCTestCase {
    /// [restore] line fields follow original spec §10.4 format.
    func testRestoreLineFormat() {
        let line = StructuredLog.restoreLine(
            layer: 2, wid: 173, app: "com.google.Chrome", action: .moveToSpace,
            target: "0A938E2D-1111-2222-3333-444455556666/2",
            before: "(100,200,800,600)", after: "(100,200,800,600)", result: .ok)
        XCTAssertEqual(line,
            "[restore] L2 wid=173 app=com.google.Chrome action=move-to-space "
            + "target=0A938E2D-1111-2222-3333-444455556666/2 "
            + "before=(100,200,800,600) after=(100,200,800,600) result=ok")
    }

    /// Registered skip extensions (reason=/detail=) follow frozen fields; defaults preserve the frozen format byte-for-byte.
    func testRestoreLineSkipExtensionKeys() {
        let line = StructuredLog.restoreLine(
            layer: 2, wid: 0, app: "com.t.gone", action: .moveToSpace,
            target: "A-uuid/1", before: "-", after: "-", result: .skip, reason: "app-not-running")
        XCTAssertEqual(line,
            "[restore] L2 wid=0 app=com.t.gone action=move-to-space "
            + "target=A-uuid/1 before=- after=- result=skip reason=app-not-running")

        let withDetail = StructuredLog.restoreLine(
            layer: 3, wid: 9, app: "com.t.fs", action: .fullscreen,
            target: "A-uuid/2", before: "b", after: "-", result: .skip,
            reason: "fullscreen-exit-pending", detail: "already-at-target")
        XCTAssertTrue(withDetail.hasSuffix("result=skip reason=fullscreen-exit-pending detail=already-at-target"),
                      "Actual line: \(withDetail)")
    }

    /// [degrade] line fields follow original spec §10.4 format.
    func testDegradeLineFormat() {
        let line = StructuredLog.degradeLine(layer: 2, reason: "probe-miss", detail: "SLSBridgedMoveWindowsToManagedSpaceOperation not found")
        XCTAssertEqual(line,
            "[degrade] layer=L2 reason=probe-miss detail=SLSBridgedMoveWindowsToManagedSpaceOperation not found")
    }

    /// File sink: lazy directory creation (first write), ISO8601 timestamp prefix, append writes.
    func testFileSinkLazyDirectoryAndAppend() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let dir = root.appendingPathComponent("logs")
        let sink = FileLogSink(directory: dir, fileName: "test.log")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.path), "Directory must be created lazily on first write")
        sink.write("[degrade] layer=L1 reason=probe-miss detail=x")
        sink.write("[restore] L1 wid=1 app=a action=position target=t before=b after=a result=skip")
        let text = try String(contentsOf: dir.appendingPathComponent("test.log"), encoding: .utf8)
        let lines = text.split(separator: "\n").map(String.init)
        XCTAssertEqual(lines.count, 2, "Second write must append instead of overwriting")
        XCTAssertTrue(lines[0].hasSuffix(" [degrade] layer=L1 reason=probe-miss detail=x"), "Actual line: \(lines[0])")
        XCTAssertTrue(lines[1].hasSuffix(" result=skip"))
        // Timestamp prefix: parseable ISO8601.
        let prefix = lines[0].dropLast(" [degrade] layer=L1 reason=probe-miss detail=x".count)
        XCTAssertNotNil(ISO8601DateFormatter().date(from: String(prefix)) ?? ISO8601DateFormatter.withFractionalSeconds.date(from: String(prefix)),
                        "Line must start with an ISO8601 timestamp: \(prefix)")
    }
}

extension ISO8601DateFormatter {
    static let withFractionalSeconds: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()
}
