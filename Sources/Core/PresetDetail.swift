import Foundation
import Localization

// Derive the Display → Space → App tree for expanded presets (display-presets 08; ui-refactor §5.4). Pure
// computation shares display ordering/naming with restore summaries. Spaces sort by index; only user
// desktops consume ordinals. Fullscreen apps come from Space records and count as one window. Group other
// windows by bundle ID, including minimized windows; retain unrecorded Space indices so no windows
// disappear.

/// An app within a Space.
public struct PresetDetailApp: Equatable, Sendable {
    var presentation = PresetLocalization()
    private var localization: Localization { presentation.value }
    public let bundleID: String
    public let name: String
    /// Window count, including minimized windows.
    public let windowCount: Int
    public let minimizedCount: Int

    /// App name and localized window/minimized counts.
    public var text: String {
        let minimized = minimizedCount > 0 ? localization.format("detail.minimized", table: "Presets", PresetText.count(minimizedCount, kind: "minimized", localization: localization)) : ""
        return localization.format("detail.app", table: "Presets", name, PresetText.count(windowCount, kind: "window", localization: localization), minimized)
    }

    /// Compact window count; omitted for a single window.
    public var windowCountText: String? {
        windowCount > 1 ? "×\(localization.number(Double(windowCount)))" : nil
    }

    /// Minimized count; omitted when zero.
    public var minimizedText: String? {
        minimizedCount > 0 ? PresetText.count(minimizedCount, kind: "minimized", localization: localization) : nil
    }
}

/// A Space on a display.
public struct PresetDetailSpace: Equatable, Sendable {
    var presentation = PresetLocalization()
    private var localization: Localization { presentation.value }
    public let index: Int
    public let isFullscreen: Bool
    /// Localized Desktop ordinal or Fullscreen App heading.
    public let title: String
    public let apps: [PresetDetailApp]

    /// Empty user desktops display a placeholder; fullscreen Spaces without an app do not.
    public var emptyText: String? {
        apps.isEmpty && !isFullscreen ? localization.text("empty.desktop", table: "Presets") : nil
    }
}

/// One display.
public struct PresetDetailDisplay: Equatable, Sendable {
    public let uuid: String
    public let name: String
    /// Built-in display icon; old records without this field default to external.
    public let isBuiltin: Bool
    public let spaces: [PresetDetailSpace]
}

public struct PresetDetail: Equatable, Sendable {
    /// Displays ordered from left to right.
    public let displays: [PresetDetailDisplay]

    /// - Parameters:
    /// - displays: Display names from topology metadata.
    /// - displayFilter: Selected display UUID; nil includes every display.
    /// - appName: Resolve a bundle ID to an external app name; nil preserves the bundle ID.
    public static func make(snapshot: Snapshot, displays: [TopologyDisplayInfo], displayFilter: String?,
                            appName: (String) -> String?, localization: Localization = L10n.current) -> PresetDetail {
        let shown: (String) -> Bool = { uuid in displayFilter == nil || displayFilter == uuid }
        let tree = TopologyNaming.orderedDisplays(of: snapshot, displays: displays)
            .filter { shown($0.uuid) }
            .map { uuid, name in
                PresetDetailDisplay(uuid: uuid, name: name,
                                    isBuiltin: displays.first { $0.uuid == uuid }?.isBuiltin ?? false,
                                    spaces: spaces(on: uuid, of: snapshot, appName: appName, localization: localization))
            }
        return PresetDetail(displays: tree)
    }

    private static func spaces(on uuid: String, of snapshot: Snapshot,
                               appName: (String) -> String?, localization: Localization) -> [PresetDetailSpace] {
        let windows = snapshot.windows.filter { $0.displayUUID == uuid }
        let indices = Set(snapshot.spaces.filter { $0.displayUUID == uuid }.map(\.index))
            .union(windows.map(\.spaceIndex)).sorted()
        var desktopOrdinal = 0
        return indices.map { index in
            let recorded = snapshot.spaces.first { $0.displayUUID == uuid && $0.index == index }
            let title: String
            let isFullscreen = recorded?.kind == .fullscreen
            if isFullscreen {
                title = localization.text("fullscreen", table: "Presets")
            } else {
                desktopOrdinal += 1
                title = localization.format("detail.desktop", table: "Presets", localization.number(Double(desktopOrdinal)))
            }
            let inSpace = windows.filter { $0.spaceIndex == index }
            // Apps retain their first appearance order in the snapshot.
            var order: [String] = []
            for window in inSpace where !order.contains(window.bundleID) { order.append(window.bundleID) }
            let windowApps = order.map { bundleID in
                let own = inSpace.filter { $0.bundleID == bundleID }
                return PresetDetailApp(presentation: PresetLocalization(localization), bundleID: bundleID, name: appName(bundleID) ?? bundleID,
                                       windowCount: own.count, minimizedCount: own.filter(\.minimized).count)
            }
            // Fullscreen apps live in Space records, not windows (§7.3). Insert one first row;
            // missing bundle IDs leave only the heading.
            let fullscreenApp = isFullscreen ? recorded?.fullscreenAppBundleID.map { bundleID in
                PresetDetailApp(presentation: PresetLocalization(localization), bundleID: bundleID, name: appName(bundleID) ?? bundleID, windowCount: 1, minimizedCount: 0)
            } : nil
            let apps = (fullscreenApp.map { [$0] } ?? []) + windowApps
            return PresetDetailSpace(presentation: PresetLocalization(localization), index: index, isFullscreen: isFullscreen, title: title, apps: apps)
        }
    }
}
