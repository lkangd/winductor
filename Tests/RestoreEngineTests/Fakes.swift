@testable import Core  // Construct internal Displays.Info memberwise fixtures.
import CoreGraphics
import Foundation
import RestoreEngine
import SpaceAdapter  // SpaceLayer defines L3/L4 degradation capabilities.
import SnapshotEngine
import XCTest

// Injected Restore test adapters. Live AX/SLS acceptance is separate because this test process lacks Accessibility permission.

/// Space bridge fake updates membership on successful moves for idempotency tests. Mutable Spaces model fullscreen creation and Esc-driven destruction during Two-stage Undo.
final class FakeBridge: SpaceBridge, @unchecked Sendable {
    var entries: [SpaceEntry]
    var byWindow: [UInt32: Int64]
    var bridgeAvailable: Bool
    /// Inject L3/L4 availability; defaults to available.
    var layerAvailability: [SpaceLayer: Bool] = [:]
    /// Optional error thrown by moveWindowsToSpace.
    var moveError: Error?
    /// Return false without changing membership to simulate a bridge no-op; degrade bridging until beginRestoreRound.
    var moveReturnsFalse = false
    /// Runtime no-op flag cleared at the next round.
    private(set) var runtimeNoOp = false
    private(set) var roundsBegun = 0
    /// Force direct minimized movement to fail and use the fallback sequence.
    var minimizedDirectMoveFails = false
    /// Only these windows fail direct movement, testing partial batch fallback.
    var minimizedDirectMoveFailIDs: Set<UInt32> = []
    /// Override the active Space set when non-nil.
    var activeSpaces: Set<Int64>?
    /// Ordered-out windows. Nil means unavailable ordering data, exercising LiveWindowSet degradation.
    var orderedOut: Set<UInt32>?
    /// Optional delay before apply for bounded AX timeout tests.
    var applyDelay: TimeInterval?
    /// Fail the first N managedSpaces calls to model concurrent SLS conflicts and successful retry.
    var managedSpacesFailures = 0
    /// Disable bridging after the specified move count to model runtime timeout degradation.
    var degradeBridgeAfterMoves: Int?
    /// Per-move blocking hook for pipeline deadline tests.
    var moveHook: (() -> Void)?
    private(set) var moveCalls = 0
    private(set) var moves: [(wids: [UInt32], spaceID: Int64)] = []
    private(set) var directMinimizedMoves: [(windowID: UInt32, spaceID: Int64)] = []
    /// Record each batch direct-move invocation by target Space.
    private(set) var directMinimizedBatches: [(wids: [UInt32], spaceID: Int64)] = []

    init(entries: [SpaceEntry], byWindow: [UInt32: Int64], bridgeAvailable: Bool = true) {
        self.entries = entries
        self.byWindow = byWindow
        self.bridgeAvailable = bridgeAvailable
    }

    func managedSpaces() throws -> [SpaceEntry] {
        if managedSpacesFailures > 0 {
            managedSpacesFailures -= 1
            throw SpaceAdapterError.slsFailed("concurrent poller")
        }
        return entries
    }
    func spaceIDsByWindowID() throws -> [UInt32: Int64] { byWindow }
    func orderedOutWindowIDs(among windowIDs: [UInt32]) -> Set<UInt32>? {
        orderedOut.map { $0.intersection(windowIDs) }
    }
    func activeSpaceIDs() throws -> Set<Int64> { activeSpaces ?? [] }
    func beginRestoreRound() { roundsBegun += 1; runtimeNoOp = false }

    /// Degradation Ladder availability; L2 uses bridgeAvailable.
    func isLayerAvailable(_ layer: SpaceLayer) -> Bool {
        if layer == .bridge { return bridgeAvailable && !runtimeNoOp }
        return layerAvailability[layer] ?? true
    }

    @discardableResult
    func moveWindowsToSpace(windowIDs wids: [UInt32], spaceID: Int64) throws -> Bool {
        moveCalls += 1
        moveHook?()
        if let n = degradeBridgeAfterMoves, moveCalls >= n { bridgeAvailable = false }
        moves.append((wids, spaceID))
        if let moveError { throw moveError }
        if moveReturnsFalse { runtimeNoOp = true; return false }
        for w in wids { byWindow[w] = spaceID }
        return true
    }

    /// Direct minimized batch movement updates membership; already-correct windows also count as successful.
    @discardableResult
    func tryMoveMinimized(windowIDs wids: [UInt32], spaceID: Int64) throws -> Set<UInt32> {
        directMinimizedBatches.append((wids, spaceID))
        var moved = Set<UInt32>()
        for wid in wids {
            directMinimizedMoves.append((wid, spaceID))
            if minimizedDirectMoveFails || minimizedDirectMoveFailIDs.contains(wid) { continue }
            byWindow[wid] = spaceID
            moved.insert(wid)
        }
        return moved
    }
}

/// Geometry fake records calls and optionally throws AX-style errors.
final class FakeGeometry: WindowGeometryWriting, @unchecked Sendable {
    struct Call: Equatable {
        let windowID: UInt32
        let position: CGPoint
        let size: CGSize
    }
    // Lock calls because eight concurrent L1 lanes can otherwise lose appended records.
    private let callsLock = NSLock()
    private var _calls: [Call] = []
    var calls: [Call] { callsLock.lock(); defer { callsLock.unlock() }; return _calls }
    private(set) var prepareCalls = 0
    var error: Error?
    /// Delay apply beyond its timeout to test deferred geometry.
    var applyDelay: TimeInterval?
    /// Hook during apply to simulate a new Restore replacing pending work while AX blocks.
    var onApply: (() -> Void)?

    func prepare(windowIDs: [UInt32]) { prepareCalls += 1 }

    func apply(windowID: UInt32, position: CGPoint, size: CGSize) throws {
        if let d = applyDelay { Thread.sleep(forTimeInterval: d) }  // Delay past boundedApply's timeout.
        onApply?()
        callsLock.lock(); _calls.append(Call(windowID: windowID, position: position, size: size)); callsLock.unlock()
        if let error { throw error }
    }
}

/// Thread-safe diagnostic recorder.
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

/// Window enumeration fake local to this test target.
final class FakeEnumerator: WindowEnumerating, @unchecked Sendable {
    let samples: [CGWindowSample]
    init(_ samples: [CGWindowSample]) { self.samples = samples }
    func sample() -> [CGWindowSample] { samples }
}

/// Fullscreen writer records window/value calls and optionally throws.
final class FakeFullScreen: WindowFullScreenWriting, @unchecked Sendable {
    private(set) var calls: [(windowID: UInt32, value: Bool)] = []
    var error: Error?
    var bridge: FakeBridge?
    var createsSpace = true
    var onSet: (() -> Void)?

    init(bridge: FakeBridge? = nil) { self.bridge = bridge }

    func setFullScreen(windowID wid: UInt32, _ fullScreen: Bool) throws {
        calls.append((wid, fullScreen))
        if let error { throw error }
        onSet?()
        if fullScreen, createsSpace, let bridge,
           let current = bridge.entries.first(where: { $0.spaceID == bridge.byWindow[wid] }) {
            let id = (bridge.entries.map(\.spaceID).max() ?? 0) + 1
            let index = (bridge.entries.filter { $0.displayUUID == current.displayUUID }.map(\.index).max() ?? 0) + 1
            bridge.entries.append(World.entry(current.displayUUID, index: index, id: id, kind: 4))
            bridge.byWindow[wid] = id
        }
    }
}

/// Minimized writer records window/value calls and optionally throws.
final class FakeMinimize: WindowMinimizeWriting, @unchecked Sendable {
    private(set) var calls: [(windowID: UInt32, value: Bool)] = []
    var error: Error?

    func setMinimized(windowID wid: UInt32, _ minimized: Bool) throws {
        calls.append((wid, minimized))
        if let error { throw error }
    }
}

/// AX probe fake for Undo Snapshot composition and live minimized state.
struct FakeAX: WindowAXProbing {
    var minimizedIDs: Set<UInt32> = []
    var callCount = 0
    func probe(pid: Int32, windowID: UInt32) -> WindowAXState {
        WindowAXState(minimized: minimizedIDs.contains(windowID), fullScreen: false)
    }
}

// MARK: - Scenario helpers

enum World {
    /// Standard displays: A at (0,0,1000,1000), B at (2000,0,1000,1000), with injected rotation.
    static func displays(aOrientation: Int = 0, bOrientation: Int = 0) -> [Displays.Info] {
        [Displays.Info(id: 1, bounds: CGRect(x: 0, y: 0, width: 1000, height: 1000), uuid: "A-uuid"),
         Displays.Info(id: 2, bounds: CGRect(x: 2000, y: 0, width: 1000, height: 1000), uuid: "B-uuid")]
    }

    static func topologyEntry(uuid: String, name: String, orientation: Int,
                              x: Double, y: Double, w: Double, h: Double) -> TopologyDisplay {
        TopologyDisplay(uuid: uuid, localizedName: name,
                        frame: SnapshotDisplayFrame(x: x, y: y, w: w, h: h), orientation: orientation)
    }

    static func userSpace(_ displayUUID: String, index: Int) -> SnapshotSpace {
        SnapshotSpace(displayUUID: displayUUID, index: index, kind: .user, fullscreenAppBundleID: nil)
    }

    static func entry(_ displayUUID: String, index: Int, id: Int64, kind: Int = 0) -> SpaceEntry {
        SpaceEntry(spaceID: id, displayUUID: displayUUID, index: index, kind: kind)
    }

    static func snapshotWindow(bundleID: String, title: String, sibling: Int,
                               display: String, space: Int,
                               x: Double, y: Double, w: Double, h: Double,
                               minimized: Bool = false) -> SnapshotWindow {
        SnapshotWindow(bundleID: bundleID, title: title, siblingIndex: sibling,
                       displayUUID: display, spaceIndex: space,
                       x: x, y: y, w: w, h: h, minimized: minimized)
    }

    /// Convert display-relative normalized sample geometry to absolute bounds.
    static func sample(wid: UInt32, pid: Int32 = 100, bundleID: String, title: String?,
                       displayOrigin: CGPoint, displaySize: CGSize,
                       x: Double, y: Double, w: Double, h: Double,
                       onscreen: Bool = true) -> CGWindowSample {
        CGWindowSample(windowID: wid, pid: pid, bundleID: bundleID, title: title,
                       bounds: CGRect(x: displayOrigin.x + CGFloat(x) * displaySize.width,
                                      y: displayOrigin.y + CGFloat(y) * displaySize.height,
                                      width: CGFloat(w) * displaySize.width,
                                      height: CGFloat(h) * displaySize.height),
                       isOnscreen: onscreen)
    }

    /// Inject fixed rotation so unit tests never read physical display state.
    static func rotationProvider(_ map: [CGDirectDisplayID: Int]) -> (CGDirectDisplayID) -> Int {
        { map[$0] ?? 0 }
    }
}

extension XCTestCase {
    /// An isolated temporary directory per test, cleaned afterward.
    func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-restoretests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}

/// Local error modeling AX write failures without coupling the engine to a concrete error type.
struct FakeAXPermissionError: Error {}
