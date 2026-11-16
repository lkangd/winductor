import Foundation
import Localization
import XCTest

final class VerifyProcessTests: XCTestCase {
    func testLocalizationProbeDoesNotInterceptPresetNameOrSnapshotPath() throws {
        let domain = "test.winductor.verify-probe.\(UUID().uuidString)"
        defer { UserDefaults().removePersistentDomain(forName: domain) }
        for option in ["--preset", "--snapshot"] {
            let result = try run([option, "--localization-check", "--invalid"], domain: domain)
            XCTAssertEqual(result.status, 2)
            XCTAssertEqual(result.output, "")
            XCTAssertTrue(result.error.contains("--invalid"), result.error)
        }
    }

    func testHelpAndInvalidArgumentsUseIsolatedSavedLanguageWithoutPermissions() throws {
        let domain = "test.winductor.verify.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain); defaults.synchronize() }
        let store = LanguagePreferenceStore(defaults: defaults)
        for (selection, help, invalid) in [(LanguagePreference.english, "Full comparison:", "Unknown argument --用户"),
                                          (.simplifiedChinese, "全量比对：", "未知参数 --用户"),
                                          (.traditionalChinese, "完整比對：", "未知引數 --用户")] {
            store.selection = selection
            defaults.synchronize()
            let probe = try run(["--localization-check"], domain: domain)
            XCTAssertTrue(probe.output.hasPrefix(selection.rawValue + ":"), probe.output)
            let result = try run(["--help"], domain: domain)
            XCTAssertEqual(result.status, 0)
            XCTAssertTrue(result.output.contains(help), result.output)
            XCTAssertTrue(result.output.contains("--preset"))
            XCTAssertTrue(result.output.contains("PASS/FAIL/SKIP"))
            XCTAssertEqual(result.error, "")
            let failure = try run(["--用户"], domain: domain)
            XCTAssertEqual(failure.status, 2)
            XCTAssertEqual(failure.output, "")
            XCTAssertTrue(failure.error.contains(invalid), failure.error)
        }
        store.selection = .system
        defaults.synchronize()
        for (systemLanguages, expected) in [("(fr, zh-Hant)", "zh-Hant:"), ("(zh-Hans)", "zh-Hans:"), ("(fr, en-GB)", "en:")] {
            let output = try run(["-AppleLanguages", systemLanguages, "--localization-check"], domain: domain).output
            XCTAssertTrue(output.hasPrefix(expected), output)
        }
    }

    private func run(_ arguments: [String], domain: String) throws -> (status: Int32, output: String, error: String) {
        let executable = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appendingPathComponent("VerifyCLI")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: executable.path), executable.path)
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        process.environment = ProcessInfo.processInfo.environment.merging(
            ["WINDUCTOR_LANGUAGE_PREFERENCES_DOMAIN": domain], uniquingKeysWith: { _, new in new })
        let output = Pipe(), error = Pipe()
        process.standardOutput = output
        process.standardError = error
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let diagnostic = String(decoding: error.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return (process.terminationStatus, text, diagnostic)
    }
}
