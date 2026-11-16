import Localization
import AppKit
import CoreGraphics
import Darwin
import Foundation
import Core
import SpaceAdapter

L10n.initialize()

// This read-only probe also verifies resources in a relocated application bundle.
if CommandLine.arguments.contains("--localization-check") {
    print("\(L10n.current.language.rawValue): \(L10n.tr("title", table: "Language"))")
    print(Localization.resources.bundleURL.path)
    exit(0)
}

// VerifyCLI selects a baseline, samples live state and renders Core.VerifyComparer verdicts.
// Run from an authorized terminal to inherit its TCC access. Exit codes remain:
// 0 = report produced, 2 = usage/baseline/snapshot error, 3 = missing permissions.
private var usage: String { L10n.tr("usage", table: "VerifyCLI") }
private func text(_ key: String) -> String { L10n.tr(key, table: "VerifyCLI") }

// MARK: - Private API loading with dlsym; no link-time dependency

private func loadSym<T>(_ lib: String, _ name: String, as type: T.Type) -> T? {
    let h = lib.isEmpty ? dlopen(nil, RTLD_LAZY) : dlopen(lib, RTLD_LAZY)
    guard let hh = h, let p = dlsym(hh, name) else { return nil }
    return unsafeBitCast(p, to: type)
}

private typealias AXGetWindowFn = @convention(c) (AXUIElement, UnsafeMutablePointer<UInt32>) -> AXError
private let axGetWindow: AXGetWindowFn? = [
    "/System/Library/PrivateFrameworks/HIServices.framework/HIServices",
    "/System/Library/Frameworks/ApplicationServices.framework/ApplicationServices",
    "",
].lazy.compactMap { loadSym($0, "_AXUIElementGetWindow", as: AXGetWindowFn.self) }.first

// MARK: - AX helpers

private func axAttr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
    var v: CFTypeRef?
    return AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success ? v : nil
}
private func axWindows(_ app: AXUIElement) -> [AXUIElement] {
    guard let v = axAttr(app, "AXWindows") else { return [] }
    return (v as! NSArray).compactMap { el -> AXUIElement? in (el as! AXUIElement) }  // Parentheses silence the forced-downcast-in-optional warning.
}
private func axTitle(_ el: AXUIElement) -> String { axAttr(el, "AXTitle") as? String ?? "" }
private func axBoolAttr(_ el: AXUIElement, _ name: String) -> Bool {
    guard let v = axAttr(el, name) else { return false }
    return CFGetTypeID(v) == CFBooleanGetTypeID() && CFEqual(v as CFTypeRef, kCFBooleanTrue)
}
private func axPoint(_ el: AXUIElement) -> CGPoint? {
    guard let v = axAttr(el, "AXPosition"), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var p = CGPoint.zero
    return AXValueGetValue(v as! AXValue, .cgPoint, &p) ? p : nil
}
private func axSize(_ el: AXUIElement) -> CGSize? {
    guard let v = axAttr(el, "AXSize"), CFGetTypeID(v) == AXValueGetTypeID() else { return nil }
    var s = CGSize.zero
    return AXValueGetValue(v as! AXValue, .cgSize, &s) ? s : nil
}

/// AX metadata for one live window, keyed by CG window ID.
private struct AxWindowInfo {
    let title: String
    let minimized: Bool
}

/// Pair accessible applications’ AXWindows using _AXUIElementGetWindow (spike 05).
private func axWindowsByCGWindowID() -> [UInt32: AxWindowInfo] {
    guard axGetWindow != nil else { return [:] }
    var out: [UInt32: AxWindowInfo] = [:]
    for app in NSWorkspace.shared.runningApplications
    where app.processIdentifier > 0 && app.activationPolicy != .prohibited {
        let appEl = AXUIElementCreateApplication(app.processIdentifier)
        for w in axWindows(appEl) {
            var wid: UInt32 = 0
            guard axGetWindow?(w, &wid) == .success, wid != 0 else { continue }
            let minimized = axBoolAttr(w, "AXMinimized")
            out[wid] = AxWindowInfo(title: axTitle(w), minimized: minimized)
        }
    }
    return out
}

// MARK: - Baseline loading

/// Snapshot read failures exit with usage status 2.
private func loadSnapshotFile(_ path: String) -> Snapshot {
    let snapshotURL = URL(fileURLWithPath: path)
    guard FileManager.default.fileExists(atPath: snapshotURL.path) else {
        fputs("verify: \(L10n.format("missingSnapshot", table: "VerifyCLI", snapshotURL.path))\n", stderr)
        exit(2)
    }
    do {
        return try Snapshot.decode(from: Data(contentsOf: snapshotURL))
    } catch SnapshotSchemaError.unsupportedVersion(let found, let supported) {
        fputs("verify: \(text("unsupportedSnapshot")) (found=\(found) supported=\(supported)): \(snapshotURL.path)\n", stderr)
        exit(2)
    } catch SnapshotSchemaError.invalidVersion(let found) {
        fputs("verify: \(text("invalidSnapshotVersion")) (version=\(found)): \(snapshotURL.path)\n", stderr)
        exit(2)
    } catch {
        fputs("verify: \(text("snapshotDecodeFailed"))（\((error as? DecodingError).map(String.init(describing:)) ?? "\(error)")）：\(snapshotURL.path)\n", stderr)
        exit(2)
    }
}

// MARK: - main

func main() {
    let args = CommandLine.arguments.dropFirst()
    if args.contains("--help") || args.contains("-h") {
        print(L10n.tr("verifyHelp", table: "Language"))
        print(usage)
        exit(0)
    }
    let baseline: VerifyBaseline
    do {
        baseline = try VerifyBaseline.parse(Array(args))
    } catch let error as VerifyBaselineError {
        fputs("verify: \(error.message)\n\(usage)\n", stderr)
        exit(2)
    } catch {
        fputs("verify: \(error)\n", stderr)
        exit(2)
    }

    // Resolve the baseline before TCC checks; missing baselines always exit with status 2.
    let displays = Displays.active()
    guard !displays.isEmpty else {
        fputs("verify: \(text("noDisplays"))\n", stderr)
        exit(2)
    }
    let topology = ObservedTopology.current()
    let snapshot: Snapshot
    let baselineLabel: String
    switch baseline {
    case .snapshotFile(let path):
        snapshot = loadSnapshotFile(path)
        baselineLabel = "\(text("snapshotFile")) \(URL(fileURLWithPath: path).path)"
    case .lastRestored, .preset:
        do {
            let preset = try baseline.resolvePreset(in: PresetStore(directory: PresetStore.defaultDirectory),
                                                    topology: topology)
            snapshot = preset.snapshot
            let kind = baseline == .lastRestored ? text("lastRestoredPreset") : text("preset")
            baselineLabel = "\(kind)「\(preset.name)」 id=\(preset.id) savedAt=\(ISO8601DateFormatter().string(from: preset.savedAt))"
        } catch let error as VerifyBaselineError {
            fputs("verify: \(error.message)\n", stderr)
            exit(2)
        } catch {
            fputs("verify: \(error)\n", stderr)
            exit(2)
        }
    }

    // An authorized host terminal supplies TCC access; report missing permissions explicitly.
    let axOk = AXIsProcessTrusted()
    let screenOk = CGPreflightScreenCaptureAccess()
    guard axOk, screenOk else {
        fputs("""
        verify: \(text("missingPermissions"))
          \(text("accessibility")): \(axOk ? "✓" : "✗")
          \(text("screenRecording")): \(screenOk ? "✓" : "✗")
        \(text("enablePermissions"))
        \(text("accessibility")): x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility
        \(text("screenRecording")): x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture

        """, stderr)
        exit(3)
    }

    // SLS Space data supports Display Ownership and Space ownership (L2) checks.
    // Missing authorization/symbols degrade to frame-based display ownership and unchecked Spaces.
    let adapter = SpaceAdapter()
    var spaceIDByWindow: [UInt32: Int64]?
    var spaceEntries: [SpaceEntry] = []
    if let byWindow = try? adapter.spaceIDsByWindowID(),
       let entries = try? adapter.managedSpaces() {
        spaceIDByWindow = byWindow
        spaceEntries = entries
    }
    let slsAvailable = spaceIDByWindow != nil

    // Sample through the same CG and LiveWindowSet definitions used by snapshot and restoration.
    // AX pairing supplies title fallback and minimized state for the shared window set.
    let cgWindows = CGWindowListEnumerator().sample()
    let axByWid = axWindowsByCGWindowID()
    let members = LiveWindowSet.collect(
        samples: cgWindows, displays: displays, spaceIDByWindow: spaceIDByWindow, spaceEntries: spaceEntries,
        orderedOut: { adapter.orderedOutWindowIDs(among: $0) },
        minimized: { Set($0.map(\.windowID).filter { axByWid[$0]?.minimized == true }) })
    var liveWindows: [LiveWindow] = []
    var displayUUIDByWindowID: [UInt32: String] = [:]
    var spaceEntryByWindowID: [UInt32: SpaceEntry] = [:]
    for member in members {
        let lw = member.window, wid = lw.sample.windowID
        let title = lw.sample.title ?? axByWid[wid]?.title ?? ""
        liveWindows.append(LiveWindow(cgWindowID: wid, bundleID: lw.sample.bundleID, title: title,
                                      x: lw.x, y: lw.y, w: lw.w, h: lw.h,
                                      minimized: member.minimized))
        displayUUIDByWindowID[wid] = lw.display.uuid
        spaceEntryByWindowID[wid] = lw.space
    }

    // Core comparison shares ConservativeMatcher with restoration (spec §7.1, 08 #1).
    let results = VerifyComparer.compare(snapshot: snapshot, liveWindows: liveWindows,
                                         displayUUIDByWindowID: displayUUIDByWindowID,
                                         spaceEntryByWindowID: spaceEntryByWindowID,
                                         liveSpaces: spaceEntries)
    let report = VerifyReport(localization: L10n.current).lines(
        snapshot: snapshot, baselineLabel: baselineLabel,
        topologyKey: topology.isMirrored ? L10n.tr("mirrored", table: "VerifyCLI") : topology.identity.key,
        displayCount: displays.count, cgWindowCount: cgWindows.count, axWindowCount: axByWid.count,
        slsAvailable: slsAvailable, results: results, liveWindows: liveWindows,
        displayUUIDByWindowID: displayUUIDByWindowID, spaceEntryByWindowID: spaceEntryByWindowID)
    report.forEach { print($0) }
    exit(0)
}

main()
