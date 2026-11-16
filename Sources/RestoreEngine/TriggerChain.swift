import Localization
import Core
import Foundation

// TriggerChain evaluates presets after screen events: debounce 1.5 seconds, sample stable Spaces at 500 ms intervals, compute topology, then restore an Auto Preset or request a Restore Prompt. Not Ready, mirroring, and absent presets produce no Restore; invalid prompts dismiss immediately. Startup and unchanged topologies do nothing. Changed topology cancels a running round and triggers reevaluation afterward. Bounded aftershock replays reuse the original preset and Undo Snapshot without repeat notices. Clock, scheduler, topology, readiness, Spaces, restorer, store, and log seams are injectable; structured timestamps expose the decision path.

/// TriggerChain timing constants (spec §10.3).
public enum TriggerChainConstants {
    /// Debounce for 1.5 seconds of silence; new events restart the timer.
    public static let debounceQuietPeriod: TimeInterval = 1.5
    /// Interval between two stable Space samples: 500 ms.
    public static let spaceStableInterval: TimeInterval = 0.5
    /// Bound total stability samples, including unavailable/changing results. On exhaustion, evaluate the current topology instead of polling forever; Restore remains one-shot.
    public static let spaceStableMaxSamples = 6
    /// Aftershock window after Auto Restore completion. macOS can emit another unchanged-topology event and rearrange windows 2–6 seconds after reconnection.
    public static let aftershockWindow: TimeInterval = 10
    /// Maximum aftershock replays per Auto Restore; prevents an unbounded retry loop.
    public static let aftershockMaxReapplies = 2
    /// Use a shorter debounce for predicted aftershocks: same topology, inside the window, and no disconnect trace. Ordinary events retain the full delay.
    public static let aftershockDebounceQuietPeriod: TimeInterval = 0.5
}

/// Injectable clock supplies diagnostic at= timestamps; tests use virtual time.
public protocol TriggerClockProviding: Sendable {
    func now() -> Date
}

/// Production system clock.
public struct SystemTriggerClock: TriggerClockProviding {
    public init() {}
    public func now() -> Date { Date() }
}

/// Scheduler for debounce and Space stability checks; tests advance callbacks explicitly.
public protocol TriggerChainScheduling: Sendable {
    func schedule(after: TimeInterval, _ fire: @escaping @Sendable () -> Void)
    /// Cancel all pending callbacks before rescheduling a debounce timer.
    func cancelScheduled()
}

/// Production serial-queue scheduler using asyncAfter and cancellable DispatchWorkItems.
public final class DispatchTriggerScheduler: TriggerChainScheduling {
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var pending: [DispatchWorkItem] = []

    public init(queue: DispatchQueue = DispatchQueue(label: "winductor.trigger-chain")) {
        self.queue = queue
    }

    public func schedule(after: TimeInterval, _ fire: @escaping @Sendable () -> Void) {
        lock.lock()
        let item = DispatchWorkItem(block: fire)
        pending.append(item)
        lock.unlock()
        queue.asyncAfter(deadline: .now() + after, execute: item)
    }

    public func cancelScheduled() {
        lock.lock()
        pending.forEach { $0.cancel() }
        pending.removeAll()
        lock.unlock()
    }
}

/// Space signature source for stability checks (spec §6.2).
public protocol SpaceListProviding: Sendable {
    /// Canonical sorted displayUUID#index#kind entries; nil means the sample is unavailable.
    func spaceList() -> [String]?
}

/// Production Space list wrapper around SpaceProviding's expanded managed display Spaces.
public struct ManagedSpaceListProvider: SpaceListProviding {
    private let provider: SpaceProviding

    public init(_ provider: SpaceProviding) { self.provider = provider }

    public func spaceList() -> [String]? {
        guard let entries = try? provider.managedSpaces() else { return nil }
        return entries.map { "\($0.displayUUID)#\($0.index)#\($0.kind)" }.sorted()
    }
}

/// Restore pipeline boundary: invoke one-shot Restore, with fake implementations in tests.
public protocol SnapshotRestoring: Sendable {
    @discardableResult
    func restore(snapshot: Snapshot) throws -> RestoreReport
    /// preserveUndo retains the pre-Restore snapshot for aftershock replay. Keep it a protocol requirement for existential dynamic dispatch.
    @discardableResult
    func restore(snapshot: Snapshot, preserveUndo: Bool) throws -> RestoreReport
    /// Cooperative cancellation token. Decorators must forward this protocol requirement or existential default dispatch would discard it.
    @discardableResult
    func restore(snapshot: Snapshot, preserveUndo: Bool, cancellation: RestoreCancellation?) throws -> RestoreReport
}

public extension SnapshotRestoring {
    /// Implementations without Undo Snapshot preservation fall back to ordinary Restore.
    @discardableResult
    func restore(snapshot: Snapshot, preserveUndo: Bool) throws -> RestoreReport {
        try restore(snapshot: snapshot)
    }

    /// Implementations without cancellation ignore the token and finish the round.
    @discardableResult
    func restore(snapshot: Snapshot, preserveUndo: Bool, cancellation: RestoreCancellation?) throws -> RestoreReport {
        try restore(snapshot: snapshot, preserveUndo: preserveUndo)
    }
}

/// Production TriggerChain invokes RestoreEngine's one-round pipeline directly.
extension RestoreEngine: SnapshotRestoring {}

/// Screen-parameter notifications drive this state machine. onOutcome delivers decisions; onNotice delivers manual completion notifications.
public final class TriggerChain: @unchecked Sendable {
    private enum Phase: Equatable {
        case idle, debouncing, stabilizing, restoring
    }

    /// Topology comparison uses identity key and mirroring. Resolution, offset, and primary display do not participate (spec §3.1).
    private struct TopologyState: Equatable {
        let key: String
        let isMirrored: Bool
        let displayCount: Int

        init(_ observed: ObservedTopology) {
            key = observed.identity.key
            isMirrored = observed.isMirrored
            displayCount = observed.displays.count
        }
    }

    /// Latest Auto Restore pins the snapshot for aftershock replay; topology changes, manual Restore, and cancellation invalidate it.
    private struct AutoRestoreRecord {
        let presetID: String
        let key: String
        let snapshot: Snapshot
        let doneAt: Date
        var reapplies: Int
        /// The triggering Space/display-geometry signature lets an identical first aftershock sample count as stable.
        let stableSignature: [String]?
    }

    /// Compute the settled action under stateLock and execute it outside the lock.
    private enum Decision {
        case outcome(TriggerOutcome)
        case autoRestore(preset: Preset, topology: PresetTopology, cancellation: RestoreCancellation)
    }

    private let localization: Localization
    private let presets: PresetStore
    private let restorer: SnapshotRestoring
    /// A nil Space source yields unavailable samples until the bounded fallback.
    private let spaces: SpaceListProviding?
    private let topologyProvider: () -> ObservedTopology
    /// Not Ready means no action; production reads PermissionMonitor.status.isReady.
    private let readiness: () -> Bool
    private let clock: TriggerClockProviding
    private let scheduler: TriggerChainScheduling
    private let log: LogWriting?
    /// Share this degradation collector with RestoreEngine and SpaceAdapter.
    private let degradeCollector: DegradeCollectingLog?
    /// Manual Restore runs through a background serial executor so menu and prompt actions do not block the main thread.
    private let restoreEnqueue: (@escaping @Sendable () -> Void) -> Void
    /// Manual completion notifications; Auto Restore notices use onOutcome.
    private let onNotice: @Sendable (RestoreNotice) -> Void
    /// Decision boundary for Restore Prompt and Auto Restore notice presentation.
    private let onOutcome: @Sendable (TriggerOutcome) -> Void

    // stateLock protects the following state. Invoke RestoreEngine outside the lock (runRestore).
    private let stateLock = NSLock()
    private var phase: Phase = .idle
    /// Topology baseline from the last decision or initial construction.
    private var settled: TopologyState
    /// Remember any non-baseline topology during debounce, including a quick disconnect/reconnect; clear on settle.
    private var sawDivergenceDuringDebounce = false
    /// A screen event arrived during Restore; reevaluate after completion.
    private var eventDuringRestore = false
    /// Running Restore's topology key and cancellation token.
    private var activeRestore: (cancellation: RestoreCancellation, key: String)?
    /// Space stability sampling is in progress; resume if a resetting event leaves topology unchanged.
    private var stabilizationPending = false
    /// A pending aftershock replay; nil means ordinary topology evaluation.
    private var pendingReapply: AutoRestoreRecord?
    /// Consecutive matching samples; reset when a sample changes.
    private var consecutiveSamples = 0
    /// Total sample count for the fallback bound.
    private var totalSamples = 0
    /// Previous stability signature.
    private var lastSpaceSignature: [String]?
    private var lastAutoRestore: AutoRestoreRecord?
    /// Predicted aftershock uses a short debounce; extend it if the prediction is false at settle.
    private var debouncedAsAftershock = false
    /// Emit topologyChanging once per change round, resetting after evaluation.
    private var promptInvalidated = false

    /// Each trigger record carries an ISO8601 timestamp with fractional seconds, independent of outer sink formatting.
    private static let stampFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    public init(presets: PresetStore,
                restorer: SnapshotRestoring,
                spaces: SpaceListProviding?,
                topologyProvider: @escaping () -> ObservedTopology = ObservedTopology.current,
                readiness: @escaping () -> Bool = { true },
                clock: TriggerClockProviding = SystemTriggerClock(),
                scheduler: TriggerChainScheduling = DispatchTriggerScheduler(),
                log: LogWriting? = nil,
                degradeCollector: DegradeCollectingLog? = nil,
                restoreEnqueue: @escaping (@escaping @Sendable () -> Void) -> Void = { work in
                    DispatchQueue(label: "winductor.restore", qos: .userInitiated).async(execute: work)
                },
                onNotice: @escaping @Sendable (RestoreNotice) -> Void = { _ in },
                onOutcome: @escaping @Sendable (TriggerOutcome) -> Void = { _ in },
                localization: Localization = L10n.current) {
        self.localization = localization
        self.presets = presets
        self.restorer = restorer
        self.spaces = spaces
        self.topologyProvider = topologyProvider
        self.readiness = readiness
        self.clock = clock
        self.scheduler = scheduler
        self.log = log
        self.degradeCollector = degradeCollector
        self.restoreEnqueue = restoreEnqueue
        self.onNotice = onNotice
        self.onOutcome = onOutcome
        // Capture startup topology without evaluating it; the first later change triggers evaluation (spec §5.1).
        settled = TopologyState(topologyProvider())
        log?.write(chainLine(step: "baseline", detail: "displays=\(settled.displayCount) key=\(settled.key)"))
    }

    /// Cancel pending callbacks on app exit or test cleanup.
    public func stop() {
        scheduler.cancelScheduled()
    }

    // MARK: - Screen event entry point

    /// Handle screen changes, including wake, unlock, and resolution events. Unchanged topology yields no action.
    public func screenParametersChanged() {
        stateLock.lock()
        let current = TopologyState(topologyProvider())
        // Invalidate the open prompt immediately on topology change, before debounce or stability sampling.
        let invalidate = current != settled && claimPromptInvalidationLocked()
        defer { if invalidate { emit(.topologyChanging) } }
        if phase == .restoring {
            eventDuringRestore = true
            if let active = activeRestore, current.key != active.key || current.isMirrored {
                // Cancel a running Restore when topology changes; preserve completed moves and evaluate the new topology after it stops.
                active.cancellation.cancel()
                log?.write(chainLine(step: "restore-cancel", result: "topology-changed",
                                     detail: "from=\(active.key) to=\(current.key) recheck-after"))
            } else {
                log?.write(chainLine(step: "ignored", detail: "restore-in-progress recheck-after"))
            }
            stateLock.unlock()
            return
        }
        // New events cancel pending work and restart the debounce timer.
        scheduler.cancelScheduled()
        phase = .debouncing
        // Remember transient disconnects so returning to the baseline before settle still counts as a topology change.
        if current != settled { sawDivergenceDuringDebounce = true }
        // Predict aftershocks at event arrival; all other events retain the ordinary 1.5-second delay.
        let asAftershock = !sawDivergenceDuringDebounce && aftershockCandidate(current: current) != nil
        debouncedAsAftershock = asAftershock
        log?.write(chainLine(step: "event", detail: "didChangeScreenParameters"))
        // Schedule under lock so an old short debounce cannot be queued after a newer event cancels it.
        scheduler.schedule(after: asAftershock
                               ? TriggerChainConstants.aftershockDebounceQuietPeriod
                               : TriggerChainConstants.debounceQuietPeriod) { [weak self] in
            self?.settleTopology()
        }
        stateLock.unlock()
    }

    /// With stateLock held, determine whether to emit this round's single topologyChanging outcome.
    private func claimPromptInvalidationLocked() -> Bool {
        guard !promptInvalidated else { return false }
        promptInvalidated = true
        return true
    }

    /// With stateLock held, check recent Auto Restore, unchanged topology, and remaining replay allowance.
    private func aftershockCandidate(current: TopologyState) -> AutoRestoreRecord? {
        guard let last = lastAutoRestore, last.key == current.key, !current.isMirrored,
              clock.now().timeIntervalSince(last.doneAt) <= TriggerChainConstants.aftershockWindow,
              last.reapplies < TriggerChainConstants.aftershockMaxReapplies else { return nil }
        return last
    }

    // MARK: - Debounce completion and topology comparison

    private func settleTopology() {
        stateLock.lock()
        guard phase == .debouncing else {
            stateLock.unlock()
            return
        }
        let current = TopologyState(topologyProvider())
        if debouncedAsAftershock {
            debouncedAsAftershock = false
            if current != settled || sawDivergenceDuringDebounce || aftershockCandidate(current: current) == nil {
                // If topology lag invalidates the aftershock prediction, wait the remaining ordinary debounce interval before evaluation.
                log?.write(chainLine(step: "debounce-extend", detail: "aftershock-prediction-missed"))
                scheduler.schedule(after: TriggerChainConstants.debounceQuietPeriod
                                       - TriggerChainConstants.aftershockDebounceQuietPeriod) { [weak self] in
                    self?.settleTopology()
                }
                stateLock.unlock()
                return
            }
        }
        let changed = current != settled || sawDivergenceDuringDebounce
        sawDivergenceDuringDebounce = false
        // Resume stability sampling when an unchanged event interrupts it, as often happens during multi-stage reconnection.
        let resuming = !changed && stabilizationPending
        log?.write(chainLine(step: "debounce-settle", result: changed ? "changed" : "unchanged",
                             detail: "displays=\(current.displayCount) key=\(current.key)"
                                 + (resuming ? " resume=stability" : "")))
        // If the topology source reflects a change only at settle, invalidate the old prompt now.
        let invalidate = changed && claimPromptInvalidationLocked()
        if changed {
            settled = current
            lastAutoRestore = nil
            beginStabilization(reapply: nil)
        } else if resuming {
            phase = .stabilizing
        } else if var last = aftershockCandidate(current: current) {
            // Replay the pinned preset when macOS rearranges windows after an unchanged-topology aftershock.
            last.reapplies += 1
            lastAutoRestore = last
            log?.write(chainLine(step: "aftershock-reapply", result: "scheduled",
                                 detail: "key=\(last.key) preset=\(last.presetID) "
                                     + "reapply=\(last.reapplies)/\(TriggerChainConstants.aftershockMaxReapplies)"))
            beginStabilization(reapply: last)
        } else {
            // Unchanged wake, unlock, or resolution events do nothing.
            phase = .idle
            stateLock.unlock()
            return
        }
        stateLock.unlock()
        if invalidate { emit(.topologyChanging) }
        sampleSpaceStability()
    }

    /// Begin stability sampling under stateLock. Seed replays with the previous trigger signature; one matching sample is enough, while differences restart the count.
    private func beginStabilization(reapply: AutoRestoreRecord?) {
        phase = .stabilizing
        stabilizationPending = true
        pendingReapply = reapply
        totalSamples = 0
        lastSpaceSignature = reapply?.stableSignature
        consecutiveSamples = lastSpaceSignature == nil ? 0 : 1
    }

    // MARK: - Space stability (two matching samples 500 ms apart)

    private func sampleSpaceStability() {
        stateLock.lock()
        guard phase == .stabilizing else {
            stateLock.unlock()
            return
        }
        let round = consecutiveSamples + 1
        totalSamples += 1
        let atCap = totalSamples >= TriggerChainConstants.spaceStableMaxSamples
        guard let signature = spaces?.spaceList() else {
            if atCap {
                // Stop sampling unavailable Space data at the bound and still evaluate this topology change.
                log?.write(chainLine(step: "space-stable", result: "give-up", round: round,
                                     detail: "space-list-unavailable"))
                giveUpStabilizationLocked(stableSignature: nil)
                return
            }
            consecutiveSamples = 0
            log?.write(chainLine(step: "space-stable", result: "unavailable", round: round, detail: "-"))
            stateLock.unlock()
            scheduleNextSpaceSample()
            return
        }
        // Include display geometry in stability checks so L1 never uses intermediate bounds during display rearrangement.
        let displaySignature = topologyProvider().displays
            .map { "\($0.uuid)#\(Int($0.frame.x)),\(Int($0.frame.y)),\(Int($0.frame.w))x\(Int($0.frame.h))" }
            .sorted()
            .joined(separator: ",")
        let stableSignature = signature + [displaySignature]
        let signatureText = signature.joined(separator: ",")
        let isFirstSample = (lastSpaceSignature == nil)
        let matchesPrevious = (lastSpaceSignature == stableSignature)
        let roundNow = matchesPrevious ? round : 1
        consecutiveSamples = roundNow
        lastSpaceSignature = stableSignature

        if matchesPrevious && roundNow >= 2 {
            log?.write(chainLine(step: "space-stable", result: "stable", round: roundNow,
                                 detail: "signature=\(signatureText)"))
            stabilizationPending = false
            let reapply = pendingReapply
            pendingReapply = nil
            if let reapply {
                let cancellation = claimRestoreLocked(key: reapply.key)
                stateLock.unlock()
                // Replay without overwriting Undo, repeating notifications, or recording another last-restored event.
                _ = runRestore(trigger: .auto, snapshot: reapply.snapshot, key: reapply.key,
                               presetID: reapply.presetID, cancellation: cancellation,
                               reapply: true, stableSignature: stableSignature)
                return
            }
            let decision = decideLocked()
            stateLock.unlock()
            execute(decision, stableSignature: stableSignature)
            return
        }
        if atCap {
            // When Spaces keep changing past the bound, stop sampling and evaluate the topology anyway.
            log?.write(chainLine(step: "space-stable", result: "give-up", round: roundNow,
                                 detail: "signature=\(signatureText) churning"))
            giveUpStabilizationLocked(stableSignature: stableSignature)
            return
        }
        let outcome = (matchesPrevious || isFirstSample) ? "sampled" : "changed"
        log?.write(chainLine(step: "space-stable", result: outcome, round: roundNow,
                             detail: "signature=\(signatureText)"))
        stateLock.unlock()
        scheduleNextSpaceSample()
    }

    /// Bounded stability fallback unlocks stateLock. A changed-topology round must still evaluate because its baseline already advanced; an unchanged replay round simply returns idle.
    private func giveUpStabilizationLocked(stableSignature: [String]?) {
        stabilizationPending = false
        guard pendingReapply == nil else {
            pendingReapply = nil
            phase = .idle
            stateLock.unlock()
            return
        }
        let decision = decideLocked()
        stateLock.unlock()
        execute(decision, stableSignature: stableSignature)
    }

    private func scheduleNextSpaceSample() {
        scheduler.schedule(after: TriggerChainConstants.spaceStableInterval) { [weak self] in
            self?.sampleSpaceStability()
        }
    }

    // MARK: - Decision table (spec §5.1)

    /// Under stateLock, compute settled topology, query presets, and claim the restoring phase if an Auto Preset exists.
    private func decideLocked() -> Decision {
        let observed = topologyProvider()
        let current = TopologyState(observed)
        settled = current
        phase = .idle
        promptInvalidated = false
        func match(_ result: String, _ detail: String = "") -> String {
            chainLine(step: "topology-match", result: result,
                      detail: "key=\(current.key) displays=\(current.displayCount)" + detail)
        }
        guard readiness() else {
            log?.write(match("not-ready"))
            return .outcome(.dismissPrompt)
        }
        guard !current.isMirrored else {
            log?.write(match("mirrored"))
            return .outcome(.dismissPrompt)
        }
        guard let topology = presets.topology(key: current.key), !topology.presets.isEmpty else {
            log?.write(match("no-preset"))
            return .outcome(.dismissPrompt)
        }
        guard let auto = topology.autoPreset else {
            log?.write(match("prompt", " presets=\(topology.presets.count)"))
            return .outcome(.promptNeeded(topology))
        }
        log?.write(match("auto", " presets=\(topology.presets.count) preset=\(auto.id)"))
        return .autoRestore(preset: auto, topology: topology, cancellation: claimRestoreLocked(key: current.key))
    }

    private func execute(_ decision: Decision, stableSignature: [String]?) {
        switch decision {
        case .outcome(let outcome):
            emit(outcome)
        case .autoRestore(let preset, let topology, let cancellation):
            guard let notice = runRestore(trigger: .auto, snapshot: preset.snapshot, key: topology.key,
                                          presetID: preset.id, cancellation: cancellation,
                                          reapply: false, stableSignature: stableSignature),
                  case .completed(let completion) = notice else { return }  // Nil means cancelled; reevaluation supplies the next outcome.
            emit(.autoRestored(AutoRestoredOutcome(
                topologyKey: topology.key, presetID: preset.id, presetName: preset.name,
                notice: completion, hasOtherPresets: topology.presets.count > 1)))
        }
    }

    // MARK: - One-shot best-effort Restore (spec §6.3)

    /// Claim the restoring phase and create its cancellation token while holding stateLock and after checking exclusivity.
    private func claimRestoreLocked(key: String) -> RestoreCancellation {
        phase = .restoring
        stabilizationPending = false
        pendingReapply = nil
        let cancellation = RestoreCancellation()
        activeRestore = (cancellation, key)
        return cancellation
    }

    /// Run one claimed Restore round and return counts plus degradation notes. Cancelled rounds return nil without recording or notifying. Replays preserve Undo and do not record another restoration.
    private func runRestore(trigger: RestoreTriggerKind, snapshot: Snapshot, key: String, presetID: String,
                            cancellation: RestoreCancellation, reapply: Bool,
                            stableSignature: [String]?) -> RestoreNotice? {
        log?.write(chainLine(step: "restore-start",
                             detail: "trigger=\(trigger.rawValue) key=\(key) preset=\(presetID)"
                                 + (reapply ? " reapply" : "")))
        // Invoke the engine outside stateLock so screen events can detect changes and cancel a long-running Restore.
        var report: RestoreReport?
        var failure: Error?
        do {
            report = try restorer.restore(snapshot: snapshot, preserveUndo: reapply, cancellation: cancellation)
        } catch { failure = error }
        let cancelled = report?.cancelled == true

        stateLock.lock()
        if trigger == .auto, report != nil, !cancelled {
            // Start the aftershock window at the latest completion, including replays, while retaining the bounded replay count.
            let reapplies = reapply ? (lastAutoRestore?.reapplies ?? TriggerChainConstants.aftershockMaxReapplies) : 0
            lastAutoRestore = AutoRestoreRecord(presetID: presetID, key: key, snapshot: snapshot,
                                                doneAt: clock.now(), reapplies: reapplies,
                                                stableSignature: stableSignature)
        } else {
            lastAutoRestore = nil
        }
        var degradedNames: [String] = []
        if let collector = degradeCollector {
            degradedNames = collector.drainDegradeLayers().map { RestoreNoticeLayers.name(forDegradeLayer: $0, localization: localization) }
        }
        phase = .idle
        activeRestore = nil
        let recheck = eventDuringRestore
        eventDuringRestore = false
        stateLock.unlock()

        defer {
            // A screen event during Restore reenters debounce and evaluation using this round's existing baseline.
            if recheck { screenParametersChanged() }
        }
        if let report, cancelled {
            log?.write(chainLine(step: "restore-cancelled",
                                 detail: "trigger=\(trigger.rawValue) key=\(key) ok=\(report.okCount) "
                                     + "skip=\(report.skipCount) fail=\(report.failCount)"))
            return nil
        }
        if let report {
            if !reapply {
                do {
                    try presets.recordRestored(presetID: presetID, topologyKey: key)
                } catch {
                    log?.write(chainLine(step: "record-restored", result: "fail", detail: "error=\(error)"))
                }
            }
            log?.write(chainLine(step: "restore-done",
                                 detail: "trigger=\(trigger.rawValue) ok=\(report.okCount) skip=\(report.skipCount) fail=\(report.failCount)"))
            return .completed(RestoreCompletionNotice(
                trigger: trigger, okCount: report.okCount, skipCount: report.skipCount,
                failCount: report.failCount, degradedLayerNames: degradedNames, failureDetail: nil,
                fullscreenOnOtherDisplayCount: report.fullscreenOnOtherDisplayCount))
        }
        let error = failure ?? RestoreEngineError.noActiveDisplay
        let diagnostic = String(describing: error)
        let why = (error as? RestoreEngineError)?.message(localization: localization) ?? diagnostic
        log?.write(chainLine(step: "restore-failed", detail: "trigger=\(trigger.rawValue) error=\(diagnostic)"))
        return .completed(RestoreCompletionNotice(
            trigger: trigger, okCount: 0, skipCount: 0, failCount: 0,
            degradedLayerNames: degradedNames, failureDetail: why))
    }

    // MARK: - Manual Restore from prompt, menu, or Main Window

    /// Restore a preset only on the current topology. Reject Not Ready, changed topology, mirroring, missing presets, or a busy pipeline. Record successful restoration and deliver completion through onNotice.
    @discardableResult
    public func restorePreset(id: String, topologyKey: String) -> RestoreNotice? {
        guard case .success(let claim) = claimManual(presetID: id, topologyKey: topologyKey) else { return nil }
        return runManual(claim)
    }

    /// Async manual Restore validates and claims on the caller's thread, then uses restoreEnqueue. Nil means accepted; return a rejection reason for the caller to present.
    @discardableResult
    public func restorePresetAsync(id: String, topologyKey: String) -> ManualRestoreRejection? {
        switch claimManual(presetID: id, topologyKey: topologyKey) {
        case .failure(let rejection):
            return rejection
        case .success(let claim):
            restoreEnqueue { [weak self] in _ = self?.runManual(claim) }
            return nil
        }
    }

    private struct ManualClaim {
        let preset: Preset
        let key: String
        let cancellation: RestoreCancellation
    }

    /// Shared manual admission: readiness, current topology, preset lookup, and busy guard with diagnostics. Success claims the restoring phase.
    private func claimManual(presetID: String, topologyKey expected: String) -> Result<ManualClaim, ManualRestoreRejection> {
        guard readiness() else {
            log?.write(chainLine(step: "topology-match", result: "not-ready", detail: "trigger=manual"))
            return .failure(.notReady)
        }
        let current = TopologyState(topologyProvider())
        stateLock.lock()
        defer { stateLock.unlock() }
        guard phase != .restoring else {
            log?.write(chainLine(step: "ignored", detail: "restore-in-progress trigger=manual"))
            return .failure(.restoreInProgress)
        }
        func reject(_ result: String, _ rejection: ManualRestoreRejection) -> Result<ManualClaim, ManualRestoreRejection> {
            log?.write(chainLine(step: "topology-match", result: result, detail: "key=\(current.key) trigger=manual"))
            return .failure(rejection)
        }
        guard expected == current.key else { return reject("topology-mismatch", .topologyChanged) }
        guard !current.isMirrored else { return reject("mirrored", .mirrored) }
        guard let preset = presets.topology(key: current.key)?.presets.first(where: { $0.id == presetID }) else {
            return reject("no-preset", .presetMissing)
        }
        log?.write(chainLine(step: "topology-match", result: "manual",
                             detail: "key=\(current.key) preset=\(preset.id) trigger=manual"))
        // Manual Restore preempts debounce/stability sampling; reevaluate afterward. Old scheduled callbacks become invalid because their phase no longer matches.
        if phase == .debouncing || phase == .stabilizing { eventDuringRestore = true }
        return .success(ManualClaim(preset: preset, key: current.key,
                                    cancellation: claimRestoreLocked(key: current.key)))
    }

    private func runManual(_ claim: ManualClaim) -> RestoreNotice? {
        guard let notice = runRestore(trigger: .manual, snapshot: claim.preset.snapshot, key: claim.key,
                                      presetID: claim.preset.id, cancellation: claim.cancellation,
                                      reapply: false, stableSignature: nil) else { return nil }
        deliver(notice)
        return notice
    }

    // MARK: - Outcome delivery and diagnostics

    /// Deliver a manual completion notification and record a notify diagnostic.
    private func deliver(_ notice: RestoreNotice) {
        log?.write(chainLine(step: "notify", kind: notice.kind, detail: notice.title(localization: Localization(language: .english))))
        onNotice(notice)
    }

    /// Deliver a decision through the UI seam and record the final outcome diagnostic.
    private func emit(_ outcome: TriggerOutcome) {
        log?.write(chainLine(step: "outcome", result: outcome.kind))
        onOutcome(outcome)
    }

    /// Structured trigger record with at= supplied by the injected clock.
    private func chainLine(step: String, result: String? = nil, round: Int? = nil,
                           kind: String? = nil, detail: String? = nil) -> String {
        var line = "[trigger] step=\(step) at=\(Self.stampFormatter.string(from: clock.now()))"
        if let result { line += " result=\(result)" }
        if let round { line += " round=\(round)" }
        if let kind { line += " kind=\(kind)" }
        if let detail { line += " detail=\(detail)" }
        return line
    }
}
