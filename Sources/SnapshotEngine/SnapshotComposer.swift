import Core
import CoreGraphics
import Foundation

// SnapshotComposer.swift — snapshot content mapping (spec §7.3). Runs only for one-shot capture (SnapshotEngine.capture).
// Rules:
//   - Snapshot window set + minimized: Core.LiveWindowSet (shared with restore live state and VerifyCLI: exclude no-Space /
//     multi-Space sticky windows and ordered-out hidden windows that are not minimized; mark ordered-out minimized windows as minimized).
//   - Window → displayUUID + proportional geometry: Core.LiveWindowLocator (Space's display takes precedence, frame fallback without Space;
//     exclude windows whose owning display has no stable UUID).
//   - Window → spaceIndex: Core/Seams SpaceProviding seam (spaceIDsByWindowID → SpaceEntry.index);
//     when Space data is unavailable, degrade to spaces=[], spaceIndex=1 (geometry restoration still works, spec §8.5 Degradation Ladder).
//   - Windows whose Space kind is fullscreen are excluded from windows; record their bundle in that Space's fullscreenAppBundleID
//     (spec §7.3: fullscreen apps belong to Spaces, not windows; SLS rules, no AX reads or bounds comparisons).
//   - Sibling Order: rank same-app, same-title windows by normalized y, then x (reuse Core/ConservativeMatch rules,
//     consistent with verify's live side).

/// Snapshot geometry override (target for deferred geometry writes; normalized proportions, same as snapshot).
public struct WindowGeometryOverride: Equatable, Sendable {
    public let displayUUID: String
    public let x: Double, y: Double, w: Double, h: Double

    public init(displayUUID: String, x: Double, y: Double, w: Double, h: Double) {
        self.displayUUID = displayUUID
        self.x = x; self.y = y; self.w = w; self.h = h
    }
}

/// Deferred geometry port (production = RestoreEngine.DeferredGeometry; SnapshotEngine does not depend on RestoreEngine).
public protocol DeferredGeometryPort: AnyObject, Sendable {
    /// Snapshot geometry overrides for pending windows (windowID → target geometry).
    func geometryOverrides() -> [UInt32: WindowGeometryOverride]
}

public struct SnapshotComposer: Sendable {
    private let spaces: SpaceProviding?
    private let ax: WindowAXProbing

    public init(spaces: SpaceProviding?, ax: WindowAXProbing) {
        self.spaces = spaces
        self.ax = ax
    }

    /// Compose schema v1 snapshot (pure mapping; caller owns storage).
    /// geometryOverrides: windows awaiting deferred geometry writes (windowID → target geometry); on the same display, record the target:
    /// live geometry is an intermediate macOS state (e.g. height reduced to avoid Dock); recording it would freeze it as the next restore target (measured 11-03).
    public func compose(sample: [CGWindowSample], displays: [Displays.Info], capturedAt: Date,
                        geometryOverrides: [UInt32: WindowGeometryOverride] = [:]) -> Snapshot {
        let entries = loadSpaceEntries()
        let members = LiveWindowSet.collect(
            samples: sample.filter { !$0.bundleID.isEmpty }, displays: displays,
            spaceIDByWindow: loadSpaceIDsByWindow(), spaceEntries: entries,
            orderedOut: { ids in spaces?.orderedOutWindowIDs(among: ids) },
            minimized: { ax.minimizedWindowIDs($0) })

        var fullscreenBySpaceID: [Int64: String] = [:]
        struct Draft: SiblingSortable {
            let sessionIdentity: WindowSessionIdentity?
            let bundleID: String
            let title: String
            let displayUUID: String
            let spaceIndex: Int
            let x: Double, y: Double, w: Double, h: Double
            let minimized: Bool
        }
        var drafts: [Draft] = []

        for member in members {
            let lw = member.window
            let window = lw.sample, display = lw.display, entry = lw.space
            if let entry, entry.kind == SpaceKind.fullscreen {
                // Fullscreen app: window's Space kind is fullscreen (SLS rules, independent of bounds/AX; companion toolbars included);
                // record it on the Space (spec §7.3), not in windows; retain only the first among multiple windows on one Space.
                if fullscreenBySpaceID[entry.spaceID] == nil { fullscreenBySpaceID[entry.spaceID] = window.bundleID }
                continue
            }
            // Pending windows: override geometry only after reaching the target display (Display Ownership remains live; never fabricate placement).
            let override = geometryOverrides[window.windowID].flatMap { $0.displayUUID == display.uuid ? $0 : nil }
            drafts.append(Draft(
                sessionIdentity: window.sessionIdentity,
                bundleID: window.bundleID,
                title: window.title ?? "",
                displayUUID: display.uuid ?? "",
                spaceIndex: entry?.index ?? 1,
                x: override.map { LiveWindowLocator.clampRatio($0.x) } ?? lw.x,
                y: override.map { LiveWindowLocator.clampRatio($0.y) } ?? lw.y,
                w: override.map { LiveWindowLocator.clampRatio($0.w) } ?? lw.w,
                h: override.map { LiveWindowLocator.clampRatio($0.h) } ?? lw.h,
                minimized: member.minimized))
        }

        // Sibling Order: same sorting as ConservativeMatcher's live side (y then x, normalized coordinates).
        var windows: [SnapshotWindow] = []
        var grouped: [String: [Draft]] = [:]
        for draft in drafts {
            grouped["\(draft.bundleID)\u{1}\(draft.title)", default: []].append(draft)
        }
        for (_, members) in grouped {
            for (rank, draft) in ConservativeMatcher.siblingOrder(members).enumerated() {
                windows.append(SnapshotWindow(
                    bundleID: draft.bundleID, title: draft.title, siblingIndex: rank,
                    displayUUID: draft.displayUUID, spaceIndex: draft.spaceIndex,
                    x: draft.x, y: draft.y, w: draft.w, h: draft.h, minimized: draft.minimized,
                    sessionIdentity: draft.sessionIdentity))
            }
        }
        windows.sort { ($0.bundleID, $0.title, $0.siblingIndex) < ($1.bundleID, $1.title, $1.siblingIndex) }

        var snapshotSpaces = entries.map { entry -> SnapshotSpace in
            let isFullscreen = entry.kind == SpaceKind.fullscreen
            return SnapshotSpace(
                displayUUID: entry.displayUUID, index: entry.index,
                kind: isFullscreen ? .fullscreen : .user,
                fullscreenAppBundleID: isFullscreen ? fullscreenBySpaceID[entry.spaceID] : nil)
        }
        snapshotSpaces.sort { ($0.displayUUID, $0.index) < ($1.displayUUID, $1.index) }

        return Snapshot(capturedAt: capturedAt,
                        topology: topologyEntries(displays),
                        spaces: snapshotSpaces,
                        windows: windows)
    }

    // MARK: Internals

    /// Space data unavailable → degrade to empty (spaces=[], spaceIndex=1; geometry layer unaffected).
    private func loadSpaceEntries() -> [SpaceEntry] {
        guard let spaces else { return [] }
        do { return try spaces.managedSpaces() }
        catch { return [] }
    }

    /// nil = Space data unavailable (LiveWindowSet then does not exclude by ownership).
    private func loadSpaceIDsByWindow() -> [UInt32: Int64]? {
        guard let spaces else { return nil }
        return try? spaces.spaceIDsByWindowID()
    }

    /// Topology entry: stable UUID + full CGDisplayBounds + captured rotation (spec §7.2/§7.3).
    /// localizedName shares the topology presentation source (Displays.localizedName: prefer NSScreen.localizedName).
    private func topologyEntries(_ displays: [Displays.Info]) -> [TopologyDisplay] {
        displays.map { info in
            TopologyDisplay(
                uuid: info.uuid ?? "",
                localizedName: Displays.localizedName(for: info.id),
                frame: SnapshotDisplayFrame(x: Double(info.bounds.origin.x), y: Double(info.bounds.origin.y),
                                            w: Double(info.bounds.width), h: Double(info.bounds.height)),
                orientation: Displays.rotation(for: info.id))
        }
    }
}
