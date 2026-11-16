import Foundation
import Localization

// Pure snapshot summaries shared by restore prompts and preset details (display-presets §6.2/§5.3). Order
// displays by frame, left to right then top to bottom. Prefer metadata names, falling back to snapshot
// localizedName; duplicate names receive #n suffixes. Apps are distinct bundle IDs; windows include
// minimized windows. Each fullscreen app, stored on its Space rather than in windows, contributes one app
// and one window (§7.3).

/// Per-display app and window summary for restore prompts.
public struct PresetDisplaySummary: Equatable, Sendable {
    public let displayUUID: String
    public let displayName: String
    public let appCount: Int
    public let windowCount: Int

    /// Display name with counts, or an empty-window description.
    public var text: String { text(localization: L10n.current) }
    public func text(localization: Localization) -> String {
        let counts = windowCount > 0
            ? PresetText.count(appCount, kind: "app", localization: localization) + " · " + PresetText.count(windowCount, kind: "window", localization: localization)
            : localization.text("summary.noWindows", table: "Presets")
        return localization.format("summary.display", table: "Presets", displayName, counts)
    }
}

public enum PresetSummary {
    /// Per-display counts ordered from left to right.
    public static func displays(of snapshot: Snapshot, displays: [TopologyDisplayInfo]) -> [PresetDisplaySummary] {
        TopologyNaming.orderedDisplays(of: snapshot, displays: displays).map { uuid, name in
            let windows = snapshot.windows.filter { $0.displayUUID == uuid }
            let fullscreenApps = snapshot.spaces
                .filter { $0.displayUUID == uuid && $0.kind == .fullscreen }
                .compactMap(\.fullscreenAppBundleID)
            let apps = Set(windows.map(\.bundleID)).union(fullscreenApps)
            return PresetDisplaySummary(displayUUID: uuid, displayName: name,
                                        appCount: apps.count, windowCount: windows.count + fullscreenApps.count)
        }
    }
}

/// Totals for the entire preset, displayed in its summary row.
public struct PresetTotals: Equatable, Sendable {
    public let displayCount: Int
    public let appCount: Int
    public let windowCount: Int

    public init(displayCount: Int, appCount: Int, windowCount: Int) {
        self.displayCount = displayCount; self.appCount = appCount; self.windowCount = windowCount
    }

    /// Localized display, app and window totals.
    public var text: String { text(localization: L10n.current) }

    public func text(localization: Localization) -> String {
        [PresetText.count(displayCount, kind: "display", localization: localization),
         PresetText.count(appCount, kind: "app", localization: localization),
         PresetText.count(windowCount, kind: "window", localization: localization)].joined(separator: " · ")
    }
}

extension PresetSummary {
    /// Count snapshot displays, distinct apps across all displays (including fullscreen), and all
    /// windows (including minimized and one per fullscreen app). Same semantics as displays(of:),
    /// except app deduplication crosses displays.
    public static func totals(of snapshot: Snapshot) -> PresetTotals {
        let fullscreenApps = snapshot.spaces.filter { $0.kind == .fullscreen }.compactMap(\.fullscreenAppBundleID)
        return PresetTotals(displayCount: snapshot.topology.count,
                            appCount: Set(snapshot.windows.map(\.bundleID)).union(fullscreenApps).count,
                            windowCount: snapshot.windows.count + fullscreenApps.count)
    }
}

/// Missing user desktops on one display (spec §5.3). Extra windows merge into its final existing user
/// desktop; no new desktops are created. Matches UserDesktopMapping ordinal semantics.
public struct SpaceShortage: Equatable, Sendable {
    public let displayUUID: String
    public let displayName: String
    /// Positive number of user desktops missing from the current display.
    public let missingCount: Int

    /// Shared missing-desktop explanation for restore prompts and preset details.
    public var text: String { text(localization: L10n.current) }
    public func text(localization: Localization) -> String {
        localization.format("summary.shortage.\(missingCount == 1 ? "one" : "other")", table: "Presets", displayName, localization.number(Double(missingCount)))
    }
}

extension PresetSummary {
    /// Compare user-desktop counts only, ordered by display. Fullscreen Spaces are recreated during
    /// restore. A nil/empty live Space list is unavailable evidence, so show no guessed warning.
    public static func spaceShortages(of snapshot: Snapshot, displays: [TopologyDisplayInfo],
                                      currentSpaces: [SpaceEntry]?) -> [SpaceShortage] {
        guard let currentSpaces, !currentSpaces.isEmpty else { return [] }
        return TopologyNaming.orderedDisplays(of: snapshot, displays: displays).compactMap { uuid, name in
            let wanted = snapshot.spaces.filter { $0.displayUUID == uuid && $0.kind == .user }.count
            let present = currentSpaces.filter { $0.displayUUID == uuid && $0.kind == SpaceKind.user }.count
            guard wanted > present else { return nil }
            return SpaceShortage(displayUUID: uuid, displayName: name, missingCount: wanted - present)
        }
    }
}

/// Human-readable topology/display names: alias first, otherwise combined display names (spec §3.2).
public enum TopologyNaming {
    /// Prefer an alias; otherwise combine left-to-right display names, grouping duplicates as name ×n.
    public static func title(alias: String?, displays: [TopologyDisplayInfo], localization: Localization = L10n.current) -> String {
        if let alias, !alias.isEmpty { return alias }
        let names = displays.sorted { ($0.frame.x, $0.frame.y) < ($1.frame.x, $1.frame.y) }.map(\.name)
        guard !names.isEmpty else { return localization.text("arrangement.default", table: "Presets") }
        var groups: [(name: String, count: Int)] = []
        for name in names {
            if let index = groups.firstIndex(where: { $0.name == name }) {
                groups[index].count += 1
            } else {
                groups.append((name, 1))
            }
        }
        return groups.map { $0.count > 1 ? "\($0.name) ×\(localization.number(Double($0.count)))" : $0.name }.joined(separator: " + ")
    }

    /// Snapshot displays ordered left to right, with duplicate names suffixed #n.
    public static func orderedDisplays(of snapshot: Snapshot,
                                       displays: [TopologyDisplayInfo]) -> [(uuid: String, name: String)] {
        let ordered = snapshot.topology.sorted {
            ($0.frame.x, $0.frame.y) < ($1.frame.x, $1.frame.y)
        }
        let names = ordered.map { screen in
            displays.first { $0.uuid == screen.uuid }?.name ?? screen.localizedName
        }
        return zip(ordered, disambiguated(names)).map { ($0.uuid, $1) }
    }

    /// Suffix repeated names #1, #2, etc. in encounter order; leave unique names unchanged,
    /// consistently across diagrams and detail cards.
    public static func disambiguated(_ names: [String]) -> [String] {
        var seen: [String: Int] = [:]
        return names.map { name in
            guard names.filter({ $0 == name }).count > 1 else { return name }
            seen[name, default: 0] += 1
            return "\(name) #\(seen[name]!)"
        }
    }
}

/// Shared Preset presentation vocabulary; quantities follow the region, grammar follows the language.
public enum PresetText {
    public static func count(_ value: Int, kind: String, localization: Localization = L10n.current) -> String {
        localization.format("count.\(kind).\(value == 1 ? "one" : "other")", table: "Presets",
                            localization.number(Double(value)))
    }
}

/// Equatable presentation context for value states without capturing a mutable process preference.
public struct PresetLocalization: Equatable, Sendable {
    private let language: String
    private let region: Locale
    public init(_ localization: Localization = L10n.current) {
        language = localization.language.rawValue
        region = localization.region
    }
    public var value: Localization {
        Localization(language: Language(rawValue: language) ?? .english, region: region)
    }
}
