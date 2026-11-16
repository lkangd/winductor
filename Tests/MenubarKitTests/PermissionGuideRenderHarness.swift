import Localization
import AppKit
import SwiftUI
import XCTest
@testable import MenubarKit

// Render the four permission states in both appearances using production window geometry.
// Output is opt-in via WINDUCTOR_PERMISSION_RENDER_DIR. Prefix defaults to ui-perm-.
// Test windows use PermissionGuideWindow.install, real title bars and traffic lights.
final class PermissionGuideRenderHarness: XCTestCase {
    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
    }

    /// Filename, Accessibility, Screen Recording, and whether this process was ever Not Ready.
    private let cases: [(String, Bool, Bool, Bool)] = [("0-none", false, false, true), ("1-partial", true, false, true),
                                                       ("2-ready", true, true, true),
                                                       ("3-already-ready", true, true, false)]

    func testRenderPermissionWindowCases() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_PERMISSION_RENDER_DIR"] else {
            throw XCTSkip("Set WINDUCTOR_PERMISSION_RENDER_DIR to render permission windows")
        }
        let prefix = ProcessInfo.processInfo.environment["WINDUCTOR_PERMISSION_RENDER_PREFIX"] ?? "ui-perm-"
        for systemLanguage in ["en", "zh-Hant"] {
            for (name, accessibility, screenCapture, hasBeenNotReady) in cases {
                let status = PermissionMonitor.Status(accessibilityGranted: accessibility,
                                                      screenCaptureGranted: screenCapture,
                                                      screenCaptureNeedsReconfirm: false)
                let model = PermissionGuideModel(state: PermissionGuideState(status: status, hasBeenNotReady: hasBeenNotReady,
                    paneNames: .forSystem(ProcessInfo.processInfo.operatingSystemVersion, preferredLanguages: [systemLanguage]),
                    localization: RenderEnvironment.localization),
                                                 openSettings: { _ in }, relaunch: {})
                for (appearanceName, dark) in [("light", false), ("dark", true)] {
                    let url = URL(fileURLWithPath: dir).appendingPathComponent("\(prefix)\(systemLanguage)-\(name)-\(appearanceName).png")
                    try png(PermissionGuideView(model: model), dark: dark).write(to: url)
                }
            }
        }

    }

    private func png(_ view: PermissionGuideView, dark: Bool) throws -> Data {
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        let host = NSHostingView(rootView: view.environment(\.controlActiveState, .key))
        let screen = try RenderEnvironment.screen()
        let window = KeyWindow(contentRect: NSRect(x: -8000, y: -8000, width: PermissionGuideMetrics.width, height: 300),
                               styleMask: PermissionGuideWindow.styleMask, backing: .buffered, defer: false, screen: screen)
        window.appearance = appearance
        PermissionGuideWindow.install(host, in: window)
        RenderEnvironment.place(window, on: screen, dark: dark)
        let frameView = try XCTUnwrap(host.superview)  // Whole frame view, including title bar and traffic lights.
        frameView.layoutSubtreeIfNeeded()

        let size = frameView.bounds.size
        let scale = window.backingScaleFactor
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                                 pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        window.orderOut(nil)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }
}
