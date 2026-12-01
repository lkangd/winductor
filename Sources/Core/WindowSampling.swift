import AppKit
import CoreGraphics
import CryptoKit
import Foundation

// WindowSampling.swift — CG window sampling (spec §7.5). Shared by one-shot capture (SnapshotComposer), restore live collection,
// and VerifyCLI live enumeration (verify must enumerate using the same rules as the engine's snapshots).
// Sampling itself performs zero AX calls (WindowAXProbing probes separately on demand): this file calls no AX API, reading only
// CGWindowListCopyWindowInfo(.optionAll) (kCGWindowName is returned at no additional call cost);
// AppKit provides bundle ID fallback, app launch dates and hidden state.
// Candidate filtering rules:
//   layer == 0, windowID ≠ 0, side length ≥ 40px (exclude auxiliary windows; spike 05: cmuxterm 24×24 excluded),
//   bundleID from CG dictionary, then NSRunningApplication(pid) fallback; exclude empty bundleID.
// Sampling applies only cheap filters; Core.LiveWindowSet excludes ghost windows (no Space / ordered out), requiring SLS/AX.

/// Opaque hints for one lifetime of the owning process. Presets never store raw PIDs or CGWindowIDs.
public struct WindowSessionIdentity: Codable, Equatable, Sendable {
    let process: Data
    private let window: Data

    init?(pid: Int32, launchDate: Date?, windowID: UInt32) {
        guard let launchDate, pid > 0, windowID != 0 else { return nil }
        let instance = "\(pid):\(launchDate.timeIntervalSinceReferenceDate.bitPattern)"
        process = Data(SHA256.hash(data: Data(instance.utf8)))
        window = Data(SHA256.hash(data: Data("\(instance):\(windowID)".utf8)))
    }
}

/// Cheap sample of one candidate window (one CGWindowListCopyWindowInfo call per batch, no AX).
public struct CGWindowSample: Equatable, Sendable {
    public let windowID: UInt32
    public let pid: Int32
    public let bundleID: String
    /// kCGWindowName; nil without Screen Recording permission.
    public let title: String?
    /// Global-coordinate bounds (kCGWindowBounds).
    public let bounds: CGRect
    /// kCGWindowIsOnscreen: false for minimized/other-Space windows (missing key = false).
    public let isOnscreen: Bool
    /// Owning app is hidden (⌘H, NSRunningApplication.isHidden): its windows may be ordered out; retain as normal windows.
    public let appHidden: Bool
    public let sessionIdentity: WindowSessionIdentity?

    public init(windowID: UInt32, pid: Int32, bundleID: String, title: String?,
                bounds: CGRect, isOnscreen: Bool, appHidden: Bool = false, launchDate: Date? = nil) {
        self.windowID = windowID; self.pid = pid; self.bundleID = bundleID
        self.title = title; self.bounds = bounds; self.isOnscreen = isOnscreen
        self.appHidden = appHidden
        self.sessionIdentity = WindowSessionIdentity(pid: pid, launchDate: launchDate, windowID: windowID)
    }
}

/// Window sampling source seam: default CGWindowList implementation; tests inject fakes (ticket requirement: unit tests with injected fakes).
/// Implementation contract: CG reads only, no AX calls (structural zero-AX sampling constraint; AX probes run separately on demand).
public protocol WindowEnumerating: Sendable {
    func sample() -> [CGWindowSample]
}

/// Default sampler: CGWindowListCopyWindowInfo(.optionAll) → candidate filtering (see file header).
public struct CGWindowListEnumerator: WindowEnumerating {
    /// Side-length cutoff for auxiliary windows (px, measured in spike 05).
    public static let minWindowEdge: Double = 40

    public init() {}

    // Bundle ID key in CGWindowList dictionaries (not exported by SDK; observed in returned dictionaries on macOS 15).
    private static let bundleIDKey = "kCGWindowBundleID"

    public func sample() -> [CGWindowSample] {
        let raw = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
        let apps = NSWorkspace.shared.runningApplications
        let hidden = Set(apps.filter(\.isHidden).map(\.processIdentifier))
        var launchDates = [Int32: Date]()
        for app in apps { launchDates[app.processIdentifier] = app.launchDate }
        return Self.sample(from: raw, hiddenPIDs: hidden, launchDates: launchDates)
    }

    /// Pure core of sample() (raw = CGWindowListCopyWindowInfo dictionaries; hiddenPIDs = hidden app pids).
    static func sample(from raw: [[String: Any]], hiddenPIDs: Set<Int32>,
                       launchDates: [Int32: Date] = [:]) -> [CGWindowSample] {
        var out: [CGWindowSample] = []
        for dict in raw {
            let layer = (dict[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            guard layer == 0 else { continue }
            guard let wid = (dict[kCGWindowNumber as String] as? NSNumber)?.uint32Value, wid != 0 else { continue }
            guard let boundsDict = dict[kCGWindowBounds as String] as? NSDictionary else { continue }
            var bounds = CGRect.zero
            guard CGRectMakeWithDictionaryRepresentation(boundsDict as CFDictionary, &bounds),
                  bounds.width >= Self.minWindowEdge,
                  bounds.height >= Self.minWindowEdge else { continue }
            let pid = (dict[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value ?? 0
            var bundleID = dict[Self.bundleIDKey as String] as? String ?? ""
            if bundleID.isEmpty, let app = NSRunningApplication(processIdentifier: pid) {
                bundleID = app.bundleIdentifier ?? ""
            }
            guard !bundleID.isEmpty else { continue }
            let title = dict[kCGWindowName as String] as? String
            // Key exists only for truly onscreen windows (measured: 8 of 376 layer-0 windows had it, all true); absent key = offscreen.
            let onscreen = (dict[kCGWindowIsOnscreen as String] as? Bool) ?? false
            out.append(CGWindowSample(windowID: wid, pid: pid, bundleID: bundleID,
                                      title: title, bounds: bounds, isOnscreen: onscreen,
                                      appHidden: hiddenPIDs.contains(pid), launchDate: launchDates[pid]))
        }
        return out
    }
}
