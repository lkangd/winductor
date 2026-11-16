import AXFacade
import ApplicationServices
import Core
import CoreGraphics
import Foundation
import SpaceAdapter

// Injectable Restore pipeline boundaries. Production wraps SpaceAdapter and AXFacade; tests supply fakes without changing those modules' public APIs.

/// Space capabilities needed by Restore: L2 bridging, enumeration, and Degradation Ladder probes; extends Core.SpaceProviding.
public protocol SpaceBridge: SpaceProviding, Sendable {
    /// Layer availability combines probes, FORCE_DEGRADED, and runtime no-ops. L2 is bridge, L3 fullscreen, L4 minimized.
    func isLayerAvailable(_ layer: SpaceLayer) -> Bool

    /// Bridge windows to a display and Space. False means unchanged membership; the adapter already logged degradation.
    @discardableResult
    func moveWindowsToSpace(windowIDs: [UInt32], spaceID: Int64) throws -> Bool

    /// Try direct minimized bridging without poisoning L2 on failure. Batch by target Space; return moved or already-correct windows. Missing windows fall back individually.
    @discardableResult
    func tryMoveMinimized(windowIDs: [UInt32], spaceID: Int64) throws -> Set<UInt32>

    /// Start a Restore/Undo round by clearing prior runtime no-op flags. Probe and forced-degradation results remain unchanged; current-round failures still skip remaining work quickly.
    func beginRestoreRound()

    /// Active Space IDs determine AX visibility. Keep this a protocol requirement so existential dispatch uses the implementation rather than an extension default.
    func activeSpaceIDs() throws -> Set<Int64>
}

public extension SpaceBridge {
    /// Convenience query for L2 bridge availability.
    func isBridgeAvailable() -> Bool { isLayerAvailable(.bridge) }
}

/// Production SpaceBridge wrapper around SpaceAdapter.
public struct SpaceAdapterBridge: SpaceBridge {
    private let adapter: SpaceAdapter

    public init(_ adapter: SpaceAdapter) { self.adapter = adapter }

    public func managedSpaces() throws -> [SpaceEntry] { try adapter.managedSpaces() }
    public func spaceIDsByWindowID() throws -> [UInt32: Int64] { try adapter.spaceIDsByWindowID() }
    public func orderedOutWindowIDs(among windowIDs: [UInt32]) -> Set<UInt32>? {
        adapter.orderedOutWindowIDs(among: windowIDs)
    }
    public func isLayerAvailable(_ layer: SpaceLayer) -> Bool { adapter.isLayerAvailable(layer) }
    public func activeSpaceIDs() throws -> Set<Int64> { Set(try adapter.currentSpaceIDs().values) }
    public func beginRestoreRound() { adapter.clearRuntimeNoOp() }

    @discardableResult
    public func moveWindowsToSpace(windowIDs wids: [UInt32], spaceID: Int64) throws -> Bool {
        try adapter.moveWindowsToSpace(windowIDs: wids, spaceID: spaceID)
    }

    @discardableResult
    public func tryMoveMinimized(windowIDs wids: [UInt32], spaceID: Int64) throws -> Set<UInt32> {
        try adapter.tryMoveMinimized(windowIDs: wids, spaceID: spaceID)
    }
}

/// L1 geometry writer. AX permission and write errors throw and become result=fail diagnostics.
public protocol WindowGeometryWriting: Sendable {
    /// Prepare an AX index once per L1 batch, avoiding expensive repeated full-tree scans. The default no-op supports simulation and tests.
    func prepare(windowIDs: [UInt32])
    func apply(windowID: UInt32, position: CGPoint, size: CGSize) throws
}

public extension WindowGeometryWriting {
    func prepare(windowIDs: [UInt32]) {}
}

/// Production geometry writer indexes window IDs and sets AXPosition/AXSize. Missing Accessibility permission throws AXFacadeError.apiDisabled.
public final class AXGeometryWriter: WindowGeometryWriting, @unchecked Sendable {
    private let lock = NSLock()
    private var index: [UInt32: AXUIElement] = [:]
    /// Windows excluded from their owning app's complete AX list; attempts to position them always fail.
    private var notAXWindows = Set<UInt32>()

    public init() {}

    /// Index only target windows' CG owner PIDs, with 1.5-second per-app messaging timeouts. Fall back to full enumeration if no owners are known; apply() resolves individual misses.
    public func prepare(windowIDs: [UInt32]) {
        let owners = AXFacade.owners(of: windowIDs)
        let pids = Set(owners.values)
        let built = AXFacade.makeWindowIndex(pids: pids.isEmpty && !windowIDs.isEmpty ? nil : pids,
                                             timeoutPerApp: 1.5)
        let missing = Self.notAXWindows(owners: owners, index: Set(built.windows.keys), indexedPIDs: built.indexedPIDs)
        lock.lock()
        index = built.windows
        notAXWindows = missing
        lock.unlock()
    }

    /// Pure classification of windows absent from a successfully indexed owner.
    static func notAXWindows(owners: [UInt32: pid_t], index: Set<UInt32>, indexedPIDs: Set<pid_t>) -> Set<UInt32> {
        Set(owners.compactMap { wid, pid in indexedPIDs.contains(pid) && !index.contains(wid) ? wid : nil })
    }

    public func apply(windowID: UInt32, position: CGPoint, size: CGSize) throws {
        lock.lock()
        let element = index[windowID]
        let notAX = notAXWindows.contains(windowID)
        lock.unlock()
        // Known non-AX windows cannot be found by repeating the same AXWindows lookup; skip the timeout.
        if notAX { throw RestoreEngineError.notAXWindow }
        guard let element else {
            // A window created after prepare may be absent from the index; preserve behavior with a direct tree lookup.
            guard let fallback = AXFacade.findWindow(withWindowID: windowID) else {
                throw AXFacadeError.elementInvalid
            }
            try AXFacade.setPosition(fallback, position)
            try AXFacade.setSize(fallback, size)
            return
        }
        do {
            try AXFacade.setPosition(element, position)
            try AXFacade.setSize(element, size)
        } catch AXFacadeError.elementInvalid {
            // A stale AX element may invalidate during Restore. Rebuild and retry exactly once, then refresh the index on success.
            guard let fresh = AXFacade.findWindow(withWindowID: windowID) else {
                throw AXFacadeError.elementInvalid
            }
            try AXFacade.setPosition(fresh, position)
            try AXFacade.setSize(fresh, size)
            lock.lock()
            index[windowID] = fresh
            lock.unlock()
        }
    }
}

/// L3 writer enters fullscreen after target-display placement. It creates a fullscreen Space in the background; unavailable background exit affects Undo only.
public protocol WindowFullScreenWriting: Sendable {
    /// True enters fullscreen; false requests exit. Two-stage Undo avoids inaccessible background exit.
    func setFullScreen(windowID: UInt32, _ fullScreen: Bool) throws
}

/// L4 minimized-state writer for the unminimize/bridge/minimize fallback sequence.
public protocol WindowMinimizeWriting: Sendable {
    func setMinimized(windowID: UInt32, _ minimized: Bool) throws
}

/// Production fullscreen writer resolves the AX element and sets AXFullScreen. Missing permission throws apiDisabled and is logged as failure.
public struct AXFullScreenWriter: WindowFullScreenWriting {
    public init() {}

    public func setFullScreen(windowID wid: UInt32, _ fullScreen: Bool) throws {
        guard let element = AXFacade.findWindow(withWindowID: wid) else {
            throw AXFacadeError.elementInvalid
        }
        try AXFacade.setFullScreen(element, fullScreen)
    }
}

/// Production minimized-state writer resolves the AX element and sets AXMinimized.
public struct AXMinimizeWriter: WindowMinimizeWriting {
    public init() {}

    public func setMinimized(windowID wid: UInt32, _ minimized: Bool) throws {
        guard let element = AXFacade.findWindow(withWindowID: wid) else {
            throw AXFacadeError.elementInvalid
        }
        try AXFacade.setMinimized(element, minimized)
    }
}
