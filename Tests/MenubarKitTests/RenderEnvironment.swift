import AppKit
import Localization
import XCTest

/// Explicit test language/region and real-screen requirements. Never writes shared preferences.
enum RenderEnvironment {
    static var localization: Localization {
        let identifier = ProcessInfo.processInfo.environment["WINDUCTOR_RENDER_LANGUAGE"] ?? "en"
        return Localization(language: Language(rawValue: identifier) ?? .english, region: Locale(identifier: "en_US"))
    }

    static func screen() throws -> NSScreen {
        let requested = Double(ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_SCALE"] ?? "2")!
        guard let screen = NSScreen.screens.first(where: { $0.backingScaleFactor == requested }) else {
            throw XCTSkip("No real display at requested backing scale \(requested)")
        }
        return screen
    }

    static func place(_ window: NSWindow, on screen: NSScreen, dark: Bool) {
        window.setFrameOrigin(NSPoint(x: screen.frame.midX - window.frame.width / 2,
                                      y: screen.frame.maxY - 1))
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(window.backingScaleFactor, screen.backingScaleFactor)
        print("[render-environment] backingScale=\(window.backingScaleFactor) requestedScale=\(Int(screen.backingScaleFactor)) dark=\(dark) width=\(window.frame.width) height=\(window.frame.height)")
    }
}
