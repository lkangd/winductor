import Localization
@testable import Core
@testable import RestoreEngine  // Construct internal RestoreReport memberwise fixtures.
import CoreGraphics
import Foundation
import SnapshotEngine
import XCTest

// TriggerChain tests observe public outcomes, restored snapshots, timestamped diagnostic steps, and persisted last-restored state using injected topology/scheduling and a real temporary PresetStore.

// MARK: - Injected test adapters

/// Virtual clock for deterministic trigger timestamps.
final class FakeTriggerClock: TriggerClockProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    init(start: Date) { _now = start }
    var current: Date {
        get { lock.lock(); defer { lock.unlock() }; return _now }
        set { lock.lock(); _now = newValue; lock.unlock() }
    }
    func set(_ date: Date) { current = date }
    func now() -> Date { current }
}

/// Virtual scheduler controls debounce resets and stability samples.
final class FakeTriggerScheduler: TriggerChainScheduling, @unchecked Sendable {
    final class Item {
        let fireAt: Date
        let block: @Sendable () -> Void
        init(fireAt: Date, block: @escaping @Sendable () -> Void) {
            self.fireAt = fireAt
            self.block = block
        }
    }
    private let lock = NSLock()
    private let clock: FakeTriggerClock
    private var items: [Item] = []
    init(clock: FakeTriggerClock) { self.clock = clock }

    func schedule(after: TimeInterval, _ fire: @escaping @Sendable () -> Void) {
        lock.lock(); defer { lock.unlock() }
        items.append(Item(fireAt: clock.now().addingTimeInterval(after), block: fire))
    }

    func cancelScheduled() {
        lock.lock(); defer { lock.unlock() }
        items.removeAll()
    }

    var pendingCount: Int {
        lock.lock(); defer { lock.unlock() }
        return items.count
    }

    /// Advance to the next scheduled time and invoke it; report whether a callback ran.
    @discardableResult
    func step() -> Bool {
        lock.lock()
        guard let first = items.min(by: { $0.fireAt < $1.fireAt }) else {
            lock.unlock()
            return false
        }
        items.removeAll { $0 === first }
        lock.unlock()
        clock.set(first.fireAt)
        first.block()
        return true
    }

    /// Step until idle with a bound against accidental infinite loops.
    func runUntilIdle(maxSteps: Int = 64) {
        for _ in 0..<maxSteps where !step() { break }
    }
}

/// Queued Space samples repeat the last value when exhausted; nil models unavailable data.
final class FakeSpaceLists: SpaceListProviding, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [[String]?]
    private var last: [String]?
    init(queue: [[String]?]) { self.queue = queue }
    func spaceList() -> [String]? {
        lock.lock(); defer { lock.unlock() }
        guard !queue.isEmpty else { return last }
        last = queue.removeFirst()
        return last
    }
}

/// Restorer fake records snapshots and exposes reports, errors, effects, and cancellation tokens.
final class FakeSnapshotRestorer: SnapshotRestoring, @unchecked Sendable {
    private let lock = NSLock()
    private var _snapshots: [Snapshot] = []
    private var _preserveUndoFlags: [Bool] = []
    var report: RestoreReport
    var error: Error?
    /// Hook during Restore to simulate topology changes or degradation records.
    var onRestore: ((RestoreCancellation?) -> Void)?
    init(report: RestoreReport) { self.report = report }
    var snapshots: [Snapshot] { lock.lock(); defer { lock.unlock() }; return _snapshots }
    var preserveUndoFlags: [Bool] { lock.lock(); defer { lock.unlock() }; return _preserveUndoFlags }

    func restore(snapshot: Snapshot) throws -> RestoreReport {
        try restore(snapshot: snapshot, preserveUndo: false, cancellation: nil)
    }
    func restore(snapshot: Snapshot, preserveUndo: Bool, cancellation: RestoreCancellation?) throws -> RestoreReport {
        lock.lock()
        _snapshots.append(snapshot)
        _preserveUndoFlags.append(preserveUndo)
        let hook = onRestore
        lock.unlock()
        hook?(cancellation)
        if let error { throw error }
        var result = report
        // Match the engine: a cancelled token marks the returned report cancelled.
        if cancellation?.isCancelled == true { result.cancelled = true }
        return result
    }
}

/// Thread-safe notification/outcome recorder.
final class Recorder<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var _items: [T] = []
    var items: [T] { lock.lock(); defer { lock.unlock() }; return _items }
    func append(_ item: T) { lock.lock(); _items.append(item); lock.unlock() }
}

/// Mutable topology source for connection, arrangement, and mirroring events.
final class TopologyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _screens: [TopologyScreen]
    init(_ screens: [TopologyScreen]) { _screens = screens }
    var observed: ObservedTopology {
        lock.lock(); defer { lock.unlock() }
        return ObservedTopology(screens: _screens)
    }
    func set(_ screens: [TopologyScreen]) { lock.lock(); _screens = screens; lock.unlock() }
}

/// Mutable readiness flag.
final class FlagBox: @unchecked Sendable {
    private let lock = NSLock()
    private var _value: Bool
    init(_ value: Bool) { _value = value }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return _value }
        set { lock.lock(); _value = newValue; lock.unlock() }
    }
}

// MARK: - Scenario construction

/// A, B, C are horizontally adjacent; adjacency determines topology identity.
private func screen(_ uuid: String, x: CGFloat, width: CGFloat = 1000, pixelWidth: Int = 2000,
                    rotation: Int = 0, mirrored: Bool = false) -> TopologyScreen {
    TopologyScreen(uuid: uuid, name: uuid, frame: CGRect(x: x, y: 0, width: width, height: 1000),
                   pixelWidth: pixelWidth, pixelHeight: 2000, rotation: rotation, isMirrored: mirrored)
}
private let screenA = screen("A-uuid", x: 0)
private let screenB = screen("B-uuid", x: 1000)
private let screenC = screen("C-uuid", x: 2000)

private func makeSnapshot(_ tag: String, topology uuids: [String]) -> Snapshot {
    Snapshot(
        capturedAt: Date(timeIntervalSince1970: 0),
        topology: uuids.map { World.topologyEntry(uuid: $0, name: $0, orientation: 0, x: 0, y: 0, w: 1000, h: 1000) },
        spaces: [],
        windows: [SnapshotWindow(bundleID: tag, title: tag, siblingIndex: 0, displayUUID: uuids[0],
                                 spaceIndex: 1, x: 0, y: 0, w: 0.5, h: 0.5, minimized: false)])
}

private func report(ok: Int = 0, skip: Int = 0, fail: Int = 0) -> RestoreReport {
    RestoreReport(okCount: ok, skipCount: skip, failCount: fail,
                  matchedCount: ok, untouchedLiveCount: 0, undoSnapshotURL: nil)
}

/// Extract trigger step= values.
private func triggerSteps(_ lines: [String]) -> [String] {
    lines.filter { $0.contains("[trigger]") }.compactMap { line in
        line.split(separator: " ").first(where: { $0.hasPrefix("step=") }).map { String($0.dropFirst(5)) }
    }
}

/// Extract trigger result= values.
private func triggerResults(_ lines: [String]) -> [String] {
    lines.filter { $0.contains("[trigger]") }.compactMap { line in
        line.split(separator: " ").first(where: { $0.hasPrefix("result=") }).map { String($0.dropFirst(7)) }
    }
}

private let chainTimestampFormatter: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
}()

/// Extract trigger at= timestamps.
private func triggerTimestamps(_ lines: [String]) -> [Date] {
    lines.filter { $0.contains("[trigger]") }.compactMap { line in
        line.split(separator: " ").first(where: { $0.hasPrefix("at=") })
            .flatMap { chainTimestampFormatter.date(from: String($0.dropFirst(3))) }
    }
}

/// Fixture with a real temporary PresetStore and injected adapters. Construction captures the starting topology baseline.
private final class Rig {
    let clock = FakeTriggerClock(start: Date(timeIntervalSince1970: 1_000_000))
    let scheduler: FakeTriggerScheduler
    let spy = LogSpy()
    let restorer = FakeSnapshotRestorer(report: report(ok: 2, skip: 1, fail: 0))
    let notices = Recorder<RestoreNotice>()
    let outcomes = Recorder<TriggerOutcome>()
    let topology: TopologyBox
    let ready = FlagBox(true)
    let store: PresetStore
    var spaces: FakeSpaceLists
    private(set) var chain: TriggerChain!

    init(start: [TopologyScreen], dir: URL, spaces: FakeSpaceLists = FakeSpaceLists(queue: [["s"]])) {
        scheduler = FakeTriggerScheduler(clock: clock)
        topology = TopologyBox(start)
        store = PresetStore(directory: dir)
        self.spaces = spaces
    }

    /// Build the chain after saving presets so initialization sees the intended baseline.
    @discardableResult
    func makeChain(restoreEnqueue: ((@escaping @Sendable () -> Void) -> Void)? = nil,
                   localization: Localization = Localization(language: .simplifiedChinese)) -> TriggerChain {
        let topology = self.topology, ready = self.ready, notices = self.notices, outcomes = self.outcomes
        chain = TriggerChain(
            presets: store, restorer: restorer, spaces: spaces,
            topologyProvider: { topology.observed },
            readiness: { ready.value },
            clock: clock, scheduler: scheduler, log: spy, degradeCollector: nil,
            restoreEnqueue: restoreEnqueue ?? { $0() },
            onNotice: { notices.append($0) },
            onOutcome: { outcomes.append($0) }, localization: localization)
        return chain
    }

    /// Save a preset for the supplied displays; nil auto uses the store's default policy.
    @discardableResult
    func addPreset(_ name: String, on screens: [TopologyScreen], auto: Bool? = nil) throws -> Preset {
        let observed = ObservedTopology(screens: screens)
        let preset = try store.addPreset(name: name, snapshot: makeSnapshot(name, topology: screens.map(\.uuid)),
                                         topology: observed)
        if let auto { try store.setAuto(auto, presetID: preset.id, topologyKey: observed.identity.key) }
        return preset
    }

    /// Change displays, emit one event, and drain scheduled work.
    func change(to screens: [TopologyScreen]) {
        topology.set(screens)
        chain.screenParametersChanged()
        scheduler.runUntilIdle()
    }

    func key(_ screens: [TopologyScreen]) -> String { ObservedTopology(screens: screens).identity.key }

    /// Final decisions excluding each round's initial topologyChanging event.
    var judgements: [TriggerOutcome] { outcomes.items.filter { $0 != .topologyChanging } }
}

// MARK: - Decision table (spec §5.1)

final class TriggerChainTests: XCTestCase {
    private func rig(start: [TopologyScreen], spaces: FakeSpaceLists = FakeSpaceLists(queue: [["s"]])) throws -> Rig {
        Rig(start: start, dir: try makeTempDir(), spaces: spaces)
    }

    /// Auto Preset: topology change → debounce → stable Spaces → Restore → record last-restored → notice.
    func testAutoPresetRestoresDirectlyWithProvableTimestampChain() throws {
        let rig = try rig(start: [screenA])
        let preset = try rig.addPreset("工作", on: [screenA, screenB])  // The first preset defaults to automatic.
        rig.makeChain()

        rig.change(to: [screenA, screenB])

        XCTAssertEqual(rig.restorer.snapshots.map { $0.windows.first?.bundleID }, ["工作"], "Restore this topology's Auto Preset")
        XCTAssertEqual(rig.restorer.preserveUndoFlags, [false])
        let steps = triggerSteps(rig.spy.all)
        // The first outcome invalidates the old prompt; the final outcome carries the decision.
        XCTAssertEqual(steps, ["baseline", "event", "outcome", "debounce-settle", "space-stable", "space-stable",
                               "topology-match", "restore-start", "restore-done", "outcome"])
        let stamps = triggerTimestamps(rig.spy.all)
        XCTAssertEqual(stamps.count, steps.count)
        XCTAssertEqual(stamps[2].timeIntervalSince(stamps[1]), 0, accuracy: 0.001, "Invalidate old prompts before debounce")
        XCTAssertEqual(stamps[3].timeIntervalSince(stamps[1]), 1.5, accuracy: 0.001, "Debounce for 1.5 seconds")
        XCTAssertEqual(stamps[5].timeIntervalSince(stamps[4]), 0.5, accuracy: 0.001, "Sample stable Spaces 500 ms apart")
        XCTAssertEqual(rig.store.topology(key: rig.key([screenA, screenB]))?.lastRestoredPresetID, preset.id,
                       "Record the successfully restored preset")
        XCTAssertEqual(rig.judgements, [.autoRestored(AutoRestoredOutcome(
            topologyKey: rig.key([screenA, screenB]), presetID: preset.id, presetName: "工作",
            notice: RestoreCompletionNotice(trigger: .auto, okCount: 2, skipCount: 1, failCount: 0,
                                            degradedLayerNames: [], failureDetail: nil),
            hasOtherPresets: false))])
        XCTAssertTrue(rig.notices.items.isEmpty, "Auto Restore notices use onOutcome, not system notifications")
        XCTAssertEqual(rig.scheduler.pendingCount, 0)
    }

    /// Presets without Auto Restore request a prompt without restoring.
    func testPresetsWithoutAutoRequestPrompt() throws {
        let rig = try rig(start: [screenA])
        let first = try rig.addPreset("工作", on: [screenA, screenB], auto: false)
        try rig.addPreset("演示", on: [screenA, screenB])
        rig.makeChain()

        rig.change(to: [screenA, screenB])

        XCTAssertTrue(rig.restorer.snapshots.isEmpty, "No Auto Preset means no automatic Restore")
        let topology = try XCTUnwrap(rig.store.topology(key: rig.key([screenA, screenB])))
        XCTAssertEqual(rig.judgements, [.promptNeeded(topology)])
        XCTAssertEqual(topology.presets.map(\.id).first, first.id)
        XCTAssertEqual(triggerResults(rig.spy.all).suffix(2), ["prompt", "prompt"], "topology-match=prompt → outcome=prompt")
    }

    /// No presets means no actions and dismissal of any existing prompt.
    func testNoPresetIsZeroActionAndDismissesPrompt() throws {
        let rig = try rig(start: [screenA])
        try rig.addPreset("单屏", on: [screenA])  // Presets belonging to other topologies do not count.
        rig.makeChain()

        rig.change(to: [screenA, screenB])

        XCTAssertTrue(rig.restorer.snapshots.isEmpty)
        XCTAssertEqual(rig.judgements, [.dismissPrompt])
        XCTAssertEqual(triggerSteps(rig.spy.all).filter { $0 == "restore-start" }.count, 0)
        XCTAssertTrue(rig.spy.all.contains { $0.contains("step=topology-match") && $0.contains("result=no-preset") })
    }

    /// Mirroring suppresses Restore and prompts even with an Auto Preset.
    func testMirroredTopologyIsZeroAction() throws {
        let rig = try rig(start: [screenA])
        let mirroredB = screen("B-uuid", x: 1000, mirrored: true)
        // Save under the equivalent non-mirrored topology because mirroring disables saving.
        try rig.addPreset("工作", on: [screenA, screenB])
        rig.makeChain()

        rig.change(to: [screenA, mirroredB])

        XCTAssertTrue(rig.restorer.snapshots.isEmpty, "Mirroring suppresses Auto Restore")
        XCTAssertEqual(rig.judgements, [.dismissPrompt], "Mirroring dismisses rather than opens prompts")
        XCTAssertTrue(rig.spy.all.contains { $0.contains("result=mirrored") })
    }

    /// Not Ready suppresses Auto Restore.
    func testNotReadyIsZeroAction() throws {
        let rig = try rig(start: [screenA])
        try rig.addPreset("工作", on: [screenA, screenB])
        rig.ready.value = false
        rig.makeChain()

        rig.change(to: [screenA, screenB])

        XCTAssertTrue(rig.restorer.snapshots.isEmpty)
        XCTAssertEqual(rig.judgements, [.dismissPrompt])
        XCTAssertTrue(rig.spy.all.contains { $0.contains("result=not-ready") })
    }

    /// A reduced display set still evaluates and restores its Auto Preset.
    func testUnplugToSingleScreenWithAutoPresetRestores() throws {
        let rig = try rig(start: [screenA, screenB, screenC])
        try rig.addPreset("三屏", on: [screenA, screenB, screenC])
        let single = try rig.addPreset("笔记本", on: [screenA])
        rig.makeChain()

        rig.change(to: [screenA])

        XCTAssertEqual(rig.restorer.snapshots.map { $0.windows.first?.bundleID }, ["笔记本"])
        XCTAssertEqual(rig.store.topology(key: rig.key([screenA]))?.lastRestoredPresetID, single.id)
    }

    /// Moving the right display left creates a different topology and triggers evaluation.
    func testRearrangementIsATopologyChange() throws {
        let rig = try rig(start: [screenA, screenB])
        let bLeft = screen("B-uuid", x: -1000)
        try rig.addPreset("右侧", on: [screenA, screenB])
        try rig.addPreset("左侧", on: [screenA, bLeft])
        rig.makeChain()

        rig.change(to: [screenA, bLeft])

        XCTAssertEqual(rig.restorer.snapshots.map { $0.windows.first?.bundleID }, ["左侧"])
    }

    // MARK: - Unchanged events and startup do nothing

    /// Wake/unlock and resolution changes leave topology unchanged and perform no actions.
    func testWakeLockAndResolutionChangeAreZeroAction() throws {
        let rig = try rig(start: [screenA, screenB])
        try rig.addPreset("工作", on: [screenA, screenB])
        rig.makeChain()

        rig.change(to: [screenA, screenB])                                    // Wake or unlock without topology change.
        rig.change(to: [screen("A-uuid", x: 0, pixelWidth: 3840), screenB])   // Resolution changes between 4K and 1440p.

        XCTAssertTrue(rig.restorer.snapshots.isEmpty, "Unchanged topology does not restore")
        XCTAssertTrue(rig.outcomes.items.isEmpty, "Unchanged topology does not alter prompts")
        XCTAssertEqual(triggerSteps(rig.spy.all),
                       ["baseline", "event", "debounce-settle", "event", "debounce-settle"],
                       "Stop at debounce-settle")
        XCTAssertEqual(triggerResults(rig.spy.all), ["unchanged", "unchanged"])
        XCTAssertEqual(rig.scheduler.pendingCount, 0)
    }

    /// Construction never restores or prompts, even when the startup topology has an Auto Preset.
    func testLaunchDoesNotJudge() throws {
        let rig = try rig(start: [screenA, screenB])
        try rig.addPreset("工作", on: [screenA, screenB])

        rig.makeChain()

        XCTAssertTrue(rig.restorer.snapshots.isEmpty)
        XCTAssertTrue(rig.outcomes.items.isEmpty)
        XCTAssertEqual(rig.scheduler.pendingCount, 0, "Construction schedules no evaluation")
        XCTAssertEqual(triggerSteps(rig.spy.all), ["baseline"])
    }

    /// A disconnect/reconnect within debounce still evaluates even if settle returns to the baseline.
    func testFastReplugWithinDebounceIsJudged() throws {
        let rig = try rig(start: [screenA, screenB])
        try rig.addPreset("工作", on: [screenA, screenB])
        rig.makeChain()

        rig.topology.set([screenA])
        rig.chain.screenParametersChanged()
        rig.change(to: [screenA, screenB])

        XCTAssertEqual(rig.restorer.snapshots.count, 1, "Do not lose transient topology changes")
        XCTAssertEqual(triggerResults(rig.spy.all.filter { $0.contains("step=debounce-settle") }), ["changed"])
    }

    // MARK: - Changed topology cancels and reevaluates an active Restore

    func testTopologyChangeDuringRestoreCancelsRoundAndRejudges() throws {
        let rig = try rig(start: [screenA])
        let two = try rig.addPreset("双屏", on: [screenA, screenB])
        let three = try rig.addPreset("三屏", on: [screenA, screenB, screenC])
        rig.makeChain()
        let tokens = Recorder<RestoreCancellation?>()
        let fired = FlagBox(false)
        rig.restorer.onRestore = { [rig] token in
            tokens.append(token)
            guard !fired.value else { return }
            fired.value = true
            rig.topology.set([screenA, screenB, screenC])  // Connect a third display during Restore.
            rig.chain.screenParametersChanged()
        }

        rig.change(to: [screenA, screenB])

        XCTAssertEqual(tokens.items.first??.isCancelled, true, "Cancel active Restore when topology changes")
        let steps = triggerSteps(rig.spy.all)
        XCTAssertTrue(steps.contains("restore-cancel"), "Log cancellation request")
        XCTAssertTrue(steps.contains("restore-cancelled"), "Log cancelled completion")
        XCTAssertEqual(rig.restorer.snapshots.map { $0.windows.first?.bundleID }, ["双屏", "三屏"],
                       "Reevaluate and restore the new topology's Auto Preset")
        XCTAssertNil(rig.store.topology(key: rig.key([screenA, screenB]))?.lastRestoredPresetID,
                     "Cancelled rounds do not update last-restored")
        XCTAssertEqual(rig.store.topology(key: rig.key([screenA, screenB, screenC]))?.lastRestoredPresetID, three.id)
        XCTAssertEqual(rig.outcomes.items.compactMap {
            if case .autoRestored(let r) = $0 { return r.presetID } else { return nil }
        }, [three.id], "Cancelled rounds produce no notice")
        _ = two
    }

    /// An unchanged event during Restore does not cancel; reevaluate after completion.
    func testUnchangedTopologyEventDuringRestoreDoesNotCancel() throws {
        let rig = try rig(start: [screenA])
        try rig.addPreset("双屏", on: [screenA, screenB])
        rig.makeChain()
        let tokens = Recorder<RestoreCancellation?>()
        rig.restorer.onRestore = { [rig] token in
            tokens.append(token)
            if tokens.items.count == 1 { rig.chain.screenParametersChanged() }
        }

        rig.change(to: [screenA, screenB])

        XCTAssertEqual(tokens.items.first??.isCancelled, false)
        XCTAssertTrue(triggerSteps(rig.spy.all).contains("ignored"))
        XCTAssertFalse(triggerSteps(rig.spy.all).contains("restore-cancel"))
    }

    // MARK: - Immediately invalidate old prompts on topology change

    /// Emit topologyChanging once before debounce/stability, preventing stale prompt clicks.
    func testTopologyChangeEventInvalidatesPromptBeforeDebounce() throws {
        let rig = try rig(start: [screenA, screenB])
        try rig.addPreset("单屏", on: [screenA], auto: false)
        rig.makeChain()

        rig.topology.set([screenA])
        rig.chain.screenParametersChanged()
        XCTAssertEqual(rig.outcomes.items, [.topologyChanging], "Invalidate immediately at event arrival")

        rig.chain.screenParametersChanged()  // A second event in the same round must not repeat invalidation.
        rig.scheduler.runUntilIdle()

        let topology = try XCTUnwrap(rig.store.topology(key: rig.key([screenA])))
        XCTAssertEqual(rig.outcomes.items, [.topologyChanging, .promptNeeded(topology)])
    }

    /// If topology changes become visible only at settle, emit topologyChanging before the final decision.
    func testLateTopologyChangeInvalidatesPromptAtSettle() throws {
        let rig = try rig(start: [screenA, screenB])
        rig.makeChain()

        rig.chain.screenParametersChanged()
        XCTAssertTrue(rig.outcomes.items.isEmpty)
        rig.topology.set([screenA])
        rig.scheduler.runUntilIdle()

        XCTAssertEqual(rig.outcomes.items, [.topologyChanging, .dismissPrompt])
    }

    // MARK: - Space stability

    func testSpaceInstabilityRestartsConsecutiveRounds() throws {
        let rig = try rig(start: [screenA], spaces: FakeSpaceLists(queue: [["A#1#0"], ["A#2#0"], ["A#2#0"]]))
        try rig.addPreset("工作", on: [screenA, screenB])
        rig.makeChain()

        rig.change(to: [screenA, screenB])

        XCTAssertEqual(rig.restorer.snapshots.count, 1)
        XCTAssertEqual(triggerResults(rig.spy.all.filter { $0.contains("step=space-stable") }),
                       ["sampled", "changed", "stable"])
    }

    /// Unavailable Space data reaches the sampling bound and still evaluates the changed topology.
    func testStabilityGiveUpOnUnavailableSpacesStillJudges() throws {
        let rig = try rig(start: [screenA], spaces: FakeSpaceLists(queue: [nil]))
        try rig.addPreset("工作", on: [screenA, screenB], auto: false)
        rig.makeChain()

        rig.change(to: [screenA, screenB])

        let topology = try XCTUnwrap(rig.store.topology(key: rig.key([screenA, screenB])))
        XCTAssertEqual(rig.outcomes.items.last, .promptNeeded(topology), "Evaluate current topology after sampling is exhausted")
        XCTAssertTrue(rig.spy.all.contains { $0.contains("step=space-stable") && $0.contains("result=give-up") })
        XCTAssertEqual(rig.scheduler.pendingCount, 0)
    }

    /// Continuously changing Spaces also reach the bound; absent presets dismiss the stale prompt.
    func testStabilityGiveUpOnChurnStillJudges() throws {
        let churn = (0..<TriggerChainConstants.spaceStableMaxSamples).map { ["s\($0)"] as [String]? }
        let rig = try rig(start: [screenA, screenB], spaces: FakeSpaceLists(queue: churn))
        try rig.addPreset("工作", on: [screenA, screenB])
        rig.makeChain()

        rig.change(to: [screenA])

        XCTAssertEqual(rig.outcomes.items.last, .dismissPrompt)
        XCTAssertTrue(rig.spy.all.contains { $0.contains("result=give-up") && $0.contains("churning") })
        XCTAssertTrue(rig.restorer.snapshots.isEmpty)
    }

    /// An unchanged event during stability sampling resumes sampling after debounce instead of discarding the change.
    func testEventDuringStabilizingResumesStability() throws {
        let rig = try rig(start: [screenA])
        try rig.addPreset("工作", on: [screenA, screenB])
        rig.makeChain()

        rig.topology.set([screenA, screenB])
        rig.chain.screenParametersChanged()
        rig.scheduler.step()                 // Debounce settles the change and samples stability round one.
        rig.chain.screenParametersChanged()  // Second-stage screen event.
        rig.scheduler.runUntilIdle()

        XCTAssertEqual(rig.restorer.snapshots.count, 1)
        XCTAssertEqual(triggerSteps(rig.spy.all),
                       ["baseline", "event", "outcome", "debounce-settle", "space-stable", "event", "debounce-settle",
                        "space-stable", "topology-match", "restore-start", "restore-done", "outcome"])
        XCTAssertTrue(rig.spy.all.filter { $0.contains("step=debounce-settle") }[1].contains("resume=stability"))
    }

    // MARK: - Counts, degradation, and failures

    func testAutoRestoreFailureReportsFailureAndDoesNotRecord() throws {
        let rig = try rig(start: [screenA])
        try rig.addPreset("工作", on: [screenA, screenB])
        rig.restorer.error = RestoreEngineError.undoSnapshotWriteFailed("disk-full")
        rig.makeChain()

        rig.change(to: [screenA, screenB])

        guard case .autoRestored(let restored)? = rig.judgements.first else {
            return XCTFail("Expected Auto Restore outcome including failure")
        }
        XCTAssertEqual(restored.notice.title(localization: Localization(language: .simplifiedChinese)), "恢复失败")
        XCTAssertEqual(restored.notice.body(localization: Localization(language: .simplifiedChinese)), "恢复失败：无法保存回滚快照，未移动任何窗口。详情：disk-full")
        XCTAssertNil(rig.store.topology(key: rig.key([screenA, screenB]))?.lastRestoredPresetID)
        XCTAssertTrue(triggerSteps(rig.spy.all).contains("restore-failed"))
        XCTAssertEqual(rig.scheduler.pendingCount, 0)
    }

    func testDegradeAnnotationAndOtherPresetsFlag() throws {
        let rig = try rig(start: [screenA])
        try rig.addPreset("工作", on: [screenA, screenB])
        try rig.addPreset("演示", on: [screenA, screenB])
        let collector = DegradeCollectingLog(inner: rig.spy)
        rig.restorer.onRestore = { _ in collector.write("[degrade] layer=L2 reason=probe-miss detail=forced") }
        let topology = rig.topology, outcomes = rig.outcomes
        let chain = TriggerChain(presets: rig.store, restorer: rig.restorer, spaces: rig.spaces,
                                 topologyProvider: { topology.observed }, clock: rig.clock, scheduler: rig.scheduler,
                                 log: collector, degradeCollector: collector, onOutcome: { outcomes.append($0) }, localization: Localization(language: .simplifiedChinese))

        topology.set([screenA, screenB])
        chain.screenParametersChanged()
        rig.scheduler.runUntilIdle()

        guard case .autoRestored(let restored)? = outcomes.items.last else { return XCTFail("\(outcomes.items)") }
        XCTAssertEqual(restored.notice.degradedLayerNames, ["桌面归属"])
        XCTAssertTrue(restored.hasOtherPresets, "Offer alternate presets when the topology has others")
    }

    /// Fullscreen apps on other displays add guidance to exit fullscreen and restore again.
    func testFullscreenOnOtherDisplayAddsActionableNote() throws {
        let rig = try rig(start: [screenA])
        try rig.addPreset("工作", on: [screenA, screenB])
        var withElsewhere = report(ok: 3, skip: 2)
        withElsewhere.fullscreenOnOtherDisplayCount = 2
        rig.restorer.report = withElsewhere
        let collector = DegradeCollectingLog(inner: rig.spy)
        rig.restorer.onRestore = { _ in collector.write("[degrade] layer=L2 reason=probe-miss detail=forced") }
        let topology = rig.topology, outcomes = rig.outcomes
        let chain = TriggerChain(presets: rig.store, restorer: rig.restorer, spaces: rig.spaces,
                                 topologyProvider: { topology.observed }, clock: rig.clock, scheduler: rig.scheduler,
                                 log: collector, degradeCollector: collector, onOutcome: { outcomes.append($0) }, localization: Localization(language: .simplifiedChinese))

        topology.set([screenA, screenB])
        chain.screenParametersChanged()
        rig.scheduler.runUntilIdle()

        guard case .autoRestored(let restored)? = outcomes.items.last else { return XCTFail("\(outcomes.items)") }
        XCTAssertEqual(restored.notice.degradeNote(localization: Localization(language: .simplifiedChinese)),
                       "本次无法使用的功能：桌面归属（已恢复位置和大小）；2 个全屏应用在其他屏幕上，退出全屏后可再次恢复")
        XCTAssertEqual(restored.notice.body(localization: Localization(language: .simplifiedChinese)), "恢复完成：3 窗口归位、2 跳过、0 失败；"
            + "本次无法使用的功能：桌面归属（已恢复位置和大小）；2 个全屏应用在其他屏幕上，退出全屏后可再次恢复")
    }

    // MARK: - Shared manual Restore pipeline

    func testRestorePresetManuallyRecordsAndNotifies() throws {
        let rig = try rig(start: [screenA, screenB])
        try rig.addPreset("工作", on: [screenA, screenB])
        let demo = try rig.addPreset("演示", on: [screenA, screenB])
        rig.makeChain()

        let notice = rig.chain.restorePreset(id: demo.id, topologyKey: rig.key([screenA, screenB]))

        XCTAssertEqual(rig.restorer.snapshots.map { $0.windows.first?.bundleID }, ["演示"])
        XCTAssertEqual(notice?.trigger, .manual)
        XCTAssertEqual(rig.notices.items, [notice].compactMap { $0 }, "Manual completion delivers through onNotice")
        XCTAssertEqual(rig.store.topology(key: rig.key([screenA, screenB]))?.lastRestoredPresetID, demo.id)
        XCTAssertFalse(triggerSteps(rig.spy.all).contains("event"), "Manual Restore does not require a screen event")
    }

    /// Reject a prompt whose topology changed after presentation.
    func testRestorePresetForOtherTopologyIsRejected() throws {
        let rig = try rig(start: [screenA])
        let preset = try rig.addPreset("工作", on: [screenA, screenB])
        rig.makeChain()

        XCTAssertNil(rig.chain.restorePreset(id: preset.id, topologyKey: rig.key([screenA, screenB])))
        XCTAssertTrue(rig.restorer.snapshots.isEmpty)
        XCTAssertTrue(rig.spy.all.contains { $0.contains("result=topology-mismatch") })
    }

    /// Both manual entry points reject Not Ready without claiming or enqueueing; restored permissions allow later acceptance.
    func testManualRestoreRejectsNotReadyBeforeEnqueueAndRecovers() throws {
        let rig = try rig(start: [screenA, screenB])
        let work = try rig.addPreset("工作", on: [screenA, screenB])
        let key = rig.key([screenA, screenB])
        let enqueued = FlagBox(false)
        rig.makeChain(restoreEnqueue: { work in enqueued.value = true; work() })
        rig.ready.value = false
        XCTAssertEqual(rig.chain.restorePresetAsync(id: work.id, topologyKey: key), .notReady)
        XCTAssertNil(rig.chain.restorePreset(id: work.id, topologyKey: key))
        XCTAssertFalse(enqueued.value)
        XCTAssertTrue(rig.restorer.snapshots.isEmpty)
        XCTAssertTrue(rig.notices.items.isEmpty)
        XCTAssertNil(rig.store.topology(key: key)?.lastRestoredPresetID)
        rig.ready.value = true
        XCTAssertNil(rig.chain.restorePresetAsync(id: work.id, topologyKey: key))
        XCTAssertTrue(enqueued.value)
        XCTAssertEqual(rig.restorer.snapshots, [work.snapshot])
        XCTAssertEqual(rig.store.topology(key: key)?.lastRestoredPresetID, work.id)
    }

    /// Manual selection happens on the caller thread; pipeline execution uses the injected executor.
    func testRestorePresetAsyncRunsViaEnqueue() throws {
        let rig = try rig(start: [screenA, screenB])
        try rig.addPreset("工作", on: [screenA, screenB])
        let demo = try rig.addPreset("演示", on: [screenA, screenB])
        let enqueued = FlagBox(false)
        rig.makeChain(restoreEnqueue: { work in enqueued.value = true; work() })

        rig.chain.restorePresetAsync(id: demo.id, topologyKey: rig.key([screenA, screenB]))

        XCTAssertTrue(enqueued.value)
        XCTAssertEqual(rig.restorer.snapshots.map { $0.windows.first?.bundleID }, ["演示"])
        XCTAssertEqual(rig.store.topology(key: rig.key([screenA, screenB]))?.lastRestoredPresetID, demo.id)
    }

    /// Reject presets deleted after menu construction.
    func testRestoreMissingPresetReturnsNil() throws {
        let rig = try rig(start: [screenA, screenB])
        try rig.addPreset("工作", on: [screenA, screenB])
        rig.makeChain()
        XCTAssertNil(rig.chain.restorePreset(id: "gone", topologyKey: rig.key([screenA, screenB])))
        XCTAssertTrue(rig.restorer.snapshots.isEmpty)
        XCTAssertTrue(rig.spy.all.contains { $0.contains("result=no-preset") })
    }

    /// Manual Restore preempts debounce; invalidate old callbacks and reevaluate afterward without losing topology changes.
    func testManualRestoreDuringDebounceRejudgesAfterwards() throws {
        let rig = try rig(start: [screenA, screenB])
        let two = try rig.addPreset("双屏", on: [screenA, screenB])
        try rig.addPreset("单屏", on: [screenA])
        rig.makeChain()

        rig.topology.set([screenA])
        rig.chain.screenParametersChanged()        // Disconnect event starts debounce.
        rig.topology.set([screenA, screenB])       // Reconnect immediately, then choose Restore from the prompt.
        rig.chain.restorePreset(id: two.id, topologyKey: rig.key([screenA, screenB]))
        rig.scheduler.runUntilIdle()

        XCTAssertEqual(rig.restorer.snapshots.map { $0.windows.first?.bundleID }, ["双屏", "双屏"],
                       "After manual Restore, reevaluate the transient topology change and its Auto Preset")
    }

    /// Reentrant manual Restore logs ignored, performs no second round, and returns the busy reason.
    func testManualReentryWhileRestoringIsIgnored() throws {
        let rig = try rig(start: [screenA, screenB])
        let work = try rig.addPreset("工作", on: [screenA, screenB])
        let key = rig.key([screenA, screenB])
        rig.makeChain()
        let reentry = Recorder<ManualRestoreRejection?>()
        rig.restorer.onRestore = { [rig] _ in reentry.append(rig.chain.restorePresetAsync(id: work.id, topologyKey: key)) }

        XCTAssertNil(rig.chain.restorePresetAsync(id: work.id, topologyKey: key), "Accepted means no rejection reason")

        XCTAssertEqual(rig.restorer.snapshots.count, 1)
        XCTAssertEqual(reentry.items, [.restoreInProgress])
        XCTAssertEqual(triggerSteps(rig.spy.all).filter { $0 == "ignored" }.count, 1)
    }

    /// Async rejections return reasons for prompt/menu/Main Window presentation.
    func testRestorePresetAsyncReportsRejectionReason() throws {
        let rig = try rig(start: [screenA])
        let two = try rig.addPreset("双屏", on: [screenA, screenB])
        try rig.addPreset("单屏", on: [screenA])
        rig.makeChain()

        XCTAssertEqual(rig.chain.restorePresetAsync(id: two.id, topologyKey: rig.key([screenA, screenB])),
                       .topologyChanged)
        XCTAssertEqual(rig.chain.restorePresetAsync(id: "gone", topologyKey: rig.key([screenA])), .presetMissing)
        rig.topology.set([screen("A-uuid", x: 0, mirrored: true)])
        XCTAssertEqual(rig.chain.restorePresetAsync(id: two.id, topologyKey: rig.topology.observed.identity.key),
                       .mirrored)
        XCTAssertTrue(rig.restorer.snapshots.isEmpty)
    }
}

// MARK: - Bounded aftershock replay reuses the pinned preset

/// After macOS rearranges windows shortly after reconnection, replay the same Auto Preset without replacing Undo or repeating notices.
final class TriggerChainAftershockTests: XCTestCase {
    private func makeRig() throws -> Rig {
        let rig = Rig(start: [screenA], dir: try makeTempDir())
        try rig.addPreset("工作", on: [screenA, screenB])
        rig.makeChain()
        rig.change(to: [screenA, screenB])  // Initial Auto Restore.
        return rig
    }

    private func lateEvent(_ rig: Rig, after seconds: TimeInterval) {
        rig.clock.set(rig.clock.current.addingTimeInterval(seconds))
        rig.chain.screenParametersChanged()
        rig.scheduler.runUntilIdle()
    }

    func testAftershockWithinWindowReappliesSamePresetPreservingUndoWithoutSecondOutcome() throws {
        let rig = try makeRig()
        try rig.addPreset("后来存的", on: [screenA, screenB], auto: true)  // Replay pins the original preset instead of following a newly automatic preset.
        let before = rig.spy.all.count

        lateEvent(rig, after: 2)

        XCTAssertEqual(rig.restorer.snapshots.map { $0.windows.first?.bundleID }, ["工作", "工作"])
        XCTAssertEqual(rig.restorer.preserveUndoFlags, [false, true], "Replay preserves the original Undo Snapshot")
        XCTAssertEqual(rig.judgements.count, 1, "Replay does not repeat notices")
        let lines = Array(rig.spy.all.dropFirst(before))
        XCTAssertEqual(triggerSteps(lines), ["event", "debounce-settle", "aftershock-reapply", "space-stable",
                                             "restore-start", "restore-done"])
        let stamps = triggerTimestamps(lines)
        XCTAssertEqual(stamps[4].timeIntervalSince(stamps[0]), TriggerChainConstants.aftershockDebounceQuietPeriod,
                       accuracy: 0.001, "Aftershocks use short debounce and trigger on a matching prior signature")
    }

    func testEventAfterWindowIsZeroAction() throws {
        let rig = try makeRig()
        lateEvent(rig, after: TriggerChainConstants.aftershockWindow + 5)
        XCTAssertEqual(rig.restorer.snapshots.count, 1, "Unchanged events outside the aftershock window do nothing")
    }

    func testReapplyIsCappedPerRestore() throws {
        let rig = try makeRig()
        for _ in 0..<4 { lateEvent(rig, after: 1) }
        XCTAssertEqual(rig.restorer.snapshots.count, 1 + TriggerChainConstants.aftershockMaxReapplies)
    }

    /// A false aftershock prediction extends to the ordinary debounce interval.
    func testMissedAftershockPredictionExtendsToNormalDebounce() throws {
        let rig = try makeRig()
        let before = rig.spy.all.count
        rig.clock.set(rig.clock.current.addingTimeInterval(1))
        rig.chain.screenParametersChanged()
        rig.topology.set([screenA])
        rig.scheduler.runUntilIdle()

        let lines = Array(rig.spy.all.dropFirst(before))
        XCTAssertEqual(Array(triggerSteps(lines).prefix(3)), ["event", "debounce-extend", "debounce-settle"])
        let stamps = triggerTimestamps(lines)
        XCTAssertEqual(stamps[2].timeIntervalSince(stamps[0]), TriggerChainConstants.debounceQuietPeriod, accuracy: 0.001)
        XCTAssertTrue(lines[2].contains("result=changed"))
    }

    func testTopologyChangeClearsAftershockState() throws {
        let rig = try makeRig()
        rig.clock.set(rig.clock.current.addingTimeInterval(1))
        rig.change(to: [screenA])   // Disconnect immediately after Restore; single display has no presets.
        rig.clock.set(rig.clock.current.addingTimeInterval(1))
        rig.change(to: [screenA])   // An unchanged event must not replay the two-display preset.
        XCTAssertEqual(rig.restorer.snapshots.count, 1)
    }

    /// Manual Restore invalidates automatic aftershock replay state.
    func testManualRestoreClearsAftershockState() throws {
        let rig = try makeRig()
        let preset = try XCTUnwrap(rig.store.topology(key: rig.key([screenA, screenB]))?.presets.first)
        rig.chain.restorePreset(id: preset.id, topologyKey: rig.key([screenA, screenB]))
        lateEvent(rig, after: 1)
        XCTAssertEqual(rig.restorer.snapshots.count, 2, "Unchanged events after manual Restore do nothing")
    }
}

final class RestoreLocalizationTests: XCTestCase {
    func testTriggerFailureLocalizesNoticeButKeepsDiagnosticStable() throws {
        for language in Language.allCases {
            let rig = Rig(start: [screenA], dir: try makeTempDir())
            let preset = try rig.addPreset("工作 / Demo", on: [screenA])
            let localization = Localization(language: language)
            rig.makeChain(localization: localization)
            rig.restorer.error = RestoreEngineError.undoSnapshotWriteFailed("EIO /tmp/原名")
            let notice = rig.chain.restorePreset(id: preset.id, topologyKey: rig.key([screenA]))
            guard case .completed(let completion) = notice else { return XCTFail("Expected completion notice") }
            XCTAssertEqual(completion.failureDetail,
                RestoreEngineError.undoSnapshotWriteFailed("EIO /tmp/原名").message(localization: localization))
            XCTAssertTrue(rig.spy.all.contains { $0.contains("step=restore-failed") && $0.contains("undoSnapshotWriteFailed") })
            XCTAssertFalse(rig.spy.all.contains { $0.contains("恢复失败") || $0.contains("還原失敗") })
            XCTAssertTrue(rig.spy.all.contains { $0.contains("step=notify") && $0.contains("detail=Restore failed") })
        }
    }

    func testAuthoredEngineErrorsAreLocalizedWithoutTranslatingExternalDetails() {
        let expected: [(Language, String)] = [(.english, "No active display"),
            (.simplifiedChinese, "无活动显示器"), (.traditionalChinese, "沒有使用中的螢幕")]
        for (language, message) in expected {
            let localization = Localization(language: language)
            XCTAssertEqual(RestoreEngineError.noActiveDisplay.message(localization: localization), message)
            XCTAssertTrue(RestoreEngineError.undoSnapshotCorrupt("外部 EIO /tmp/原名")
                .message(localization: localization).contains("外部 EIO /tmp/原名"))
        }
        XCTAssertEqual(String(describing: RestoreEngineError.noActiveDisplay), "noActiveDisplay")
    }

    func testCompletionNoticeUsesSelectedLanguageAndPreservesExternalDetail() {
        let expected: [(Language, String, String)] = [
            (.english, "Restore complete", "Windows restored: 12; skipped: 1; failed: 0"),
            (.simplifiedChinese, "恢复完成", "12 窗口归位、1 跳过、0 失败"),
            (.traditionalChinese, "還原完成", "12 個視窗已還原、1 個略過、0 個失敗"),
        ]
        for (language, title, tally) in expected {
            let localization = Localization(language: language, region: Locale(identifier: "en_US"))
            let notice = RestoreCompletionNotice(trigger: .manual, okCount: 12, skipCount: 1, failCount: 0,
                                                  degradedLayerNames: [], failureDetail: nil)
            XCTAssertEqual(notice.title(localization: localization), title)
            XCTAssertEqual(notice.tallyText(localization: localization), tally)
            let failure = RestoreCompletionNotice(trigger: .manual, okCount: 0, skipCount: 0, failCount: 0,
                                                   degradedLayerNames: [], failureDetail: "外部 /tmp/原名: EIO")
            XCTAssertTrue(failure.body(localization: localization).contains("外部 /tmp/原名: EIO"))
        }
    }
}
