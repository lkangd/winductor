@testable import Core  // @testable: tests construct Displays.Info (memberwise init is internal; frozen Seams.swift cannot be changed).
import Foundation
import SnapshotEngine
import XCTest

// Fakes — ticket 12 injected test stubs: CG enumeration, AX reads, Space provider, log capture.
// Real display/window operations are read-only; all unit tests use injected fakes (ticket: cover what cannot be verified live with injected fakes).

/// Return preset samples sequentially (stay on final sample after exhaustion); record call count.
final class FakeEnumerator: WindowEnumerating, @unchecked Sendable {
    private let lock = NSLock()
    private let samples: [[CGWindowSample]]
    private var index = 0
    private(set) var callCount = 0

    init(_ samples: [CGWindowSample]...) {
        self.samples = samples.isEmpty ? [[]] : samples
    }

    /// Array form (for programmatically constructed sample sequences).
    init(_ samples: [[CGWindowSample]]) {
        self.samples = samples.isEmpty ? [[]] : samples
    }

    func sample() -> [CGWindowSample] {
        lock.lock(); defer { lock.unlock() }
        callCount += 1
        let s = samples[min(index, samples.count - 1)]
        index += 1
        return s
    }
}

/// AX read stub: counts calls (on-demand AX assertions; default batch protocol probes per window, counting each); minimized preset by window ID.
final class FakeAXProber: WindowAXProbing, @unchecked Sendable {
    private let lock = NSLock()
    private let minimizedIDs: Set<UInt32>
    private(set) var callCount = 0

    init(minimizedIDs: Set<UInt32> = []) {
        self.minimizedIDs = minimizedIDs
    }

    func probe(pid: Int32, windowID: UInt32) -> WindowAXState {
        lock.lock(); defer { lock.unlock() }
        callCount += 1
        return WindowAXState(minimized: minimizedIDs.contains(windowID), fullScreen: false)
    }
}

/// SpaceProviding fake (test implementation of frozen Core/Seams contract).
final class FakeSpaces: SpaceProviding, @unchecked Sendable {
    let entries: [SpaceEntry]
    let byWindow: [UInt32: Int64]
    /// Ordered-out windows (SLSWindowIsOrderedIn == false); nil = ordering data unavailable.
    let orderedOut: Set<UInt32>?

    init(entries: [SpaceEntry], byWindow: [UInt32: Int64], orderedOut: Set<UInt32>? = nil) {
        self.entries = entries
        self.byWindow = byWindow
        self.orderedOut = orderedOut
    }

    func managedSpaces() throws -> [SpaceEntry] { entries }
    func spaceIDsByWindowID() throws -> [UInt32: Int64] { byWindow }
    func orderedOutWindowIDs(among windowIDs: [UInt32]) -> Set<UInt32>? {
        orderedOut.map { $0.intersection(windowIDs) }
    }
}

/// Deferred geometry port fake: preset overrides.
final class FakeDeferredGeometry: DeferredGeometryPort, @unchecked Sendable {
    var overrides: [UInt32: WindowGeometryOverride] = [:]
    func geometryOverrides() -> [UInt32: WindowGeometryOverride] { overrides }
}

/// Log capture (same pattern as CoreTests LogSpy).
final class LogSpy: LogWriting, @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] {
        lock.lock(); defer { lock.unlock() }
        return lines
    }
    func write(_ line: String) {
        lock.lock(); defer { lock.unlock() }
        lines.append(line)
    }
}

extension XCTestCase {
    /// Single-display fake topology: UUID prefix + 1000×1000.
    func fakeDisplay(_ uuid: String, x: Double = 0, y: Double = 0,
                     w: Double = 1000, h: Double = 1000) -> Displays.Info {
        Displays.Info(id: 1, bounds: CGRect(x: x, y: y, width: w, height: h), uuid: uuid)
    }

    /// Isolated temporary directory (one per case, cleaned up afterward).
    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-enginetests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
