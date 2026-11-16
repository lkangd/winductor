import AppKit
import ApplicationServices
import Core
import CoreGraphics
import Foundation

// SpaceAdapter.swift — centralized private API layer (owned by ticket 13, spec §10.1/§10.2).
// Responsibilities: SLSCopyManagedDisplaySpaces enumeration, SLSCopySpacesForWindows window → Space (minimized windows report original Space),
//       SLSBridgedMoveWindowsToManagedSpaceOperation bridged moves (the textbook C entry SLSMoveWindowsToManagedSpace
//       silently does nothing for other apps' windows; disproved in spec §5.2, prohibited), per-layer startup probes,
//       runtime no-op detection (verify actual ownership changes after perform), and per-layer LAYOUTFIXER_FORCE_DEGRADED hooks.
// Layer mapping (restore Degradation Ladder, spec §6.1): bridge=L2, fullscreen=L3, minimized=L4.
// Load all SkyLight symbols with dlopen/dlsym, no link-time dependency (validated spike 05 pattern).

/// Restore capability layer (Degradation Ladder L2–L4; L1 AX geometry is in AXFacade, outside this module's probes).
public enum SpaceLayer: String, Sendable, CaseIterable {
    /// L2 bridged moves (across Spaces / displays).
    case bridge
    /// L3 fullscreen entry (AXFullScreen + bridged pre-positioning).
    case fullscreen
    /// L4 minimized restore (AXMinimized + bridging as needed).
    case minimized

    /// Layer number in spec §10.4 log lines.
    public var layerNumber: Int {
        switch self {
        case .bridge: return 2
        case .fullscreen: return 3
        case .minimized: return 4
        }
    }
}

/// Per-layer probe result (app capability status line source, spec §8.5).
public struct LayerProbe: Equatable, Sendable {
    public let layer: SpaceLayer
    public let available: Bool
    /// Unavailability reason (probe-miss / no-op), empty when available.
    public let reason: String
    public let detail: String

    public init(layer: SpaceLayer, available: Bool, reason: String = "", detail: String = "") {
        self.layer = layer
        self.available = available
        self.reason = reason
        self.detail = detail
    }
}

public enum SpaceAdapterError: Error, Equatable, Sendable {
    /// Private SkyLight symbol failed to load (version guard path, no crash).
    case skyLightUnavailable
    /// SLS call returned empty/failed.
    case slsFailed(String)
    /// Bridged operation class/selector missing or execution failed.
    case bridgedOpFailed(String)
    /// Target layer invalidated (failed probe / runtime no-op / forced FORCE_DEGRADED).
    case layerUnavailable(SpaceLayer)
}

/// Cross-thread result box for bounded execution (Swift classes cannot be nested in generic functions).
private final class BoundedResultBox<T: Sendable>: @unchecked Sendable {
    var value: Result<T, Error>?
}

public final class SpaceAdapter: SpaceProviding, @unchecked Sendable {
    // MARK: - Private SkyLight bindings (dlopen, no link-time dependency, as in spike)

    struct SkyLightAPI {
        let connectionID: Int32
        let copyManagedDisplaySpaces: (@convention(c) (Int32) -> CFArray?)?
        let copySpacesForWindows: (@convention(c) (Int32, Int, CFArray) -> CFArray?)?
        let copyManagedDisplayForWindow: (@convention(c) (Int32, UInt32) -> CFString?)?
        let spaceGetType: (@convention(c) (Int32, UInt64) -> Int32)?
        /// SLSWindowIsOrderedIn(cid, wid, &orderedIn) → CGError (measured in acceptance4 R1 diagnosis).
        let windowIsOrderedIn: (@convention(c) (Int32, UInt32, UnsafeMutablePointer<Bool>) -> Int32)?
    }

    private static func loadSym<T>(_ lib: String, _ name: String, as type: T.Type) -> T? {
        let h = lib.isEmpty ? dlopen(nil, RTLD_LAZY) : dlopen(lib, RTLD_LAZY)
        guard let hh = h, let p = dlsym(hh, name) else { return nil }
        return unsafeBitCast(p, to: type)
    }

    private static let skyLight: SkyLightAPI? = {
        let lib = "/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight"
        guard let conn = loadSym(lib, "SLSMainConnectionID", as: (@convention(c) () -> Int32).self) else { return nil }
        return SkyLightAPI(
            connectionID: conn(),
            copyManagedDisplaySpaces: loadSym(lib, "SLSCopyManagedDisplaySpaces", as: (@convention(c) (Int32) -> CFArray?).self),
            copySpacesForWindows: loadSym(lib, "SLSCopySpacesForWindows", as: (@convention(c) (Int32, Int, CFArray) -> CFArray?).self),
            copyManagedDisplayForWindow: loadSym(lib, "SLSCopyManagedDisplayForWindow", as: (@convention(c) (Int32, UInt32) -> CFString?).self),
            spaceGetType: loadSym(lib, "SLSSpaceGetType", as: (@convention(c) (Int32, UInt64) -> Int32).self),
            windowIsOrderedIn: loadSym(lib, "SLSWindowIsOrderedIn",
                                       as: (@convention(c) (Int32, UInt32, UnsafeMutablePointer<Bool>) -> Int32).self)
        )
    }()

    /// Bridged operation class availability diagnosis (nil = available; otherwise missing details).
    private static func bridgeOpClassIssue() -> String? {
        guard let cls = NSClassFromString(Self.bridgeOpClassName) as? NSObject.Type else { return "class missing" }
        guard class_getInstanceMethod(cls, NSSelectorFromString("initWithWindows:spaceID:")) != nil else {
            return "selector initWithWindows:spaceID: missing"
        }
        guard class_getInstanceMethod(cls, NSSelectorFromString("performWithWMBridgeDelegate")) != nil else {
            return "selector performWithWMBridgeDelegate missing"
        }
        return nil
    }

    private static let bridgeOpClassName = "SLSBridgedMoveWindowsToManagedSpaceOperation"

    /// CFNumber(wid) array → CFArray (same as spike).
    private static func windowIDArray(_ wids: [UInt32]) -> CFArray {
        let nums: [CFNumber] = wids.map { var v = Int32(bitPattern: $0); return CFNumberCreate(nil, .intType, &v)! }
        return nums as NSArray as CFArray
    }

    private static func cfInt64(_ v: Any?) -> Int64? {
        guard let n = v as? NSNumber else { return nil }
        var out: Int64 = 0
        return CFNumberGetValue(n as CFNumber, .sInt64Type, &out) ? out : nil
    }

    // MARK: - State

    /// Wait after moving windows for WindowServer to settle before checking ownership (spike measured 1.2s sufficient).
    let settleSeconds: TimeInterval
    /// Injectable spaceIDs reader (nil = direct SkyLight; tests inject fake/blocking reads).
    var spaceReader: ((UInt32) throws -> [Int64])?

    let log: LogWriting?
    private let lock = NSLock()
    /// Layers invalidated by runtime no-op detection (lock-protected; scoped to one restore round, cleared by clearRuntimeNoOp before the next).
    nonisolated(unsafe) private var runtimeNoOpLayers: Set<SpaceLayer> = []

    /// LAYOUTFIXER_FORCE_DEGRADED=bridge|fullscreen|minimized (spec §10.2 per-layer probe hook).
    static let forcedDegradedLayer: SpaceLayer? = {
        guard let raw = ProcessInfo.processInfo.environment["LAYOUTFIXER_FORCE_DEGRADED"], !raw.isEmpty else { return nil }
        return SpaceLayer(rawValue: raw)
    }()

    /// - Parameters:
    ///   - log: structured log sink ([degrade] lines formatted by Core.StructuredLog).
    ///   - settleSeconds: wait after bridging before ownership verification (default 1.2s, measured in spike).
    public init(log: LogWriting? = nil, settleSeconds: TimeInterval = 1.2, spaceReader: ((UInt32) throws -> [Int64])? = nil) {
        self.log = log
        self.settleSeconds = settleSeconds
        self.spaceReader = spaceReader
        // Log [degrade] probe-miss as soon as the hook applies (acceptance path: FORCE_DEGRADED=bridge → L2 unavailable + log).
        if let f = Self.forcedDegradedLayer {
            log?.write(StructuredLog.degradeLine(
                layer: f.layerNumber,
                reason: "probe-miss",
                detail: "forced by LAYOUTFIXER_FORCE_DEGRADED=\(f.rawValue)"
            ))
        }
    }

    // MARK: - Startup probes (spec §10.2: class existence + SLS symbols; per-layer reporting, no crash on failure)

    /// Probe all layers (capability status line source).
    public func probeLayers() -> [LayerProbe] {
        SpaceLayer.allCases.map(probeLayer)
    }

    /// Probe one layer: FORCE_DEGRADED > runtime no-op > structural probe (SLS symbols / bridge class / AX permission).
    public func probeLayer(_ layer: SpaceLayer) -> LayerProbe {
        if Self.forcedDegradedLayer == layer {
            return LayerProbe(layer: layer, available: false, reason: "probe-miss",
                              detail: "forced by LAYOUTFIXER_FORCE_DEGRADED=\(layer.rawValue)")
        }
        lock.lock()
        let noOp = runtimeNoOpLayers.contains(layer)
        lock.unlock()
        if noOp {
            return LayerProbe(layer: layer, available: false, reason: "no-op",
                              detail: "bridged move observed silent no-op in the latest restore round")
        }
        guard Self.skyLight != nil else {
            return LayerProbe(layer: layer, available: false, reason: "probe-miss", detail: "SkyLight symbols unavailable")
        }
        switch layer {
        case .bridge:
            if let issue = Self.bridgeOpClassIssue() {
                return LayerProbe(layer: layer, available: false, reason: "probe-miss", detail: issue)
            }
        case .fullscreen:
            // L3 = bridged pre-positioning to target display + AXFullScreen write; bridge class existence is a structural prerequisite.
            //(Missing AX permission does not change layer availability; ticket 18's Not Ready gate owns that, noted here only.)
            if let issue = Self.bridgeOpClassIssue() {
                return LayerProbe(layer: layer, available: false, reason: "probe-miss", detail: "bridge pre-move: \(issue)")
            }
        case .minimized:
            break // L4 structural requirement = SLS symbols (already checked); AXMinimized write permission is annotated below.
        }
        var detail = ""
        if !AXIsProcessTrusted() { detail = "AX permission not granted to this process (pipeline gate: ticket 18)" }
        return LayerProbe(layer: layer, available: true, detail: detail)
    }

    /// Quick layer availability lookup (restore pipeline Degradation Ladder).
    public func isLayerAvailable(_ layer: SpaceLayer) -> Bool {
        probeLayer(layer).available
    }

    // MARK: - SpaceProviding (frozen Core/Seams.swift seam)

    /// Flatten SLSCopyManagedDisplaySpaces: one-based index per display, kind 0=user desktop, 4=fullscreen (measured spec §5.1).
    public func managedSpaces() throws -> [SpaceEntry] {
        try SpaceAdapter.bounded(timeout: Self.bridgeReadTimeoutSeconds) { [self] in
            var out: [SpaceEntry] = []
            for display in try managedDisplays() {
                out.append(contentsOf: display.spaces)
            }
            return out
        }
    }

    /// CGWindowID → spaceID; minimized windows report original Space (measured spec §5.1).
    /// Omit auxiliary windows with no ownership (0 Spaces) and multi-Space sticky windows (>1) (spec §5.3 excludes them from restoration).
    public func spaceIDsByWindowID() throws -> [UInt32: Int64] {
        try SpaceAdapter.bounded(timeout: Self.bridgeReadTimeoutSeconds) { [self] in
            var out: [UInt32: Int64] = [:]
            for wid in Self.windowListWindowIDs() {
                let ids = try spaceIDs(windowID: wid)
                if ids.count == 1 { out[wid] = ids[0] }
            }
            return out
        }
    }

    /// Ordered-out windows from the supplied set (SLSWindowIsOrderedIn; hidden auxiliary and minimized windows, while real windows on other Spaces
    /// are ordered in, measured in acceptance4 R1 diagnosis). Missing symbol / read timeout = nil (Core.LiveWindowSet degrades accordingly);
    /// treat an individual read failure as ordered in (do not exclude).
    public func orderedOutWindowIDs(among windowIDs: [UInt32]) -> Set<UInt32>? {
        guard let sl = Self.skyLight, let isOrderedIn = sl.windowIsOrderedIn else { return nil }
        return try? SpaceAdapter.bounded(timeout: Self.bridgeReadTimeoutSeconds) {
            var out = Set<UInt32>()
            for wid in windowIDs {
                var orderedIn = true
                if isOrderedIn(sl.connectionID, wid, &orderedIn) == 0, !orderedIn { out.insert(wid) }
            }
            return out
        }
    }

    // MARK: - Read-only queries (shared by restore pipeline tickets 14/15 and debug commands)

    private struct ManagedDisplaySpaces {
        let uuid: String
        let spaces: [SpaceEntry]
        let currentSpaceID: Int64
    }

    /// Raw flattened SLSCopyManagedDisplaySpaces (preserve per-display structure and Current Space).
    private func managedDisplays() throws -> [ManagedDisplaySpaces] {
        guard let sl = Self.skyLight, let copy = sl.copyManagedDisplaySpaces else { throw SpaceAdapterError.skyLightUnavailable }
        guard let cf = copy(sl.connectionID) else { throw SpaceAdapterError.slsFailed("SLSCopyManagedDisplaySpaces returned nil") }
        var out: [ManagedDisplaySpaces] = []
        for e in cf as NSArray {
            guard let d = e as? NSDictionary else { continue }
            let uuid = d["Display Identifier"] as? String ?? "?"
            let current = (d["Current Space"] as? NSDictionary).flatMap { Self.cfInt64($0["id64"]) } ?? 0
            var spaces: [SpaceEntry] = []
            var index = 1 // One-based per display (referenced by snapshot schema spaceIndex).
            for s in (d["Spaces"] as? NSArray ?? []) {
                guard let sd = s as? NSDictionary else { continue }
                let id64 = Self.cfInt64(sd["id64"]) ?? 0
                // Key varies by version (lowercase type on this machine's 15.8.2); accept both spellings, then SLSSpaceGetType fallback (as in spike).
                let kind = Int(Self.cfInt64(sd["type"])
                    ?? Self.cfInt64(sd["Type"])
                    ?? Int64(sl.spaceGetType?(sl.connectionID, UInt64(id64)) ?? -1)) // Measured: 0=user desktop, 4=fullscreen.
                spaces.append(SpaceEntry(spaceID: id64, displayUUID: uuid, index: index, kind: kind))
                index += 1
            }
            out.append(ManagedDisplaySpaces(uuid: uuid, spaces: spaces, currentSpaceID: current))
        }
        return out
    }

    /// displayUUID → current Space id64.
    public func currentSpaceIDs() throws -> [String: Int64] {
        var out: [String: Int64] = [:]
        for display in try managedDisplays() { out[display.uuid] = display.currentSpaceID }
        return out
    }

    /// One window's Space ownership (SLSCopySpacesForWindows cid, 0x7; empty array = auxiliary window without ownership,
    /// multiple elements = multi-Space sticky window, spec §5.3).
    public func spaceIDs(windowID wid: UInt32) throws -> [Int64] {
        guard let sl = Self.skyLight, let copy = sl.copySpacesForWindows else { throw SpaceAdapterError.skyLightUnavailable }
        guard let res = copy(sl.connectionID, 0x7, Self.windowIDArray([wid])) else {
            throw SpaceAdapterError.slsFailed("SLSCopySpacesForWindows returned nil for wid=\(wid)")
        }
        return (res as NSArray).compactMap { Self.cfInt64($0) }
    }

    /// Stable UUID of one window's owning display (SLSCopyManagedDisplayForWindow).
    public func displayUUID(windowID wid: UInt32) throws -> String? {
        guard let sl = Self.skyLight, let copy = sl.copyManagedDisplayForWindow else { throw SpaceAdapterError.skyLightUnavailable }
        guard let cf = copy(sl.connectionID, wid) else { return nil }
        return cf as String
    }

    /// CGWindowIDs of all layer-0 normal windows (CGWindowListCopyWindowInfo, public API).
    static func windowListWindowIDs() -> [UInt32] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { w in
            guard (w["kCGWindowLayer"] as? Int) == 0, let n = w["kCGWindowNumber"] as? Int else { return nil }
            return UInt32(n)
        }
    }

    // MARK: - Bridged moves (L2, working form measured in spec §5.1)

    /// Bridge windows to target Space and detect runtime no-ops (spec §10.2).
    /// - Returns: true = ownership changed (or windows already at target Space); false = ownership unchanged after perform (no-op,
    ///   logged [degrade] layer=L2 reason=no-op and marked bridge layer unavailable).
    /// - Throws: `SpaceAdapterError.layerUnavailable(.bridge)` (failed probe / already invalidated / FORCE_DEGRADED).
    @discardableResult
    public func moveWindowsToSpace(windowIDs wids: [UInt32], spaceID: Int64) throws -> Bool {
        guard isLayerAvailable(.bridge) else { throw SpaceAdapterError.layerUnavailable(.bridge) }
        var before: [[Int64]] = []
        for wid in wids {
            // Read timeout: do not cascade skips (invalidating the layer would lose Space restoration for all remaining entries; measured worse outcomes);
            // ownership unknown → throw, letting the engine count one window failure and continue.
            guard let ids = Self.spaceIDsBounded(wid, timeout: Self.bridgeReadTimeoutSeconds,
                                                 reader: spaceReader ?? { [weak self] in try self!.spaceIDs(windowID: $0) }) else {
                log?.write(StructuredLog.degradeLine(layer: SpaceLayer.bridge.layerNumber, reason: "bridge-timeout",
                          detail: "space-read wid=\(wid) waited=\(Int(Self.bridgeReadTimeoutSeconds))s"))
                throw SpaceAdapterError.slsFailed("space-read timeout wid=\(wid)")
            }
            before.append(ids)
        }
        // Already at target Space: nothing to do, not a no-op.
        if before.allSatisfy({ $0 == [spaceID] }) { return true }

        // Bounded execution: prevent one long WindowServer stall from blocking the entire round (measured 159s/111s); timeout marks the layer unavailable
        // (remaining bridges in this round skip quickly so subsequent SLS reads avoid the same wedge); server-side migration usually eventually completes.
        switch Self.performBridgedMoveBounded(wids, spaceID: UInt64(spaceID), timeout: Self.bridgeOpTimeoutSeconds) {
        case .completed(let issue):
            if let issue { throw SpaceAdapterError.bridgedOpFailed(issue) }
        case .timedOut:
            // Do not invalidate the layer on timeout (cascading skips lost Space restoration for remaining entries in measurements); server-side migration usually eventually completes,
            // so use observed ownership below; the engine pipeline deadline bounds total work.
            log?.write(StructuredLog.degradeLine(layer: SpaceLayer.bridge.layerNumber, reason: "bridge-timeout",
                      detail: "wids=\(wids) target=\(spaceID) waited=\(Int(Self.bridgeOpTimeoutSeconds))s"))
        }
        // Poll settlement (measured: fixed 1.2s × serial bridges = 6s waiting for 5 windows, visibly restoring one by one):
        // return once all windows change ownership; otherwise wait the full settleSeconds before declaring no-op (same semantics as before).
        switch Self.awaitAttributionChange(wids, before: before, settle: settleSeconds,
                                           poll: Self.settlePollSeconds, readTimeout: Self.bridgeReadTimeoutSeconds,
                                           reader: spaceReader ?? { [weak self] in try self!.spaceIDs(windowID: $0) }) {
        case .moved:
            return true
        case .unknown(let wid):
            // Verification read timed out: ownership unknown → treat as moved (op without an error likely succeeded); log the observation.
            log?.write(StructuredLog.degradeLine(layer: SpaceLayer.bridge.layerNumber, reason: "verify-timeout",
                      detail: "wid=\(wid) waited=\(Int(Self.bridgeReadTimeoutSeconds))s assume-moved"))
            return true
        case .unchanged:
            markRuntimeNoOp(detail: "attribution unchanged after perform wids=\(wids) target=\(spaceID)")
            return false
        }
    }

    /// Ownership settlement outcome after bridging.
    enum SettleResult: Equatable {
        /// All windows changed ownership (early return), or at least one changed when time expired.
        case moved
        /// Full settle period elapsed with no ownership changes (no-op signature).
        case unchanged
        /// A window's ownership read timed out (unknown).
        case unknown(wid: UInt32)
    }

    /// Ownership settlement polling interval (seconds).
    static let settlePollSeconds: TimeInterval = 0.05

    /// Poll ownership until every window changes or settle expires (reader injected for unit tests).
    static func awaitAttributionChange(
        _ wids: [UInt32], before: [[Int64]], settle: TimeInterval, poll: TimeInterval,
        readTimeout: TimeInterval, reader: @escaping (UInt32) throws -> [Int64]
    ) -> SettleResult {
        let r = awaitAttributionChanges(wids, before: before, settle: settle, poll: poll,
                                        readTimeout: readTimeout, stopOnUnknown: true, reader: reader)
        if let wid = r.unknown.first { return .unknown(wid: wid) }
        return r.changed.isEmpty ? .unchanged : .moved
    }

    /// Per-window settlement results (ticket 16: L4 batch direct moves need unmoved members for per-window fallback).
    struct PerWindowSettle: Equatable {
        /// Windows whose ownership changed.
        var changed: Set<UInt32> = []
        /// Windows whose ownership read timed out (unknown): never reread after one timeout (each read can take readTimeout).
        var unknown: [UInt32] = []
    }

    /// Poll per-window ownership: return once all windows settle (changed / unknown), otherwise wait the full settle period;
    /// stopOnUnknown = return on first read timeout (original awaitAttributionChange semantics).
    static func awaitAttributionChanges(
        _ wids: [UInt32], before: [[Int64]], settle: TimeInterval, poll: TimeInterval,
        readTimeout: TimeInterval, stopOnUnknown: Bool = false,
        reader: @escaping (UInt32) throws -> [Int64]
    ) -> PerWindowSettle {
        let deadline = Date().addingTimeInterval(settle)
        var out = PerWindowSettle()
        while true {
            Thread.sleep(forTimeInterval: min(poll, max(0, deadline.timeIntervalSinceNow)))
            for (i, wid) in wids.enumerated() where !out.changed.contains(wid) && !out.unknown.contains(wid) {
                guard let ids = spaceIDsBounded(wid, timeout: readTimeout, reader: reader) else {
                    out.unknown.append(wid)
                    if stopOnUnknown { return out }
                    continue
                }
                if ids != before[i] { out.changed.insert(wid) }
            }
            if out.changed.count + out.unknown.count == wids.count || Date() >= deadline { return out }
        }
    }

    /// Bridged operation executor (form validated by spike moveto):
    /// NSClassFromString → class_createInstance → IMP call initWithWindows:spaceID: → performWithWMBridgeDelegate.
    /// Return nil = executed; otherwise failure details.
    /// Bounded bridged operation outcome.
    enum BridgedOutcome { case completed(issue: String?); case timedOut }

    /// Bridged operation timeout (seconds): performBridgedMove is a synchronous private API with no timeout;
    /// WindowServer migration of one window measured 159s, blocking the entire restore; bound using a dedicated thread + semaphore.
    /// After timeout, stop waiting and continue (server-side migration usually eventually completes; verify observed ownership).
    static let bridgeOpTimeoutSeconds: TimeInterval = 8
    /// SkyLight read timeout (seconds): spaceIDs also blocks when wedged (measured 111s); bound it as well.
    static let bridgeReadTimeoutSeconds: TimeInterval = 5

    /// Generic bounded execution: wedged SkyLight calls cannot be interrupted; abandon the thread and continue (timeout throws slsFailed).
    static func bounded<T: Sendable>(
        timeout: TimeInterval, work: @escaping @Sendable () throws -> T
    ) throws -> T {
        let box = BoundedResultBox<T>()
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.value = Result { try work() }
            semaphore.signal()
        }
        guard semaphore.wait(timeout: .now() + timeout) != .timedOut, let result = box.value else {
            throw SpaceAdapterError.slsFailed("bounded-read timeout \(timeout)s")
        }
        return try result.get()
    }

    /// Bounded SkyLight spaceIDs read (also blocks when wedged; reader injected for unit tests).
    /// Return nil = timeout (unknown ownership).
    static func spaceIDsBounded(
        _ wid: UInt32, timeout: TimeInterval,
        reader: @escaping (UInt32) throws -> [Int64]
    ) -> [Int64]? {
        final class Box: @unchecked Sendable { var ids: [Int64]? }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.ids = try? reader(wid)
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + timeout) == .timedOut { return nil }
        return box.ids
    }

    /// Timeout wrapper (runner injected for unit tests; production calls performBridgedMove directly).
    static func performBridgedMoveBounded(
        _ wids: [UInt32], spaceID: UInt64, timeout: TimeInterval,
        runner: @escaping ([UInt32], UInt64) -> String? = { SpaceAdapter.performBridgedMove($0, spaceID: $1) }
    ) -> BridgedOutcome {
        final class Box: @unchecked Sendable { var issue: String? }
        let box = Box()
        let semaphore = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .userInitiated).async {
            box.issue = runner(wids, spaceID)
            semaphore.signal()
        }
        if semaphore.wait(timeout: .now() + timeout) == .timedOut {
            return .timedOut
        }
        return .completed(issue: box.issue)
    }

    static func performBridgedMove(_ wids: [UInt32], spaceID: UInt64) -> String? {
        guard let cls = NSClassFromString(bridgeOpClassName) as? NSObject.Type else { return "class missing" }
        let initSel = NSSelectorFromString("initWithWindows:spaceID:")
        guard let method = class_getInstanceMethod(cls, initSel) else { return "selector initWithWindows:spaceID: missing" }
        guard let alloc = class_createInstance(cls, 0) as AnyObject? else { return "class_createInstance failed" }
        typealias InitFn = @convention(c) (AnyObject, Selector, AnyObject, UInt64) -> AnyObject
        let windows = wids.map { NSNumber(value: $0) } as NSArray
        let op = unsafeBitCast(method_getImplementation(method), to: InitFn.self)(alloc, initSel, windows, spaceID)
        let performSel = NSSelectorFromString("performWithWMBridgeDelegate")
        guard let performMethod = class_getInstanceMethod(type(of: op), performSel) else {
            return "selector performWithWMBridgeDelegate missing"
        }
        typealias PerformFn = @convention(c) (AnyObject, Selector) -> Void
        unsafeBitCast(method_getImplementation(performMethod), to: PerformFn.self)(op, performSel)
        return nil
    }

    /// Clear runtime no-op invalidation (display-presets ticket 12: called at the start of each restore round).
    /// A single-window no-op often means only that window cannot move (e.g. stuck in fullscreen Space), not global bridge failure; do not poison every later round.
    /// Failed probes / FORCE_DEGRADED are unaffected and remain unavailable.
    public func clearRuntimeNoOp() {
        lock.lock()
        runtimeNoOpLayers.removeAll()
        lock.unlock()
    }

    /// Runtime no-op detection: invalidate the layer + [degrade] log (spec §10.2: silent no-op indicates failure).
    func markRuntimeNoOp(reason: String = "no-op", detail: String) {
        lock.lock()
        runtimeNoOpLayers.insert(.bridge)
        lock.unlock()
        log?.write(StructuredLog.degradeLine(layer: SpaceLayer.bridge.layerNumber, reason: reason, detail: detail))
    }
}
