import Localization
import Core
import Foundation

// Pure topology-list and page state (display-presets 07; ui-refactor §5.2/§5.4). Current topology leads,
// including unsaved live displays; other records sort by latest save. Mirroring has no current topology.
// Prefer user aliases, otherwise group display names. Current pages use live display metadata; disconnected
// pages use stored metadata. Restore/overwrite require current topology and availability, while
// rename/delete/Auto work on any topology. Derive explanations, row menus, summaries and Space warnings
// here; views handle layout. Selected display filters details; only explicitly collapsed preset IDs are
// retained.

/// One topology in the sidebar.
public struct TopologyListEntry: Equatable, Identifiable {
    public var id: String { key }
    public let key: String
    /// User alias or combined display names, grouping duplicates as ×N.
    public let title: String
    /// Current Arrangement when true; Other Arrangements otherwise.
    public let isCurrent: Bool
    /// Display count for the sidebar's single/multiple-display icon.
    public let displayCount: Int
    /// Preset count for About statistics.
    public let presetCount: Int
}

/// Actions in a preset row's More menu.
public enum PresetRowAction: Equatable {
    case overwrite, rename, delete
}

/// One native menu item, in display order.
public enum PresetRowMenuItem: Equatable {
    case action(PresetRowAction, title: String, isEnabled: Bool)
    case separator
}

/// One preset block on a topology page.
public struct PresetRowState: Equatable, Identifiable {
    var presentation = PresetLocalization()
    public var localization: Localization { presentation.value }
    public let id: String
    public let name: String
    public let isAuto: Bool
    /// The preset most recently restored under this topology (spec §4.4).
    public let isLastRestored: Bool
    /// Restore is enabled only for an available current topology.
    public let canRestore: Bool
    /// Overwrite is enabled only for an available current topology.
    public let canOverwrite: Bool
    /// Regional save timestamp plus display/app/window totals from PresetSummary.
    public let summaryText: String
    /// Missing-desktop explanations shared with restore prompts; only for current topology with live Space evidence.
    public let spaceShortageTexts: [String]

    /// More menu: availability-gated overwrite, rename, separator, delete.
    public var menuItems: [PresetRowMenuItem] {
        [.action(.overwrite, title: localization.text("overwrite.action", table: "Presets"), isEnabled: canOverwrite),
         .action(.rename, title: localization.text("rename.action", table: "Presets"), isEnabled: true),
         .separator,
         .action(.delete, title: localization.text("delete.action", table: "Presets"), isEnabled: true)]
    }
}

/// Selected topology page state.
public struct SelectedTopologyState: Equatable {
    var presentation = PresetLocalization()
    public var localization: Localization { presentation.value }
    public let key: String
    public let title: String
    /// Connection status, display count and restrictions for disconnected arrangements.
    public let subtitle: String
    public let isCurrent: Bool
    /// Show Save Current Layout only for the current topology, even before its first preset.
    public let showsSavePreset: Bool
    /// Save Current Layout is enabled only when current and available.
    public let canSavePreset: Bool
    /// Aliases require an existing stored topology record.
    public let canEditAlias: Bool
    /// Arrangement diagram metadata.
    public let displays: [TopologyDisplayInfo]
    public let rows: [PresetRowState]

    /// Empty-state explanation; nil with presets, otherwise guide saving for current topology or state no presets.
    public var emptyPresetsText: String? {
        guard rows.isEmpty else { return nil }
        return isCurrent ? localization.text("empty.current", table: "Presets") : localization.text("empty.presets", table: "Presets")
    }

    /// Rename-button tooltip.
    public var editAliasHelp: String {
        canEditAlias ? localization.text("alias.edit", table: "Presets") : localization.text("alias.disabled", table: "Presets")
    }

    /// Explanation following the preset section (spec §5.4).
    public static var autoRestoreNote: String { autoRestoreNote(localization: L10n.current) }
    public static func autoRestoreNote(localization: Localization) -> String {
        localization.text("auto.note", table: "Presets")
    }
}

public struct PresetManagerState: Equatable {
    var presentation = PresetLocalization()
    public var localization: Localization { presentation.value }
    public let entries: [TopologyListEntry]
    public let selectedKey: String?
    public let selected: SelectedTopologyState?
    /// Selected diagram display; nil shows all displays in preset details.
    public let selectedDisplayUUID: String?
    /// Existing selected-topology preset IDs explicitly collapsed by the user; details otherwise expand.
    public let collapsedPresetIDs: Set<String>

    public static let empty = PresetManagerState(entries: [], selectedKey: nil, selected: nil,
                                                 selectedDisplayUUID: nil, collapsedPresetIDs: [])

    /// Placeholder when there is no selectable topology.
    public static var noTopologyText: String { noTopologyText(localization: L10n.current) }
    public static func noTopologyText(localization: Localization) -> String {
        localization.text("empty.arrangements", table: "Presets")
    }

    /// Display tooltip: click selected display again to clear filtering; otherwise filter its details.
    public func displayTileHelp(uuid: String) -> String {
        uuid == selectedDisplayUUID ? localization.text("display.all", table: "Presets") : localization.text("display.filter", table: "Presets")
    }

    /// Details are expanded unless explicitly collapsed.
    public func isDetailExpanded(presetID: String) -> Bool { !collapsedPresetIDs.contains(presetID) }

    /// Localized show/hide details action title.
    public func detailToggleTitle(presetID: String) -> String {
        isDetailExpanded(presetID: presetID) ? localization.text("detail.collapse", table: "Presets") : localization.text("detail.expand", table: "Presets")
    }

    public static func make(topologies: [PresetTopology],
                            current: ObservedTopology,
                            availability: LayoutCaptureAvailability,
                            selectedKey: String?,
                            selectedDisplayUUID: String? = nil,
                            collapsedPresetIDs: Set<String> = [],
                            currentSpaces: [SpaceEntry]? = nil,
                            timeZone: TimeZone = .current, localization: Localization = L10n.current) -> PresetManagerState {
        let currentKey = current.isMirrored || current.displays.isEmpty ? nil : current.identity.key
        let records = Dictionary(topologies.map { ($0.key, $0) }, uniquingKeysWith: { first, _ in first })

        // Current topology first, synthesizing from live displays if unsaved. Sort others by latest save, then title.
        var listed: [(key: String, record: PresetTopology?)] = topologies
            .filter { $0.key != currentKey }
            .sorted { lhs, rhs in
                let (l, r) = (latestSave(lhs), latestSave(rhs))
                return l != r ? l > r : title(of: lhs, displays: lhs.displays, localization: localization) < title(of: rhs, displays: rhs.displays, localization: localization)
            }
            .map { ($0.key, $0) }
        if let currentKey { listed.insert((currentKey, records[currentKey]), at: 0) }

        let entries = listed.map { key, record in
            let displays = key == currentKey ? current.displays : record?.displays ?? []
            return TopologyListEntry(key: key,
                                     title: title(of: record, displays: displays, localization: localization),
                                     isCurrent: key == currentKey,
                                     displayCount: displays.count,
                                     presetCount: record?.presets.count ?? 0)
        }

        let resolvedKey = selectedKey.flatMap { key in entries.contains { $0.key == key } ? key : nil }
            ?? currentKey ?? entries.first?.key
        let dateFormatter = PresetDateFormat.savedAt.formatter(timeZone: timeZone, locale: localization.region)
        let selected = resolvedKey.map { key -> SelectedTopologyState in
            let record = records[key]
            let isCurrent = key == currentKey
            let canApply = isCurrent && availability == .available
            let displays = isCurrent ? current.displays : record?.displays ?? []
            return SelectedTopologyState(
                presentation: PresetLocalization(localization),
                key: key,
                title: entries.first { $0.key == key }?.title ?? "",
                subtitle: isCurrent ? localization.format("arrangement.connected", table: "Presets", PresetText.count(displays.count, kind: "display", localization: localization))
                    : localization.format("arrangement.disconnected", table: "Presets", PresetText.count(displays.count, kind: "display", localization: localization)),
                isCurrent: isCurrent,
                showsSavePreset: isCurrent,
                canSavePreset: canApply,
                canEditAlias: record != nil,
                displays: displays,
                rows: (record?.presets ?? []).map { preset in
                    let savedAt = dateFormatter.string(from: preset.savedAt)
                    // Shortage warnings only apply to the current topology because live
                    // Spaces belong to connected displays.
                    let shortages = isCurrent
                        ? PresetSummary.spaceShortages(of: preset.snapshot, displays: displays,
                                                       currentSpaces: currentSpaces).map { $0.text(localization: localization) }
                        : []
                    return PresetRowState(presentation: PresetLocalization(localization), id: preset.id, name: preset.name,
                                          isAuto: preset.isAuto,
                                          isLastRestored: preset.id == record?.lastRestoredPresetID,
                                          canRestore: canApply, canOverwrite: canApply,
                                          summaryText: localization.format("summary.saved", table: "Presets", savedAt, PresetSummary.totals(of: preset.snapshot).text(localization: localization)),
                                          spaceShortageTexts: shortages)
                })
        }
        let displayUUID = selectedDisplayUUID.flatMap { uuid in
            selected?.displays.contains { $0.uuid == uuid } == true ? uuid : nil
        }
        let rowIDs = Set(selected?.rows.map(\.id) ?? [])
        return PresetManagerState(presentation: PresetLocalization(localization), entries: entries, selectedKey: resolvedKey, selected: selected,
                                  selectedDisplayUUID: displayUUID,
                                  collapsedPresetIDs: collapsedPresetIDs.intersection(rowIDs))
    }

    /// Default title groups repeated display names as ×N in first-encounter order.
    static func defaultTitle(for displays: [TopologyDisplayInfo], localization: Localization = L10n.current) -> String {
        var names: [String] = []
        var counts: [String: Int] = [:]
        for display in displays {
            if counts[display.name] == nil { names.append(display.name) }
            counts[display.name, default: 0] += 1
        }
        guard !names.isEmpty else { return localization.text("arrangement.unknown", table: "Presets") }
        return names.map { counts[$0, default: 1] > 1 ? "\($0) ×\(localization.number(Double(counts[$0, default: 1])))" : $0 }
            .joined(separator: " + ")
    }

    private static func title(of record: PresetTopology?, displays: [TopologyDisplayInfo], localization: Localization) -> String {
        record?.alias ?? defaultTitle(for: displays, localization: localization)
    }

    private static func latestSave(_ topology: PresetTopology) -> Date {
        topology.presets.map(\.savedAt).max() ?? .distantPast
    }
}
