import Core
import Foundation
import Localization
import SnapshotEngine
import XCTest
@testable import MenubarKit

// Public SavePresetFlow availability/run behavior (display-presets §4.3): injected snapshot/topology
// capture, scripted name prompts and real temporary storage.
final class SavePresetFlowTests: XCTestCase {
    /// Scripted responses, with nil for cancellation; record every proposed name and validation message.
    private final class ScriptedPrompt: PresetNamePrompting {
        var answers: [String?]
        private(set) var asked: [(defaultName: String, message: String?)] = []
        init(_ answers: [String?]) { self.answers = answers }
        func promptPresetName(defaultName: String, message: String?) -> String? {
            asked.append((defaultName, message))
            return answers.isEmpty ? nil : answers.removeFirst()
        }
    }

    func testSaveValidationLocalizesWithoutChangingUserNames() throws {
        for (language, message) in [(Language.english, "Name cannot be empty"),
                                   (.simplifiedChinese, "名称不能为空"), (.traditionalChinese, "名稱不得為空白")] {
            let prompt = ScriptedPrompt([" ", "User \(language.rawValue)"])
            let flow = SavePresetFlow(store: store, capture: { self.capture }, prompt: prompt,
                                      isReady: { true }, isMirrored: { false }, isRestoring: { false },
                                      now: { Date(timeIntervalSince1970: 0) }, timeZone: TimeZone(identifier: "UTC")!,
                                      localization: Localization(language: language, region: Locale(identifier: "de_DE")))
            XCTAssertEqual(flow.run(), .saved(name: "User \(language.rawValue)", topologyKey: capture.topology.identity.key))
            XCTAssertEqual(prompt.asked.first?.defaultName, "01.01.1970, 00:00")
            XCTAssertEqual(prompt.asked.last?.message, message)
        }
    }

    private var directory: URL!
    private var store: PresetStore!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-savepreset-\(UUID().uuidString)", isDirectory: true)
        store = PresetStore(directory: directory)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    /// Suggest a regional date name; save the submitted name under captured topology and make its first preset Auto.
    func testSaveWithDefaultNameStoresPresetUnderCapturedTopologyAsAuto() throws {
        let prompt = ScriptedPrompt(["11-08 14:30"])
        let flow = makeFlow(prompt: prompt)

        let outcome = flow.run()

        XCTAssertEqual(prompt.asked.map(\.defaultName), ["2026年11月8日 14:30"])
        XCTAssertNil(prompt.asked.first?.message)
        let saved = try XCTUnwrap(store.topology(key: capture.topology.identity.key))
        XCTAssertEqual(saved.presets.map(\.name), ["11-08 14:30"])
        XCTAssertEqual(saved.presets.map(\.isAuto), [true], "The first preset becomes Auto")
        XCTAssertEqual(saved.presets.first?.snapshot, capture.snapshot)
        XCTAssertEqual(outcome, .saved(name: "11-08 14:30", topologyKey: capture.topology.identity.key))
    }

    /// Cancellation writes nothing.
    func testCancelSavesNothing() {
        let flow = makeFlow(prompt: ScriptedPrompt([nil]))

        XCTAssertEqual(flow.run(), .cancelled)
        XCTAssertEqual(store.topologies(), [])
    }

    /// Duplicate names re-prompt with the entered value; a later preset never becomes Auto implicitly.
    func testDuplicateNameRepromptsUntilUniqueName() throws {
        try store.addPreset(name: "工作", snapshot: capture.snapshot, topology: capture.topology)
        let prompt = ScriptedPrompt([" 工作 ", "工作 2"])
        let flow = makeFlow(prompt: prompt)

        XCTAssertEqual(flow.run(), .saved(name: "工作 2", topologyKey: capture.topology.identity.key))

        XCTAssertEqual(prompt.asked.count, 2)
        XCTAssertEqual(prompt.asked[1].defaultName, " 工作 ")
        XCTAssertEqual(prompt.asked[1].message, "已有名为「工作」的预设，请换一个名称")
        let presets = try XCTUnwrap(store.topology(key: capture.topology.identity.key)).presets
        XCTAssertEqual(presets.map(\.name), ["工作", "工作 2"])
        XCTAssertEqual(presets.map(\.isAuto), [true, false])
    }

    /// Cancelling after a duplicate writes nothing.
    func testCancelAfterDuplicatePromptSavesNothing() throws {
        try store.addPreset(name: "工作", snapshot: capture.snapshot, topology: capture.topology)
        let flow = makeFlow(prompt: ScriptedPrompt(["工作", nil]))

        XCTAssertEqual(flow.run(), .cancelled)
        XCTAssertEqual(store.topology(key: capture.topology.identity.key)?.presets.map(\.name), ["工作"])
    }

    /// Whitespace-only names re-prompt.
    func testBlankNameReprompts() throws {
        let prompt = ScriptedPrompt(["   ", "家"])
        XCTAssertEqual(makeFlow(prompt: prompt).run(), .saved(name: "家", topologyKey: capture.topology.identity.key))
        XCTAssertEqual(prompt.asked.map(\.message), [nil, "名称不能为空"])
    }

    // MARK: Unavailable states (§4.3)

    /// Each gate independently disables; otherwise available.
    func testAvailabilityReportsEachDisabledState() {
        let prompt = ScriptedPrompt([])
        XCTAssertEqual(makeFlow(prompt: prompt).availability(), .available)
        XCTAssertEqual(makeFlow(prompt: prompt, isReady: { false }).availability(), .notReady)
        XCTAssertEqual(makeFlow(prompt: prompt, isMirrored: { true }).availability(), .mirrored)
        XCTAssertEqual(makeFlow(prompt: prompt, isRestoring: { true }).availability(), .restoring)
    }

    /// Defend calls while unavailable: no capture, prompt or write.
    func testRunWhileDisabledDoesNothing() {
        final class Counter { var captures = 0 }
        for (state, flow) in [
            (LayoutCaptureAvailability.notReady, { (p: PresetNamePrompting, c: @escaping () throws -> LayoutCapture) in
                self.makeFlow(prompt: p, isReady: { false }, capture: c) }),
            (.mirrored, { p, c in self.makeFlow(prompt: p, isMirrored: { true }, capture: c) }),
            (.restoring, { p, c in self.makeFlow(prompt: p, isRestoring: { true }, capture: c) }),
        ] {
            let counter = Counter()
            let prompt = ScriptedPrompt(["名"])
            let fixture = capture
            let outcome = flow(prompt, { counter.captures += 1; return fixture }).run()
            XCTAssertEqual(outcome, .unavailable(state))
            XCTAssertEqual(counter.captures, 0, "\(state): no capture")
            XCTAssertTrue(prompt.asked.isEmpty, "\(state): no prompt")
        }
        XCTAssertEqual(store.topologies(), [])
    }

    /// Restore/mirroring discovered after gating also prevents prompting.
    func testRestoreOrMirrorDiscoveredAtCaptureIsUnavailable() {
        let restoringPrompt = ScriptedPrompt(["名"])
        let restoring = makeFlow(prompt: restoringPrompt, capture: { throw SnapshotCaptureError.restoreInProgress })
        XCTAssertEqual(restoring.run(), .unavailable(.restoring))
        XCTAssertTrue(restoringPrompt.asked.isEmpty)

        let mirroredPrompt = ScriptedPrompt(["名"])
        let mirroredScreen = TopologyScreen(uuid: "AAAA-1111", name: "内置", frame: CGRect(x: 0, y: 0, width: 100, height: 100),
                                            pixelWidth: 100, pixelHeight: 100, rotation: 0, isMirrored: true)
        let snapshot = capture.snapshot
        let mirrored = makeFlow(prompt: mirroredPrompt, capture: {
            LayoutCapture(snapshot: snapshot, topology: ObservedTopology(screens: [mirroredScreen]))
        })
        XCTAssertEqual(mirrored.run(), .unavailable(.mirrored))
        XCTAssertTrue(mirroredPrompt.asked.isEmpty)
        XCTAssertEqual(store.topologies(), [])
    }

    /// Topology changes during capture notify without prompting or writing.
    func testCaptureFailureNotifiesAndSavesNothing() {
        final class Notifier: SystemNotifying {
            var deliveries: [(String, String)] = []
            func deliver(title: String, body: String) { deliveries.append((title, body)) }
        }
        let notifier = Notifier()
        let prompt = ScriptedPrompt(["名"])
        let flow = SavePresetFlow(store: store,
                                  capture: { throw SnapshotCaptureError.topologyChangedWhileComposing },
                                  prompt: prompt, isReady: { true }, isMirrored: { false }, isRestoring: { false },
                                  notifier: notifier, localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")))

        guard case .failed = flow.run() else { return XCTFail("Expected failure") }
        XCTAssertEqual(notifier.deliveries.map(\.0), ["保存预设失败"])
        XCTAssertEqual(notifier.deliveries.map(\.1), ["拍快照失败：拍快照期间屏幕排列发生变化，请稍后重试"])
        XCTAssertTrue(prompt.asked.isEmpty)
        XCTAssertEqual(store.topologies(), [])
    }

    // MARK: Async menu path: background capture, main-thread prompt/write

    /// Executors control capture and prompt/write; completion receives the result.
    func testRunAsyncCapturesInBackgroundThenPromptsOnMain() throws {
        let background = ManualExecutor(), main = ManualExecutor()
        let prompt = ScriptedPrompt(["家"])
        final class Counter { var captures = 0 }
        let counter = Counter()
        let fixture = capture
        let flow = makeFlow(prompt: prompt, capture: { counter.captures += 1; return fixture },
                            background: background, main: main)
        var outcomes: [SavePresetOutcome] = []

        XCTAssertTrue(flow.runAsync { outcomes.append($0) })
        XCTAssertEqual(counter.captures, 0, "Capture does not run on the calling main thread")

        background.drain()
        XCTAssertEqual(counter.captures, 1)
        XCTAssertTrue(prompt.asked.isEmpty, "Do not prompt on the background thread")

        main.drain()
        XCTAssertEqual(prompt.asked.count, 1)
        XCTAssertEqual(outcomes, [.saved(name: "家", topologyKey: capture.topology.identity.key)])
        XCTAssertEqual(store.topology(key: capture.topology.identity.key)?.presets.map(\.name), ["家"])
    }

    /// Reject a second click during a round; accept again after completion.
    func testRunAsyncRejectsReentryWhileInFlight() {
        let background = ManualExecutor(), main = ManualExecutor()
        let flow = makeFlow(prompt: ScriptedPrompt([nil, nil]), background: background, main: main)
        var outcomes: [SavePresetOutcome] = []

        XCTAssertTrue(flow.runAsync { outcomes.append($0) })
        XCTAssertFalse(flow.runAsync { outcomes.append($0) }, "Reject another request during capture or prompting")
        background.drain()
        XCTAssertFalse(flow.runAsync { outcomes.append($0) })
        main.drain()
        XCTAssertEqual(outcomes, [.cancelled])

        XCTAssertTrue(flow.runAsync { outcomes.append($0) }, "Accept a new request after completion")
    }

    /// Unavailable state completes immediately without scheduling capture.
    func testRunAsyncWhileDisabledCompletesImmediately() {
        let background = ManualExecutor(), main = ManualExecutor()
        let flow = makeFlow(prompt: ScriptedPrompt(["名"]), isMirrored: { true }, background: background, main: main)
        var outcomes: [SavePresetOutcome] = []

        flow.runAsync { outcomes.append($0) }

        XCTAssertEqual(outcomes, [.unavailable(.mirrored)])
        XCTAssertTrue(background.isEmpty)
    }
}

/// Manually advanced executor for deterministic background/main sequencing.
final class ManualExecutor {
    private var pending: [() -> Void] = []
    var isEmpty: Bool { pending.isEmpty }
    func enqueue(_ work: @escaping () -> Void) { pending.append(work) }
    func drain() {
        while !pending.isEmpty { pending.removeFirst()() }
    }
}

// MARK: Helpers

extension SavePresetFlowTests {
    /// 2026-11-08 14:30:59 UTC
    var fixedNow: Date { Date(timeIntervalSince1970: 1_794_148_259) }

    var capture: LayoutCapture {
        let screen = TopologyScreen(uuid: "AAAA-1111", name: "内置", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                                    pixelWidth: 3024, pixelHeight: 1964, rotation: 0, isMirrored: false)
        let snapshot = Snapshot(
            capturedAt: fixedNow,
            topology: [TopologyDisplay(uuid: "AAAA-1111", localizedName: "内置",
                                       frame: SnapshotDisplayFrame(x: 0, y: 0, w: 1512, h: 982), orientation: 0)],
            spaces: [SnapshotSpace(displayUUID: "AAAA-1111", index: 1, kind: .user, fullscreenAppBundleID: nil)],
            windows: [])
        return LayoutCapture(snapshot: snapshot, topology: ObservedTopology(screens: [screen]))
    }

    func makeFlow(prompt: PresetNamePrompting,
                  isReady: @escaping () -> Bool = { true },
                  isMirrored: @escaping () -> Bool = { false },
                  isRestoring: @escaping () -> Bool = { false },
                  capture: (() throws -> LayoutCapture)? = nil,
                  background: ManualExecutor? = nil,
                  main: ManualExecutor? = nil) -> SavePresetFlow {
        let fixture = self.capture
        return SavePresetFlow(store: store,
                              capture: capture ?? { fixture },
                              prompt: prompt,
                              isReady: isReady,
                              isMirrored: isMirrored,
                              isRestoring: isRestoring,
                              now: { [fixedNow] in fixedNow },
                              timeZone: TimeZone(secondsFromGMT: 0)!,
                              localization: Localization(language: .simplifiedChinese, region: Locale(identifier: "zh_CN")), captureExecutor: { work in (background ?? ManualExecutor()).enqueue(work) },
                              mainExecutor: { work in (main ?? ManualExecutor()).enqueue(work) })
    }
}
