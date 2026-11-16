import Core
import RestoreEngine
import SpaceAdapter
import Foundation
import Localization
import XCTest
@testable import DebugCLI

final class DebugCLITests: XCTestCase {
    func testLocalizationProbeDoesNotInterceptPresetName() throws {
        let result = try invoke(["snapshot-now", "--name", "--localization-check", "--invalid"], preference: .english)
        XCTAssertEqual(result.status, 2)
        XCTAssertTrue(result.output.contains("usage: swift run DebugCLI snapshot-now"), result.output)
        XCTAssertFalse(result.output.contains("Winductor_Localization.bundle"))
    }

    func testHelpLocalizesDescriptionsButPreservesCommandsAndOptions() throws {
        for (selection, expected) in [(LanguagePreference.english, "Capture a snapshot"),
                                      (.simplifiedChinese, "拍摄快照"),
                                      (.traditionalChinese, "擷取快照")] {
            let result = try invoke(["--help"], preference: selection)
            XCTAssertEqual(result.status, 0)
            XCTAssertEqual(result.error, "")
            XCTAssertTrue(result.output.contains(expected), result.output)
            for command in ["list-presets", "list-spaces", "move-window", "probe", "restore", "simulate-restore", "snapshot-now", "undo"] {
                XCTAssertTrue(result.output.contains("swift run DebugCLI " + command), result.output)
            }
            for option in ["--name", "--out", "--topology"] {
                XCTAssertTrue(result.output.contains(option), result.output)
            }
        }
    }

    private func invoke(_ arguments: [String], preference: LanguagePreference) throws -> (status: Int32, output: String, error: String) {
        let domain = "test.winductor.debug-cli.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        LanguagePreferenceStore(defaults: defaults).selection = preference
        defaults.synchronize()
        return try run(arguments, domain: domain)
    }

    private func run(_ arguments: [String], domain: String) throws -> (status: Int32, output: String, error: String) {
        let process = Process()
        process.executableURL = Bundle(for: DebugCLITests.self).bundleURL.deletingLastPathComponent().appendingPathComponent("DebugCLI")
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(["WINDUCTOR_LANGUAGE_PREFERENCES_DOMAIN": domain], uniquingKeysWith: { _, new in new })
        let output = Pipe()
        let error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let errorText = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, text, errorText)
    }
}

extension DebugCLITests {
    func testInvalidArgumentsAndFixtureErrorsStaySafeAndLocalized() throws {
        for (selection, missing, unknown) in [(LanguagePreference.english, "Fixture file does not exist", "Missing or unknown subcommand"),
                                             (.simplifiedChinese, "测试数据文件不存在", "缺少子命令或子命令未知"),
                                             (.traditionalChinese, "測試資料檔案不存在", "缺少子命令或子命令未知")] {
            let result = try invoke(["not-a-command"], preference: selection)
            XCTAssertEqual(result.status, 2)
            XCTAssertEqual(result.error, "")
            XCTAssertTrue(result.output.contains(unknown), result.output)
            for arguments in [["list-presets", "extra"], ["list-spaces", "extra"], ["probe", "extra"],
                              ["move-window", "invalid", "0", "1"], ["restore"], ["simulate-restore"],
                              ["snapshot-now", "--name"], ["snapshot-now", "--unknown", "value"], ["undo", "extra"]] {
                let invalid = try invoke(arguments, preference: selection)
                XCTAssertEqual(invalid.status, 2, arguments.description)
                XCTAssertTrue(invalid.output.hasPrefix("usage: swift run DebugCLI "), invalid.output)
                XCTAssertEqual(invalid.error, "")
            }
            let path = FileManager.default.temporaryDirectory.appendingPathComponent("未修改-\(UUID().uuidString).json").path
            let fixture = try invoke(["simulate-restore", "工作 Preset", path], preference: selection)
            XCTAssertEqual(fixture.status, 2)
            XCTAssertTrue(fixture.output.contains(missing), fixture.output)
            XCTAssertTrue(fixture.output.contains(path), fixture.output)
            XCTAssertTrue(fixture.output.hasPrefix("FAIL: "))
            XCTAssertEqual(fixture.error, "")
        }
    }
}

extension DebugCLITests {
    func testResultFixturesLocalizeProseAndPreserveMachineFieldsAndUserData() {
        for (language, done, saved) in [(Language.english, "completed", "Preset saved"),
                                        (.simplifiedChinese, "完成", "预设已保存"),
                                        (.traditionalChinese, "完成", "預設組合已儲存")] {
            let localization = Localization(language: language, region: Locale(identifier: "de_DE"))
            for command in ["restore", "undo", "simulate-restore"] {
                let line = DebugPresentation.completion(command, ok: 1234, skip: 2, fail: 1, matched: 1237, untouched: 9, localization: localization)
                XCTAssertTrue(line.hasPrefix(command + " " + done), line)
                XCTAssertTrue(line.hasSuffix("ok=1234 skip=2 fail=1 matched=1237 untouched=9"), line)
            }
            let line = DebugPresentation.presetSaved(name: "工作 100% 🐈", id: "preset-123", isAuto: true, topology: "uuid:0:0", localization: localization)
            XCTAssertTrue(line.contains(saved), line)
            XCTAssertTrue(line.contains("工作 100% 🐈"), line)
            XCTAssertTrue(line.hasSuffix("id=preset-123 auto=true topology=uuid:0:0"), line)
        }
    }

    func testErrorFixturesReuseLocalizedDomainMessagesAndPreserveExternalDetails() {
        let detail = "/tmp/外部 100%: permission denied"
        for language in Language.allCases {
            let localization = Localization(language: language)
            let restore = RestoreEngineError.undoSnapshotWriteFailed(detail)
            XCTAssertEqual(DebugPresentation.error(restore, localization: localization), restore.message(localization: localization))
            XCTAssertTrue(DebugPresentation.error(restore, localization: localization).contains(detail))
            let preset = PresetStoreError.duplicateName("用户 Preset 100%")
            XCTAssertEqual(DebugPresentation.error(preset, localization: localization), preset.message(localization: localization))
            let external = NSError(domain: "external.fixture", code: 42, userInfo: [NSLocalizedDescriptionKey: detail])
            XCTAssertEqual(DebugPresentation.error(external, localization: localization), String(describing: external))
        }
    }
}

extension DebugCLITests {
    func testDiagnosticFixturesKeepStableKindsStatusesAndDetailsBesideLocalizedExplanations() {
        for (language, desktop, available, unavailable) in [(Language.english, "Desktop", "Available", "Unavailable"),
                                                          (.simplifiedChinese, "桌面", "可用", "不可用"),
                                                          (.traditionalChinese, "桌面", "可用", "無法使用")] {
            let localization = Localization(language: language)
            XCTAssertEqual(DebugPresentation.spaceKind(0, localization: localization), "0(user) — " + desktop)
            XCTAssertTrue(DebugPresentation.spaceKind(4, localization: localization).hasPrefix("4(fullscreen) — "))
            XCTAssertTrue(DebugPresentation.spaceKind(27, localization: localization).hasPrefix("27(?kind=27) — "))
            let live = DebugPresentation.probe(LayerProbe(layer: .bridge, available: true), localization: localization)
            XCTAssertTrue(live.hasPrefix("layer L2 bridge: available"), live)
            XCTAssertTrue(live.hasSuffix("— " + available), live)
            let failed = DebugPresentation.probe(LayerProbe(layer: .fullscreen, available: false, reason: "probe-miss", detail: "AX permission denied 100%"), localization: localization)
            XCTAssertTrue(failed.hasPrefix("layer L3 fullscreen: UNAVAILABLE reason=probe-miss detail=AX permission denied 100%"), failed)
            XCTAssertTrue(failed.hasSuffix("— " + unavailable), failed)
            XCTAssertTrue(DebugPresentation.moveResult(moved: true, localization: localization).hasPrefix("RESULT: moved"))
            XCTAssertTrue(DebugPresentation.moveResult(moved: false, localization: localization).hasPrefix("RESULT: no-op — "))
            XCTAssertTrue(DebugPresentation.moveResult(moved: false, localization: localization).contains("[degrade]"))
        }
    }
}

extension DebugCLITests {
    func testSystemMatchingAndSharedPreferenceApplyOnNextInvocation() throws {
        let domain = "test.winductor.debug-cli-restart.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let store = LanguagePreferenceStore(defaults: defaults)
        let args = ["--help", "-AppleLanguages", "(fr, zh-Hant-CN, en)"]
        let followedSystem = try run(args, domain: domain)
        XCTAssertEqual(followedSystem.status, 0)
        XCTAssertTrue(followedSystem.output.contains("擷取快照"), followedSystem.output)
        store.selection = .english
        defaults.synchronize()
        let nextInvocation = try run(args, domain: domain)
        XCTAssertEqual(nextInvocation.status, 0)
        XCTAssertTrue(nextInvocation.output.contains("Capture a snapshot"), nextInvocation.output)
        store.selection = .system
        defaults.synchronize()
        let changedSystem = try run(["--help", "-AppleLanguages", "(zh-Hans-TW, en)"], domain: domain)
        XCTAssertEqual(changedSystem.status, 0)
        XCTAssertTrue(changedSystem.output.contains("拍摄快照"), changedSystem.output)
    }
}
