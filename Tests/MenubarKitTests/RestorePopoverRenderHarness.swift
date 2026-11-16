import Localization
import Core
import AppKit
import XCTest
@testable import MenubarKit
import RestoreEngine

// Opt-in production Restore popover screenshots; WINDUCTOR_POPOVER_RENDER_DIR selects output.
// Prefix defaults to popover-. Fixtures preserve user-provided names separately from app text.
final class RestorePopoverRenderHarness: XCTestCase {
    private var localization: Localization { RenderEnvironment.localization }

    private func notice(_ outcome: AutoRestoredOutcome) -> AutoRestoreNoticeView {
        AutoRestoreNoticeView(content: AutoRestoreNoticeContent.make(outcome, localization: localization), localization: localization) { _ in }
    }

    private func outcome(ok: Int, skip: Int = 0, fail: Int = 0, degraded: [String] = [], failure: String? = nil,
                         hasOtherPresets: Bool) -> AutoRestoredOutcome {
        AutoRestoredOutcome(topologyKey: "k", presetID: "p1", presetName: "工作 — Long Preset Name for Design and Development",
                            notice: RestoreCompletionNotice(trigger: .auto, okCount: ok, skipCount: skip,
                                                            failCount: fail, degradedLayerNames: degraded,
                                                            failureDetail: failure),
                            hasOtherPresets: hasOtherPresets)
    }

    private func option(_ id: String, _ name: String, summary: [String], shortage: [String] = []) -> RestorePromptOption {
        RestorePromptOption(presetID: id, name: name, summaryLines: summary, shortageLines: shortage)
    }

    func testRenderPopoverCases() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_POPOVER_RENDER_DIR"] else {
            throw XCTSkip("Set WINDUCTOR_POPOVER_RENDER_DIR to render popovers")
        }
        let prefix = ProcessInfo.processInfo.environment["WINDUCTOR_POPOVER_RENDER_PREFIX"] ?? "popover-"
        let cases: [(String, NSView)] = [
            ("notice-success", notice(outcome(ok: 12, hasOtherPresets: true))),
            ("notice-skip-degrade", notice(outcome(ok: 9, skip: 2, fail: 1, degraded: [RestoreNoticeLayers.name(forDegradeLayer: 2, localization: localization), RestoreNoticeLayers.name(forDegradeLayer: 4, localization: localization)],
                                                   hasOtherPresets: true))),
            ("notice-no-other", notice(outcome(ok: 12, hasOtherPresets: false))),
            ("notice-failed", notice(outcome(ok: 0, failure: RestoreEngineError.noActiveDisplay.message(localization: localization), hasOtherPresets: true))),
            ("prompt-multi", RestorePromptView(content: RestorePromptContent(
                topologyKey: "k", title: "内置 + DELL U2723QE ×2",
                options: [option("p1", "工作", summary: [summary("Built-in", apps: 2, windows: 3), summary("DELL U2723QE #1", apps: 5, windows: 9)]),
                          option("p2", "演示", summary: [summary("Built-in", apps: 0, windows: 0), summary("DELL U2723QE #1", apps: 1, windows: 1)],
                                 shortage: [localization.format("summary.shortage.one", table: "Presets", "DELL U2723QE #1", "1")])],
                selectedPresetID: "p2"), localization: localization) { _ in }),
            ("prompt-single", RestorePromptView(content: RestorePromptContent(
                topologyKey: "k", title: "家里",
                options: [option("p1", "工作", summary: [summary("DELL", apps: 2, windows: 3)])],
                selectedPresetID: "p1"), localization: localization) { _ in }),
        ]
        for dark in [false, true] {
            for (name, view) in cases {
                let url = URL(fileURLWithPath: dir).appendingPathComponent("\(prefix)\(name)-\(dark ? "dark" : "light").png")
                try png(of: view, dark: dark).write(to: url)
            }
        }

    }

    private func summary(_ name: String, apps: Int, windows: Int) -> String {
        let counts = windows == 0 ? localization.text("summary.noWindows", table: "Presets") :
            localization.format("count.app.\(apps == 1 ? "one" : "other")", table: "Presets", localization.number(Double(apps))) + " · " +
            localization.format("count.window.\(windows == 1 ? "one" : "other")", table: "Presets", localization.number(Double(windows)))
        return localization.format("summary.display", table: "Presets", name, counts)
    }

    /// Render with a popover background; offscreen vibrancy is approximated.
    private func png(of content: NSView, dark: Bool) throws -> Data {
        let appearance = NSAppearance(named: dark ? .darkAqua : .aqua)!
        content.appearance = appearance
        content.layoutSubtreeIfNeeded()
        let size = content.fittingSize
        let screen = try RenderEnvironment.screen()
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: .borderless,
                              backing: .buffered, defer: false, screen: screen)
        window.appearance = appearance
        let host = NSView(frame: NSRect(origin: .zero, size: size))
        host.wantsLayer = true
        host.layer?.backgroundColor = NSColor(white: dark ? 0.17 : 0.93, alpha: 1).cgColor
        content.frame = host.bounds
        host.addSubview(content)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        RenderEnvironment.place(window, on: screen, dark: dark)
        defer { window.orderOut(nil) }
        let scale = window.backingScaleFactor
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                   pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        host.cacheDisplay(in: host.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
