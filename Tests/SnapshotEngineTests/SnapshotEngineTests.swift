import Core
import Foundation
import XCTest
@testable import SnapshotEngine

// SnapshotEngineTests — one-shot capture (display-presets ticket 03, spec §4.3/§8):
//   No background polling/diffing/debounced persistence; capture() composes once per call (CG + AX + SLS + Display Ownership, see SnapshotComposer),
//   returning topology observed during composition; caller owns storage (save preset → PresetStore).
// Seam: SnapshotEngine.capture() + injected fake enumeration/AX/Spaces/topology.
final class SnapshotEngineTests: XCTestCase {
    private var log: LogSpy!

    override func setUpWithError() throws {
        log = LogSpy()
    }

    /// One call = one sample + composition: windows enter snapshot, AX reads only offscreen candidates, topology uses displays at composition start.
    func testCaptureComposesSnapshotOnceWithTopologyOfComposedDisplays() throws {
        let ax = FakeAXProber(minimizedIDs: [7])
        let enumerator = FakeEnumerator([sample(id: 1, bundleID: "com.a", title: "front"),
                                         sample(id: 7, bundleID: "com.a", title: "bg", onscreen: false)])
        let engine = makeEngine(enumerator, ax: ax)

        let capture = try engine.capture()

        XCTAssertEqual(enumerator.callCount, 1, "One-shot capture samples only once")
        XCTAssertEqual(ax.callCount, 1, "AX reads only offscreen candidates (zero AX for onscreen windows)")
        XCTAssertEqual(capture.snapshot.windows.map(\.title), ["bg", "front"])
        XCTAssertEqual(capture.snapshot.windows.map(\.minimized), [true, false])
        XCTAssertEqual(capture.snapshot.windows.map(\.spaceIndex), [1, 1])
        XCTAssertEqual(capture.topology.identity.displayUUIDs, [displayUUID])
        XCTAssertTrue(log.all.contains { $0.contains("[snapshot] action=capture") && $0.contains("result=ok") })
    }

    /// Preserve measured regression (11-03 09:08:16): displays change during sampling (SLS/AX can take seconds) → content is mid-hotplug,
    /// inconsistent with topology at composition start: reject snapshot (must not save into a preset under the starting topology).
    func testCaptureFailsWhenTopologyChangesWhileComposing() throws {
        final class Flip: @unchecked Sendable { var calls = 0 }
        let flip = Flip()
        let a = fakeDisplay(displayUUID)
        let b = fakeDisplay("BBBB-2222-2222-2222-222222222222", x: 1000)
        let engine = makeEngine(FakeEnumerator([sample(id: 1, bundleID: "com.a", title: "t")]),
                                displaysProvider: {
                                    flip.calls += 1
                                    return flip.calls == 1 ? [a, b] : [a]  // Start with 2 displays; one unplugged by sampling completion.
                                })
        XCTAssertThrowsError(try engine.capture()) { error in
            XCTAssertEqual(error as? SnapshotCaptureError, .topologyChangedWhileComposing)
        }
        XCTAssertTrue(log.all.contains { $0.contains("detail=topology-changed-while-composing") })
    }

    /// No active displays → reject.
    func testCaptureFailsWithoutActiveDisplay() {
        let engine = makeEngine(FakeEnumerator([]), displaysProvider: { [] })
        XCTAssertThrowsError(try engine.capture()) { error in
            XCTAssertEqual(error as? SnapshotCaptureError, .noActiveDisplay)
        }
    }

    /// No sampling while restore pipeline holds exclusive SkyLight (composition's SLS reads would race): report restore in progress, resume after exclusive access.
    func testCaptureRefusedWhileRestorePipelineExclusive() throws {
        let session = SkyLightSession()
        let enumerator = FakeEnumerator([sample(id: 1, bundleID: "com.t", title: "t")])
        let engine = makeEngine(enumerator, session: session)

        try session.exclusive("restore") {
            XCTAssertThrowsError(try engine.capture()) { error in
                XCTAssertEqual(error as? SnapshotCaptureError, .restoreInProgress)
            }
        }
        XCTAssertEqual(enumerator.callCount, 0, "Enumerator is not called during exclusive access")
        XCTAssertEqual(try engine.capture().snapshot.windows.map(\.title), ["t"], "Capture resumes after exclusive access")
    }

    /// Record pending windows using deferred target geometry (on same display; see SnapshotComposer).
    func testCaptureAppliesDeferredGeometryOverrides() throws {
        let deferred = FakeDeferredGeometry()
        deferred.overrides = [1: WindowGeometryOverride(displayUUID: displayUUID, x: 0.5, y: 0.5, w: 0.25, h: 0.25)]
        let engine = makeEngine(FakeEnumerator([sample(id: 1, bundleID: "com.t", title: "t")]),
                                deferredGeometry: deferred)
        let w = try XCTUnwrap(engine.capture().snapshot.windows.first)
        XCTAssertEqual([w.x, w.y, w.w, w.h], [0.5, 0.5, 0.25, 0.25])
    }

    /// No background cadence (spec §8 removed polling): without capture calls, no CG enumeration or logging.
    func testNoEnumerationWithoutExplicitCapture() {
        let enumerator = FakeEnumerator([sample(id: 1, bundleID: "com.t", title: "t")])
        let engine = makeEngine(enumerator)
        Thread.sleep(forTimeInterval: 0.2)
        withExtendedLifetime(engine) {
            XCTAssertEqual(enumerator.callCount, 0)
            XCTAssertEqual(log.all, [])
        }
    }

    /// Real CGWindowListCopyWindowInfo(.optionAll) sample takes milliseconds; print measured evidence.
    func testRealSamplingIsMillisecondLevel() {
        let enumerator = CGWindowListEnumerator()
        _ = enumerator.sample()  // warmup
        var total = 0.0
        let n = 5
        for _ in 0..<n {
            let t0 = DispatchTime.now()
            _ = enumerator.sample()
            total += Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000
        }
        let avg = total / Double(n)
        print(String(format: "[acceptance] Single sample (.optionAll + candidate filtering) avg = %.2f ms (04 baseline 6.7ms)", avg))
        XCTAssertLessThan(avg, 250, "Sampling should take milliseconds; 250ms is a generous CI jitter bound")
    }
}

// MARK: - Helpers

extension SnapshotEngineTests {
    var displayUUID: String { "AAAA-1111-1111-1111-111111111111" }

    func makeEngine(_ enumerator: FakeEnumerator, ax: WindowAXProbing = FakeAXProber(),
                    displaysProvider: (() -> [Displays.Info])? = nil,
                    session: SkyLightSession = SkyLightSession(),
                    deferredGeometry: DeferredGeometryPort? = nil) -> SnapshotEngine {
        let display = fakeDisplay(displayUUID)
        return SnapshotEngine(
            spaces: FakeSpaces(
                entries: [SpaceEntry(spaceID: 11, displayUUID: displayUUID, index: 1, kind: 0)],
                byWindow: [1: 11, 7: 11]),
            log: log,
            enumerator: enumerator,
            ax: ax,
            displaysProvider: displaysProvider ?? { [display] },
            topologyProvider: { infos in
                // Test topology: do not read real CG displays (fake display IDs may collide with local displays).
                ObservedTopology(screens: infos.map {
                    TopologyScreen(uuid: $0.uuid ?? "", name: "fake", frame: $0.bounds,
                                   pixelWidth: Int($0.bounds.width), pixelHeight: Int($0.bounds.height),
                                   rotation: 0, isMirrored: false)
                })
            },
            deferredGeometry: deferredGeometry,
            session: session)
    }

    func sample(id: UInt32, bundleID: String, title: String, onscreen: Bool = true) -> CGWindowSample {
        CGWindowSample(windowID: id, pid: 42, bundleID: bundleID, title: title,
                       bounds: CGRect(x: 100, y: 100, width: 400, height: 300),
                       isOnscreen: onscreen)
    }
}
