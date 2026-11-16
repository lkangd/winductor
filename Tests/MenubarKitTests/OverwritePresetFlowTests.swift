import Localization
import Core
import Foundation
import SnapshotEngine
import XCTest
@testable import MenubarKit

// Public OverwritePresetFlow run/runAsync behavior (display-presets §4.2/§4.3), shared by main-window/menu
// actions. Inject capture and scripted confirmation; use real temporary storage.
final class OverwritePresetFlowTests: XCTestCase {
    private final class ScriptedConfirm: PresetOverwriteConfirming {
        var answers: [Bool]
        private(set) var asked: [String] = []
        init(_ answers: [Bool]) { self.answers = answers }
        func confirmOverwrite(presetName: String) -> Bool {
            asked.append(presetName)
            return answers.isEmpty ? false : answers.removeFirst()
        }
    }

    private final class Notifier: SystemNotifying {
        var deliveries: [(title: String, body: String)] = []
        func deliver(title: String, body: String) { deliveries.append((title, body)) }
    }

    private final class Counter { var captures = 0 }

    private var directory: URL!
    private var store: PresetStore!
    private var clock: Date!
    private var notifier: Notifier!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-overwrite-\(UUID().uuidString)", isDirectory: true)
        clock = Date(timeIntervalSince1970: 1_794_000_000)
        store = PresetStore(directory: directory, now: { [unowned self] in clock })
        notifier = Notifier()
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Confirmation replaces snapshot/time and preserves name/Auto (§4.2).
    func testConfirmedOverwriteReplacesSnapshotKeepingNameAndAuto() throws {
        let work = try store.addPreset(name: "工作", snapshot: snapshot(marker: "old"), topology: topology(["A", "B"]))
        clock = clock.addingTimeInterval(3600)
        let confirm = ScriptedConfirm([true])
        let flow = makeFlow(confirm: confirm, capture: { LayoutCapture(snapshot: self.snapshot(marker: "new"),
                                                                       topology: self.topology(["A", "B"])) })

        let outcome = flow.run(presetID: work.id, topologyKey: key(["A", "B"]))

        XCTAssertEqual(confirm.asked, ["工作"])
        XCTAssertEqual(outcome, .overwritten(name: "工作", topologyKey: key(["A", "B"])))
        let stored = try XCTUnwrap(store.topology(key: key(["A", "B"]))?.presets.first)
        XCTAssertEqual(stored.name, "工作")
        XCTAssertTrue(stored.isAuto)
        XCTAssertEqual(stored.snapshot, snapshot(marker: "new"))
        XCTAssertEqual(stored.savedAt, clock)
    }

    /// Cancellation performs no capture or write.
    func testDeclinedConfirmationTouchesNothing() throws {
        let work = try store.addPreset(name: "工作", snapshot: snapshot(marker: "old"), topology: topology(["A"]))
        let counter = Counter()
        let flow = makeFlow(confirm: ScriptedConfirm([false]), capture: {
            counter.captures += 1
            return LayoutCapture(snapshot: self.snapshot(marker: "new"), topology: self.topology(["A"]))
        })

        XCTAssertEqual(flow.run(presetID: work.id, topologyKey: key(["A"])), .cancelled)
        XCTAssertEqual(counter.captures, 0)
        XCTAssertEqual(store.topology(key: key(["A"]))?.presets.first?.snapshot, snapshot(marker: "old"))
    }

    /// Not-ready, mirrored and restoring states perform no confirmation or capture.
    func testUnavailableSkipsConfirmationAndCapture() throws {
        let work = try store.addPreset(name: "工作", snapshot: snapshot(marker: "old"), topology: topology(["A"]))
        let counter = Counter()
        let confirm = ScriptedConfirm([true])
        let flow = makeFlow(confirm: confirm, availability: { .restoring }, capture: {
            counter.captures += 1
            return LayoutCapture(snapshot: self.snapshot(marker: "new"), topology: self.topology(["A"]))
        })

        XCTAssertEqual(flow.run(presetID: work.id, topologyKey: key(["A"])), .unavailable(.restoring))
        XCTAssertTrue(confirm.asked.isEmpty)
        XCTAssertEqual(counter.captures, 0)
    }

    /// A different capture topology refuses writes and notifies the user.
    func testCaptureUnderAnotherTopologyIsRefused() throws {
        let work = try store.addPreset(name: "工作", snapshot: snapshot(marker: "old"), topology: topology(["A", "B"]))
        let flow = makeFlow(confirm: ScriptedConfirm([true]), capture: {
            LayoutCapture(snapshot: self.snapshot(marker: "new"), topology: self.topology(["A"]))
        })

        XCTAssertEqual(flow.run(presetID: work.id, topologyKey: key(["A", "B"])), .topologyChanged)
        XCTAssertEqual(store.topology(key: key(["A", "B"]))?.presets.first?.snapshot, snapshot(marker: "old"))
        XCTAssertNil(store.topology(key: key(["A"])), "Do not write under a different topology")
        XCTAssertEqual(notifier.deliveries.map(\.title), ["覆盖预设失败"])
        XCTAssertEqual(notifier.deliveries.map(\.body), ["屏幕排列已变化，只能覆盖当前屏幕排列下的预设"])
    }

    /// Capture failure notifies and writes nothing.
    func testCaptureFailureNotifiesAndWritesNothing() throws {
        let work = try store.addPreset(name: "工作", snapshot: snapshot(marker: "old"), topology: topology(["A"]))
        let flow = makeFlow(confirm: ScriptedConfirm([true]),
                            capture: { throw SnapshotCaptureError.topologyChangedWhileComposing })

        guard case .failed = flow.run(presetID: work.id, topologyKey: key(["A"])) else { return XCTFail("Expected failure") }
        XCTAssertEqual(notifier.deliveries.map(\.body), ["拍快照失败：拍快照期间屏幕排列发生变化，请稍后重试"])
        XCTAssertEqual(store.topology(key: key(["A"]))?.presets.first?.snapshot, snapshot(marker: "old"))
    }

    /// Async confirmation runs on the caller, capture on background executor, write/completion on main
    /// executor; reject a concurrent round.
    func testRunAsyncCapturesInBackgroundAndRejectsReentry() throws {
        let work = try store.addPreset(name: "工作", snapshot: snapshot(marker: "old"), topology: topology(["A"]))
        let background = ManualExecutor(), main = ManualExecutor()
        let counter = Counter()
        let confirm = ScriptedConfirm([true, true])
        let flow = makeFlow(confirm: confirm, capture: {
            counter.captures += 1
            return LayoutCapture(snapshot: self.snapshot(marker: "new"), topology: self.topology(["A"]))
        }, background: background, main: main)
        var outcomes: [OverwritePresetOutcome] = []

        XCTAssertTrue(flow.runAsync(presetID: work.id, topologyKey: key(["A"])) { outcomes.append($0) })
        XCTAssertEqual(confirm.asked, ["工作"])
        XCTAssertEqual(counter.captures, 0, "Capture does not run on the calling thread")
        XCTAssertFalse(flow.runAsync(presetID: work.id, topologyKey: key(["A"])) { outcomes.append($0) })

        background.drain()
        XCTAssertEqual(counter.captures, 1)
        XCTAssertTrue(outcomes.isEmpty)
        main.drain()
        XCTAssertEqual(outcomes, [.overwritten(name: "工作", topologyKey: key(["A"]))])
        XCTAssertEqual(store.topology(key: key(["A"]))?.presets.first?.snapshot, snapshot(marker: "new"))
        XCTAssertEqual(confirm.asked.count, 1, "Rejected concurrent request does not prompt")
    }

    // MARK: Helpers

    /// Adjacent displays, each 1000×600.
    private func topology(_ uuids: [String]) -> ObservedTopology {
        ObservedTopology(screens: uuids.enumerated().map { index, uuid in
            TopologyScreen(uuid: uuid, name: "屏 \(uuid)", frame: CGRect(x: index * 1000, y: 0, width: 1000, height: 600),
                           pixelWidth: 2000, pixelHeight: 1200, rotation: 0, isMirrored: false)
        })
    }

    private func key(_ uuids: [String]) -> String { topology(uuids).identity.key }

    /// Put a marker in a fullscreen app field to distinguish old/new snapshots.
    private func snapshot(marker: String) -> Snapshot {
        Snapshot(capturedAt: Date(timeIntervalSince1970: 1_794_000_000), topology: [],
                 spaces: [SnapshotSpace(displayUUID: "A", index: 1, kind: .user, fullscreenAppBundleID: marker)],
                 windows: [])
    }

    private func makeFlow(confirm: PresetOverwriteConfirming,
                          availability: @escaping () -> LayoutCaptureAvailability = { .available },
                          capture: @escaping () throws -> LayoutCapture,
                          background: ManualExecutor? = nil,
                          main: ManualExecutor? = nil) -> OverwritePresetFlow {
        OverwritePresetFlow(store: store,
                            capture: capture,
                            availability: availability,
                            confirm: confirm,
                            notifier: notifier,
                            localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")), captureExecutor: { work in background.map { $0.enqueue(work) } ?? work() },
                            mainExecutor: { work in main.map { $0.enqueue(work) } ?? work() })
    }
}
