import AXFacade
import ApplicationServices
import Core
import Darwin
import Foundation

// MinimalAXReader.swift — ticket 12's self-contained minimal public AX reader (spec §7.5: AX only on persistence/live-collection paths;
// batch AXMinimized reads for ordered-out candidates, see Core.LiveWindowSet; fullscreen detection now uses SLS Space kind, not AXFullScreen).
// ⚠️ Ticket 13's AXFacade (_AXUIElementGetWindow pairing + attribute read/write facade) is developed in parallel;
//    this file holds a minimal ≈20-line implementation, to be replaced and deleted when ticket 14 wires AXFacade.
// Pattern follows spike 05 / VerifyCLI: resolve _AXUIElementGetWindow with dlsym, wid == CGWindowNumber.

/// One AX probe result (queried per candidate window; single-digit calls on the write path).
public struct WindowAXState: Sendable {
    public let minimized: Bool
    public let fullScreen: Bool
    public init(minimized: Bool, fullScreen: Bool) {
        self.minimized = minimized
        self.fullScreen = fullScreen
    }
}

/// AX probe seam: snapshot composition and restore live collection call on demand (CG sampling itself uses zero AX); tests inject FakeAXProber to count calls.
public protocol WindowAXProbing: Sendable {
    func probe(pid: Int32, windowID: UInt32) -> WindowAXState

    /// Batch minimized probe (for Core.LiveWindowSet): return candidates whose AXMinimized is true.
    /// Production groups by pid and reads AXWindows once per app (never fully traverse apps per window).
    func minimizedWindowIDs(_ windows: [CGWindowSample]) -> Set<UInt32>
}

public extension WindowAXProbing {
    /// Default: per-window probe (test fakes/simulation seams; production MinimalAXReader overrides with pid batches).
    func minimizedWindowIDs(_ windows: [CGWindowSample]) -> Set<UInt32> {
        Set(windows.filter { probe(pid: $0.pid, windowID: $0.windowID).minimized }.map(\.windowID))
    }
}

/// Minimal public AX reader (replaced when ticket 14 wires AXFacade).
public struct MinimalAXReader: WindowAXProbing {
    private typealias GetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError

    private let getWindow: GetWindowFn?

    public init() {
        getWindow = [
            "/System/Library/PrivateFrameworks/HIServices.framework/HIServices",
            "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
            "",
        ].lazy.compactMap { Self.loadSym($0, "_AXUIElementGetWindow", as: GetWindowFn.self) }.first
    }

    public func probe(pid: Int32, windowID: UInt32) -> WindowAXState {
        guard let getWindow, pid > 0 else { return WindowAXState(minimized: false, fullScreen: false) }
        let app = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, "AXWindows" as CFString, &value) == .success else {
            return WindowAXState(minimized: false, fullScreen: false)
        }
        for element in (value as? NSArray ?? []).compactMap({ $0 as! AXUIElement? }) {
            var wid: UInt32 = 0
            guard getWindow(element, &wid) == .success, wid == windowID else { continue }
            return WindowAXState(minimized: Self.boolAttr(element, "AXMinimized"),
                                 fullScreen: Self.boolAttr(element, "AXFullScreen"))
        }
        return WindowAXState(minimized: false, fullScreen: false)
    }

    /// Batch by pid: AXFacade.makeWindowIndex reads AXWindows once per app (concurrent pids, per-app timeout),
    /// then look up by wid and read AXMinimized.
    public func minimizedWindowIDs(_ windows: [CGWindowSample]) -> Set<UInt32> {
        let pids = Set(windows.map(\.pid).filter { $0 > 0 })
        guard !pids.isEmpty else { return [] }
        let index = AXFacade.makeWindowIndex(pids: pids, timeoutPerApp: Self.messagingTimeoutPerApp).windows
        return Set(windows.compactMap { w in
            index[w.windowID].flatMap { (try? AXFacade.isMinimized(of: $0)) == true ? w.windowID : nil }
        })
    }

    /// Per-app AX message timeout (seconds): prevent an unresponsive process from blocking the batch (same policy as AXGeometryWriter.prepare).
    private static let messagingTimeoutPerApp: Float = 1.5

    private static func boolAttr(_ el: AXUIElement, _ name: String) -> Bool {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success,
              CFGetTypeID(v!) == CFBooleanGetTypeID() else { return false }
        return CFEqual(v!, kCFBooleanTrue)
    }

    private static func loadSym<T>(_ lib: String, _ name: String, as type: T.Type) -> T? {
        let h = lib.isEmpty ? dlopen(nil, RTLD_LAZY) : dlopen(lib, RTLD_LAZY)
        guard let hh = h, let p = dlsym(hh, name) else { return nil }
        return unsafeBitCast(p, to: type)
    }
}
