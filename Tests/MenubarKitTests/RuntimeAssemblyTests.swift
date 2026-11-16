import Foundation
import XCTest
@testable import MenubarKit
import Core
import SnapshotEngine

/// Minimal mutable box for test probes without changing harness value semantics.
final class Unboxed<T> {
    var value: T
    init(_ value: T) { self.value = value }
}

// Save-flow assembly: PermissionMonitor supplies readiness; SkyLightSession exclusivity means restoring (display-presets 03).
// Seam: availability() on RuntimeAssembly.makeSavePresetFlow's result.
final class RuntimeAssemblyTests: XCTestCase {
    /// Availability follows permissions and exclusive restore ownership: notReady, available, restoring.
    func testLayoutCaptureAvailabilityFollowsMonitorAndRestorePipeline() throws {
        let granted = Unboxed(false)
        let monitor = PermissionMonitor(
            accessibilityProbe: { granted.value },
            screenCaptureProbe: { granted.value },
            titleSampler: { [] }
        )
        let session = SkyLightSession()
        let flow = RuntimeAssembly.makeSavePresetFlow(
            gatedBy: monitor,
            store: PresetStore(directory: FileManager.default.temporaryDirectory
                .appendingPathComponent("winductor-assembly-\(UUID().uuidString)")),
            spaces: nil,
            session: session,
            isMirrored: { false })
        XCTAssertEqual(flow.availability(), .notReady, "Saving is disabled while Not Ready")

        granted.value = true
        _ = monitor.checkNow()
        XCTAssertEqual(flow.availability(), .available, "Saving is available once both permissions are granted")

        session.exclusive("restore") {
            XCTAssertEqual(flow.availability(), .restoring, "Disabled while the restore pipeline has exclusive ownership")
        }
    }

    /// Shared Save/Overwrite capture excludes this app's windows while preserving all others and topology.
    func testSharedLayoutCaptureExcludesOwnWindows() throws {
        func window(_ bundleID: String) -> SnapshotWindow {
            SnapshotWindow(bundleID: bundleID, title: bundleID, siblingIndex: 0, displayUUID: "A",
                           spaceIndex: 1, x: 0, y: 0, w: 0.5, h: 0.5, minimized: false)
        }
        let topology = ObservedTopology(screens: [])
        let raw = LayoutCapture(snapshot: Snapshot(capturedAt: Date(timeIntervalSince1970: 0), topology: [], spaces: [],
                                                   windows: [window("com.example.editor"), window("app.winductor"),
                                                             window("com.example.terminal")]),
                                topology: topology)

        let capture = RuntimeAssembly.layoutCapture(excludingWindowsOf: "app.winductor") { raw }
        let captured = try capture()

        XCTAssertEqual(captured.snapshot.windows.map(\.bundleID), ["com.example.editor", "com.example.terminal"])
        XCTAssertEqual(captured.topology.identity.key, topology.identity.key)
    }
}
