import AppKit
@testable import Core
import CoreGraphics
import Foundation
@testable import RestoreEngine
import SnapshotEngine
import XCTest

// DeferredGeometry public-boundary tests for recording, overrides, ticking, and lifecycle, using injected Space and geometry adapters.
final class DeferredGeometryTests: XCTestCase {
    private let entry = PendingGeometryEntry(windowID: 7, displayUUID: "A-uuid", x: 0.1, y: 0.2, w: 0.5, h: 0.4)

    private func makeModule(bridge: FakeBridge, geometry: FakeGeometry = FakeGeometry(),
                            session: SkyLightSession = SkyLightSession()) throws -> DeferredGeometry {
        DeferredGeometry(directory: try makeTempDir(), spaces: bridge, session: session,
                         writer: geometry, displaysProvider: { World.displays() },
                         frameReader: { _ in nil })
    }

    /// Capture pending targets before application so intermediate macOS geometry never becomes the next Restore target.
    func testRecordedPendingBecomesSnapshotOverride() throws {
        let module = try makeModule(bridge: FakeBridge(entries: [], byWindow: [:]))
        XCTAssertEqual(module.geometryOverrides(), [:])
        module.replacePending([entry])
        XCTAssertEqual(module.geometryOverrides(),
                       [7: WindowGeometryOverride(displayUUID: "A-uuid", x: 0.1, y: 0.2, w: 0.5, h: 0.4)])
    }

    /// Apply and consume windows on active Spaces; retain all others.
    func testTickAppliesOnlyWindowsOnActiveSpaces() throws {
        let bridge = FakeBridge(entries: [], byWindow: [7: 5, 8: 99])
        bridge.activeSpaces = [5]
        let geometry = FakeGeometry()
        let module = try makeModule(bridge: bridge, geometry: geometry)
        let other = PendingGeometryEntry(windowID: 8, displayUUID: "A-uuid", x: 0, y: 0, w: 1, h: 1)
        module.replacePending([entry, other])

        module.tick()

        XCTAssertEqual(geometry.calls, [FakeGeometry.Call(windowID: 7, position: CGPoint(x: 100, y: 200),
                                                          size: CGSize(width: 500, height: 400))])
        XCTAssertEqual(Array(module.geometryOverrides().keys), [8], "Applied windows no longer override snapshots")
    }

    /// Do not consume while Restore holds exclusivity and owns AX placement.
    func testTickSkippedWhilePipelineExclusive() throws {
        let bridge = FakeBridge(entries: [], byWindow: [7: 5])
        bridge.activeSpaces = [5]
        let geometry = FakeGeometry(), session = SkyLightSession()
        let module = try makeModule(bridge: bridge, geometry: geometry, session: session)
        module.replacePending([entry])

        session.exclusive("restore") { module.tick() }

        XCTAssertTrue(geometry.calls.isEmpty)
        XCTAssertEqual(Array(module.geometryOverrides().keys), [7])
    }

    /// If an old deferred write exceeds drain timeout, a new pipeline may proceed. Ignore stale results and reapply the new target afterward so late old writes cannot win.
    func testPipelineGeometryWinsOverDeferredApplyStillInFlightAfterDrainTimeout() throws {
        try assertPipelineGeometryWinsOverStaleDeferredApply(oldWriteReturnsDuringPipelineWrite: false)
    }

    /// Detect old in-flight work before L1 writes, even if it completes and unregisters before the L1 call returns.
    func testPipelineGeometryWinsWhenStaleDeferredApplyFinishesDuringPipelineWrite() throws {
        try assertPipelineGeometryWinsOverStaleDeferredApply(oldWriteReturnsDuringPipelineWrite: true)
    }

    private func assertPipelineGeometryWinsOverStaleDeferredApply(oldWriteReturnsDuringPipelineWrite: Bool) throws {
        let session = SkyLightSession(drainTimeout: 0.1)
        let bridge = FakeBridge(entries: [World.entry("A-uuid", index: 1, id: 5), World.entry("B-uuid", index: 1, id: 6)],
                                byWindow: [101: 5])
        bridge.activeSpaces = [5]
        let deferredWriter = FakeGeometry(), pipelineWriter = FakeGeometry(), log = LogSpy()
        let applyEntered = DispatchSemaphore(value: 0), releaseApply = DispatchSemaphore(value: 0)
        deferredWriter.onApply = { applyEntered.signal(); releaseApply.wait() }
        let dir = try makeTempDir()
        let module = DeferredGeometry(directory: dir, spaces: bridge, session: session, writer: deferredWriter,
                                      displaysProvider: { World.displays() }, log: log, frameReader: { _ in nil })
        module.replacePending([PendingGeometryEntry(windowID: 101, displayUUID: "A-uuid", x: 0.5, y: 0.5, w: 0.2, h: 0.2)])

        let staleTickDone = DispatchSemaphore(value: 0)
        DispatchQueue.global().async { module.tick(); staleTickDone.signal() }
        applyEntered.wait()
        if oldWriteReturnsDuringPipelineWrite {
            pipelineWriter.onApply = { releaseApply.signal(); staleTickDone.wait() }
        }

        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [World.topologyEntry(uuid: "A-uuid", name: "A", orientation: 0, x: 0, y: 0, w: 1000, h: 1000),
                       World.topologyEntry(uuid: "B-uuid", name: "B", orientation: 0, x: 2000, y: 0, w: 1000, h: 1000)],
            spaces: [World.userSpace("A-uuid", index: 1), World.userSpace("B-uuid", index: 1)],
            windows: [World.snapshotWindow(bundleID: "com.t.a", title: "Doc", sibling: 0,
                                           display: "A-uuid", space: 1, x: 0.1, y: 0.1, w: 0.4, h: 0.4)])
        let engine = RestoreEngine(
            store: PresetStore(directory: dir),
            spaces: bridge,
            enumerator: FakeEnumerator([World.sample(wid: 101, bundleID: "com.t.a", title: "Doc",
                                                     displayOrigin: .zero, displaySize: CGSize(width: 1000, height: 1000),
                                                     x: 0.3, y: 0.3, w: 0.4, h: 0.4)]),
            ax: FakeAX(), geometry: pipelineWriter, session: session, deferredGeometry: module,
            displaysProvider: { World.displays() }, rotationProvider: World.rotationProvider([:]), log: log)
        _ = try engine.restore(snapshot: snapshot)

        let target = FakeGeometry.Call(windowID: 101, position: CGPoint(x: 100, y: 100), size: CGSize(width: 400, height: 400))
        XCTAssertEqual(pipelineWriter.calls, [target], "The pipeline writes its target after drain timeout")

        if !oldWriteReturnsDuringPipelineWrite {
            releaseApply.signal()
            XCTAssertEqual(staleTickDone.wait(timeout: .now() + 2), .success)
        }
        XCTAssertTrue(log.all.contains("[restore] deferred wid=101 result=stale detail=pipeline-started-during-apply"),
                      "Actual: \(log.all)")
        XCTAssertEqual(module.geometryOverrides()[101],
                       WindowGeometryOverride(displayUUID: "A-uuid", x: 0.1, y: 0.1, w: 0.4, h: 0.4),
                       "Old deferred writes must not consume the pipeline's replacement target")

        deferredWriter.onApply = nil
        module.tick()
        XCTAssertEqual(deferredWriter.calls.last, target, "The next deferred write reapplies the pipeline target after the late old write")
        XCTAssertNil(module.geometryOverrides()[101])
    }

    /// Space changes trigger consumption without waiting for the next poll. start retains the service; stop breaks the cycle.
    func testStartedModuleConsumesOnSpaceChangeAndReleasesAfterStop() throws {
        let bridge = FakeBridge(entries: [], byWindow: [7: 5])
        bridge.activeSpaces = [5]
        let geometry = FakeGeometry()
        let center = NotificationCenter()
        weak var weakModule: DeferredGeometry?
        do {
            let module = try makeModule(bridge: bridge, geometry: geometry)
            module.replacePending([entry])
            module.start(interval: 60, center: center)
            weakModule = module
        }
        XCTAssertNotNil(weakModule, "Keep the service alive from start until stop")

        center.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        let applied = expectation(description: "applied")
        DispatchQueue.global().async {
            while geometry.calls.isEmpty { Thread.sleep(forTimeInterval: 0.02) }
            applied.fulfill()
        }
        wait(for: [applied], timeout: 3)

        weakModule?.stop()
        let released = expectation(description: "released")
        DispatchQueue.global().async {
            while weakModule != nil { Thread.sleep(forTimeInterval: 0.02) }
            released.fulfill()
        }
        wait(for: [released], timeout: 2)
    }
}
