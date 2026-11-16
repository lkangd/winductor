import AppKit
import ApplicationServices
import CoreGraphics
import Foundation

// AXFacade.swift — AX facade (owned by ticket 13, spec §10.1).
// Responsibilities: read/write AXPosition / AXSize / AXMinimized / AXFullScreen,
// and pair _AXUIElementGetWindow (three-level dlsym fallback, as validated in spike 05).
// Error discipline: missing Accessibility permission (AXError.apiDisabled) returns an explicit error, never a crash.

/// Explicit AX operation errors (spec §10.2: missing permission must not crash).
public enum AXFacadeError: Error, Equatable, Sendable {
    /// Accessibility permission is missing (AXError.apiDisabled).
    case apiDisabled
    /// System failure (AXError.cannotComplete, often when the target app is busy/suspended).
    case cannotComplete
    /// Unsupported element or attribute (AXError.attributeUnsupported / .noAttribute / .noValue).
    case elementUnsupported
    /// Element is no longer valid (AXError.elementInvalid / .cannotComplete when a window closes).
    case elementInvalid
    /// Other raw AXError code.
    case failure(code: Int32)
}

public enum AXFacade {
    // MARK: - _AXUIElementGetWindow pairing (stable private path, spec §5.1: measured 29/29)

    private typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError

    /// Three-level dlsym fallback (as in the spike: HIServices → ApplicationServices → main executable image).
    private static let getWindowFn: AXGetWindowFn? = {
        let libs = [
            "/System/Library/PrivateFrameworks/HIServices.framework/HIServices",
            "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
            "",
        ]
        for lib in libs {
            let h = lib.isEmpty ? dlopen(nil, RTLD_LAZY) : dlopen(lib, RTLD_LAZY)
            guard let hh = h, let p = dlsym(hh, "_AXUIElementGetWindow") else { continue }
            return unsafeBitCast(p, to: AXGetWindowFn.self)
        }
        return nil
    }()

    /// Whether Accessibility permission is granted (all reads/writes throw apiDisabled otherwise).
    public static func isProcessTrusted() -> Bool { AXIsProcessTrusted() }

    /// Whether _AXUIElementGetWindow can be loaded (startup probe for pairing capability).
    public static func isPairingAvailable() -> Bool { getWindowFn != nil }

    /// AXUIElement → CGWindowID (kCGWindowNumber). Throws an explicit error on failure.
    public static func windowID(of element: AXUIElement) throws -> UInt32 {
        guard let f = getWindowFn else { throw AXFacadeError.elementUnsupported }
        var wid: UInt32 = 0
        let err = f(element, &wid)
        guard err == .success else { throw map(err) }
        return wid
    }

    // MARK: - Element enumeration

    /// All AX window elements of an app (AXWindows attribute).
    /// messagingTimeout: set on the app element used for this query (applies only to that element object).
    public static func windows(ofApplication pid: pid_t, messagingTimeout: Float? = nil) throws -> [AXUIElement] {
        let app = AXUIElementCreateApplication(pid)
        if let t = messagingTimeout { AXUIElementSetMessagingTimeout(app, t) }
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(app, "AXWindows" as CFString, &value)
        guard err == .success else { throw map(err) }
        guard let array = value as? NSArray else { throw AXFacadeError.elementUnsupported }
        return array.map { $0 as! AXUIElement }
    }

    /// Reverse lookup CGWindowID → AX element (pair running apps; returns nil for AX-invisible background fullscreen windows, measured in spike #4).
    public static func findWindow(withWindowID wid: UInt32) -> AXUIElement? {
        // First query only the app identified by CG owner pid (full traversal encountered unresponsive WebKit processes, each costing 1.5s, ~4.7s total);
        // fall back to full traversal only if CG cannot identify the owner.
        if let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], CGWindowID(wid)) as? [[String: Any]],
           let pid = info.first?[kCGWindowOwnerPID as String] as? pid_t {
            guard let wins = try? windows(ofApplication: pid, messagingTimeout: 1.5) else { return nil }
            return wins.first { (try? windowID(of: $0)) == wid }
        }
        for app in NSWorkspace.shared.runningApplications
        where app.processIdentifier > 0 && app.activationPolicy != .prohibited {
            guard let wins = try? windows(ofApplication: app.processIdentifier) else { continue }
            for w in wins where (try? windowID(of: w)) == wid { return w }
        }
        return nil
    }

    /// Build a windowID → AX element index in one traversal (L1 batch placement; per-window full traversal measured 105s, indexing reduced it to seconds).
    /// pids: query only these processes (nil = all running apps). Full traversal encounters unresponsive helpers such as WebKit,
    /// consistently costing prepare 4.6–5.4s (four log runs on 11-03); callers narrow by CG owner pid.
    /// timeoutPerApp: message timeout in seconds on each app element, so one stalled app cannot block the entire round.
    /// Query pids concurrently (AX reads across apps are independent); total bound ≈ one app timeout.
    /// indexedPIDs = processes whose AXWindows read succeeded: CG windows absent from windows are non-AX windows (Chrome bubbles/info bars
    /// and other auxiliary strips, measured 363×89 and 1920×46); geometry writes will fail, so callers may give up without another reverse lookup.
    public static func makeWindowIndex(pids: Set<pid_t>? = nil, timeoutPerApp: Float? = nil)
        -> (windows: [UInt32: AXUIElement], indexedPIDs: Set<pid_t>) {
        let targets = pids.map(Array.init) ?? NSWorkspace.shared.runningApplications
            .filter { $0.processIdentifier > 0 && $0.activationPolicy != .prohibited }
            .map(\.processIdentifier)
        let lock = NSLock()
        var index: [UInt32: AXUIElement] = [:]
        var indexed = Set<pid_t>()
        DispatchQueue.concurrentPerform(iterations: targets.count) { i in
            // Pass the timeout through windows(ofApplication:): it applies only to the app element object on which it is set.
            guard let wins = try? windows(ofApplication: targets[i], messagingTimeout: timeoutPerApp) else { return }
            var local: [UInt32: AXUIElement] = [:]
            for w in wins {
                if let wid = try? windowID(of: w) { local[wid] = w }
            }
            lock.lock(); index.merge(local) { a, _ in a }; indexed.insert(targets[i]); lock.unlock()
        }
        return (index, indexed)
    }

    /// windowID → CG owner pid (one CGWindowList read); windows with unknown owners are omitted.
    public static func owners(of windowIDs: [UInt32]) -> [UInt32: pid_t] {
        let info = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        return owners(of: windowIDs, in: info)
    }

    /// Pure core of owners (windowInfo = CGWindowListCopyWindowInfo dictionary array).
    public static func owners(of windowIDs: [UInt32], in windowInfo: [[String: Any]]) -> [UInt32: pid_t] {
        let wanted = Set(windowIDs)
        var out: [UInt32: pid_t] = [:]
        for dict in windowInfo {
            guard let wid = (dict[kCGWindowNumber as String] as? NSNumber)?.uint32Value, wanted.contains(wid),
                  let pid = (dict[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0 else { continue }
            out[wid] = pid
        }
        return out
    }

    // MARK: - Geometry reads/writes (AXPosition / AXSize)

    public static func position(of element: AXUIElement) throws -> CGPoint {
        try axValue(element, attribute: "AXPosition", type: .cgPoint)
    }

    public static func setPosition(_ element: AXUIElement, _ point: CGPoint) throws {
        var p = point
        guard let v = AXValueCreate(.cgPoint, &p) else { throw AXFacadeError.elementUnsupported }
        try set(element, attribute: "AXPosition", value: v)
    }

    public static func size(of element: AXUIElement) throws -> CGSize {
        try axValue(element, attribute: "AXSize", type: .cgSize)
    }

    public static func setSize(_ element: AXUIElement, _ size: CGSize) throws {
        var s = size
        guard let v = AXValueCreate(.cgSize, &s) else { throw AXFacadeError.elementUnsupported }
        try set(element, attribute: "AXSize", value: v)
    }

    // MARK: - State reads/writes (AXMinimized / AXFullScreen)

    public static func isMinimized(of element: AXUIElement) throws -> Bool {
        try boolAttribute(element, attribute: "AXMinimized")
    }

    public static func setMinimized(_ element: AXUIElement, _ minimized: Bool) throws {
        try setBool(element, attribute: "AXMinimized", value: minimized)
    }

    public static func isFullScreen(of element: AXUIElement) throws -> Bool {
        try boolAttribute(element, attribute: "AXFullScreen")
    }

    public static func setFullScreen(_ element: AXUIElement, _ fullScreen: Bool) throws {
        try setBool(element, attribute: "AXFullScreen", value: fullScreen)
    }

    // MARK: - Internal helpers

    private static func copy(_ element: AXUIElement, attribute: String) throws -> CFTypeRef {
        var value: CFTypeRef?
        let err = AXUIElementCopyAttributeValue(element, attribute as CFString, &value)
        guard err == .success else { throw map(err) }
        return try value ?? { throw AXFacadeError.elementUnsupported }()
    }

    private static func set(_ element: AXUIElement, attribute: String, value: CFTypeRef) throws {
        let err = AXUIElementSetAttributeValue(element, attribute as CFString, value)
        guard err == .success else { throw map(err) }
    }

    private static func boolAttribute(_ element: AXUIElement, attribute: String) throws -> Bool {
        let v = try copy(element, attribute: attribute)
        guard CFGetTypeID(v) == CFBooleanGetTypeID() else { throw AXFacadeError.elementUnsupported }
        return CFEqual(v, kCFBooleanTrue)
    }

    private static func setBool(_ element: AXUIElement, attribute: String, value: Bool) throws {
        try set(element, attribute: attribute, value: value ? kCFBooleanTrue : kCFBooleanFalse)
    }

    private static func axValue(_ element: AXUIElement, attribute: String, type: AXValueType) throws -> CGPoint {
        let v = try copy(element, attribute: attribute)
        guard CFGetTypeID(v) == AXValueGetTypeID() else { throw AXFacadeError.elementUnsupported }
        var out = CGPoint.zero
        guard AXValueGetValue(v as! AXValue, type, &out) else { throw AXFacadeError.elementUnsupported }
        return out
    }

    private static func axValue(_ element: AXUIElement, attribute: String, type: AXValueType) throws -> CGSize {
        let v = try copy(element, attribute: attribute)
        guard CFGetTypeID(v) == AXValueGetTypeID() else { throw AXFacadeError.elementUnsupported }
        var out = CGSize.zero
        guard AXValueGetValue(v as! AXValue, type, &out) else { throw AXFacadeError.elementUnsupported }
        return out
    }

    private static func map(_ err: AXError) -> AXFacadeError {
        switch err {
        case .success: return .failure(code: AXError.success.rawValue)
        case .apiDisabled: return .apiDisabled
        case .cannotComplete: return .cannotComplete
        case .invalidUIElement, .invalidUIElementObserver: return .elementInvalid
        case .attributeUnsupported, .noValue, .actionUnsupported, .parameterizedAttributeUnsupported, .notImplemented:
            return .elementUnsupported
        default: return .failure(code: err.rawValue)
        }
    }
}
