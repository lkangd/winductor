import Core
import Foundation

// SnapshotEngine.swift — one-shot capture (display-presets ticket 03, spec §4.3/§8; replaces ticket 12's 2s polling/diffing + debounced persistence).
// Runs once only on explicit request (save/overwrite preset, debug command): CG enumeration → composition (AX title/geometry, SLS Space ownership,
// Display Ownership; see SnapshotComposer) → return with topology observed at composition start. No timer, notification observers, or persistence here;
// caller owns storage (PresetStore) and Not Ready/mirroring gates (save flow); reject while the restore pipeline holds exclusive SkyLight access.

/// Capture result: snapshot + topology observed at composition start (preset stored under that topology; both use the same display readings).
public struct LayoutCapture: Sendable {
    public let snapshot: Snapshot
    public let topology: ObservedTopology

    public init(snapshot: Snapshot, topology: ObservedTopology) {
        self.snapshot = snapshot
        self.topology = topology
    }
}

public enum SnapshotCaptureError: Error, Equatable {
    /// Restore/undo pipeline holds exclusive SkyLight access (composition's SLS reads would race; managedSpaces failure measured 11-03).
    case restoreInProgress
    /// No active displays.
    case noActiveDisplay
    /// Display set/geometry changed during sampling: content is mid-hotplug state, inconsistent with topology at composition start.
    case topologyChangedWhileComposing
}

public final class SnapshotEngine: @unchecked Sendable {
    /// Deferred geometry: override source during composition (production = RestoreEngine.DeferredGeometry).
    private let deferredGeometry: DeferredGeometryPort?
    /// Do not capture during exclusive restore access (composition reads SLS).
    private let session: SkyLightSession
    private let composer: SnapshotComposer
    private let enumerator: WindowEnumerating
    private let displaysProvider: () -> [Displays.Info]
    private let topologyProvider: ([Displays.Info]) -> ObservedTopology
    private let log: LogWriting?
    private let now: () -> Date

    public init(spaces: SpaceProviding?,
                log: LogWriting? = nil,
                enumerator: WindowEnumerating = CGWindowListEnumerator(),
                ax: WindowAXProbing = MinimalAXReader(),
                displaysProvider: @escaping () -> [Displays.Info] = Displays.active,
                topologyProvider: @escaping ([Displays.Info]) -> ObservedTopology = {
                    ObservedTopology(screens: Displays.topologyScreens($0))
                },
                deferredGeometry: DeferredGeometryPort? = nil,
                session: SkyLightSession = SkyLightSession(),
                now: @escaping () -> Date = Date.init) {
        // Composition and pending writes both use shared access and may overlap; serialize SLS reads through session.
        self.composer = SnapshotComposer(spaces: spaces.map(session.serializingReads), ax: ax)
        self.enumerator = enumerator
        self.displaysProvider = displaysProvider
        self.topologyProvider = topologyProvider
        self.log = log
        self.deferredGeometry = deferredGeometry
        self.session = session
        self.now = now
    }

    /// Capture once (synchronous; SLS/AX reads can take seconds during hotplug; caller chooses the thread).
    public func capture() throws -> LayoutCapture {
        guard let result = session.shared({ captureShared() }) else {
            log?.write("[snapshot] action=capture result=skip detail=restore-pipeline-exclusive")
            throw SnapshotCaptureError.restoreInProgress
        }
        return try result.get()
    }

    /// Display set + global geometry signature (compare before/after composition).
    static func displaySignature(_ displays: [Displays.Info]) -> [String] {
        displays.map { "\($0.uuid ?? "-")#\($0.bounds.minX),\($0.bounds.minY),\($0.bounds.width)x\($0.bounds.height)" }
            .sorted()
    }

    private func captureShared() -> Result<LayoutCapture, SnapshotCaptureError> {
        let started = Date()
        let displays = displaysProvider()
        guard !displays.isEmpty else {
            log?.write("[snapshot] action=capture result=fail detail=no-active-display")
            return .failure(.noActiveDisplay)
        }
        let topology = topologyProvider(displays)
        let snapshot = composer.compose(sample: enumerator.sample(), displays: displays, capturedAt: now(),
                                        geometryOverrides: deferredGeometry?.geometryOverrides() ?? [:])
        // Displays changed during sampling (SLS/AX can take seconds during hotplug) → content is mid-hotplug, topology is from the start: reject.
        // Measured 11-03 09:08:16: composition 2.2s after unplug began was stored under the starting topology; replug then failed six structure-gate rounds and abandoned restore.
        guard Self.displaySignature(displaysProvider()) == Self.displaySignature(displays) else {
            log?.write("[snapshot] action=capture topology=\(topology.identity.key) result=skip "
                + "detail=topology-changed-while-composing")
            return .failure(.topologyChangedWhileComposing)
        }
        let ms = Int(Date().timeIntervalSince(started) * 1000)
        log?.write("[snapshot] action=capture topology=\(topology.identity.key) result=ok "
            + "detail=displays=\(displays.count) spaces=\(snapshot.spaces.count) windows=\(snapshot.windows.count) ms=\(ms)")
        return .success(LayoutCapture(snapshot: snapshot, topology: topology))
    }
}
