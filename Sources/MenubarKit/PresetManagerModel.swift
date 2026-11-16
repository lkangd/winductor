import Localization
import Combine
import Core
import Foundation

// Coordinate topology-page actions and per-preset editing drafts (display-presets 07; ui-refactor §5.4).
// Storage enforces unique names and exclusive Auto status; PresetManagerState derives sorting, highlighting
// and availability. Rename/alias and delete use dialog seams; restore/save share menu actions; overwrite
// shares OverwritePresetFlow. Hover computes previews, dropping changes an in-memory draft, saving persists,
// and discarding/closing clears drafts. Reload after operations, activation and topology changes because
// storage has no notifications. Follow the current topology until the user selects another; fall back if
// that selection disappears.

/// Dialog seam: native alerts in production, scripted responses in tests.
public protocol PresetManagerDialogs: AnyObject {
    /// Prefill currentName; message describes the previous invalid input, initially nil. Nil response cancels.
    func promptRename(currentName: String, message: String?) -> String?
    /// Prefill currentAlias; nil means no alias. The placeholder is the default display-name title. Nil
    /// cancels; blank clears the alias.
    func promptAlias(currentAlias: String?, placeholder: String) -> String?
    /// True confirms deletion.
    func confirmDelete(presetName: String) -> Bool
    func confirmDeleteTopology(name: String, presetCount: Int) -> Bool
    /// Present an operation failure.
    func showError(_ message: String)
}

public extension PresetManagerDialogs {
    func confirmDeleteTopology(name: String, presetCount: Int) -> Bool { false }
}

public final class PresetManagerModel: ObservableObject {
    @Published public private(set) var state: PresetManagerState = .empty
    /// Selected topology's stored records, including snapshots; nil for a current arrangement with no saved presets.
    public private(set) var selectedTopologyRecord: PresetTopology?
    /// Details keyed by preset ID, filtered by selected display. Expanded by default; collapsed presets
    /// are not derived.
    @Published public private(set) var expandedDetails: [String: PresetDetail] = [:]
    private struct DraftKey: Hashable {
        let topology: String
        let preset: String
    }
    private struct Draft {
        let original: Snapshot
        var snapshot: Snapshot
    }
    @Published private var drafts: [DraftKey: Draft] = [:]
    let dragSessionID = UUID().uuidString

    private let store: PresetStore
    private let topologyProvider: () -> ObservedTopology
    private let overwriteFlow: OverwritePresetFlow
    private let restoreAction: (_ presetID: String, _ topologyKey: String) -> Void
    private let saveAction: () -> Void
    private let dialogs: PresetManagerDialogs
    private let currentSpaces: () -> [SpaceEntry]?
    private let appName: (String) -> String?
    public let localization: Localization
    private let timeZone: TimeZone

    /// User-selected topology; nil follows the current topology.
    private var manualSelectedKey: String?
    private var selectedDisplayUUID: String?
    /// Collapsed preset IDs; switching topology clears them and expands all details.
    private var collapsedPresetIDs: Set<String> = []

    /// - Parameters:
    /// - topologyProvider: Current observed topology.
    /// - overwrite: Shared overwrite flow and restore/overwrite availability gate.
    /// - restore: Manual restore action shared with menus.
    /// - save: Shared save action; external events reload after completion.
    /// - currentSpaces: Live managed Spaces, read once per reload only for a current topology with
    /// presets; nil suppresses warnings.
    /// - appName: External application-name lookup; nil preserves the bundle ID.
    public init(store: PresetStore,
                topologyProvider: @escaping () -> ObservedTopology = ObservedTopology.current,
                overwrite: OverwritePresetFlow,
                restore: @escaping (_ presetID: String, _ topologyKey: String) -> Void,
                save: @escaping () -> Void = {},
                dialogs: PresetManagerDialogs,
                currentSpaces: @escaping () -> [SpaceEntry]? = { nil },
                appName: @escaping (String) -> String? = { _ in nil },
                timeZone: TimeZone = .current, localization: Localization = L10n.current) {
        self.localization = localization
        self.store = store
        self.topologyProvider = topologyProvider
        self.overwriteFlow = overwrite
        self.restoreAction = restore
        self.saveAction = save
        self.dialogs = dialogs
        self.currentSpaces = currentSpaces
        self.appName = appName
        self.timeZone = timeZone
        reload()
    }

    // MARK: Refresh and selection

    /// Reload storage and the current topology.
    public func reload() {
        let topologies = store.topologies()
        // Tolerant reads may temporarily return no records; never discard drafts for that reason.
        // Only explicit successful delete/save/discard/close clears them. Drafts last at most one
        // window session.
        let current = topologyProvider()
        let availability = overwriteFlow.availability()
        let make = { (spaces: [SpaceEntry]?) in
            PresetManagerState.make(topologies: topologies, current: current, availability: availability,
                                    selectedKey: self.manualSelectedKey,
                                    selectedDisplayUUID: self.selectedDisplayUUID,
                                    collapsedPresetIDs: self.collapsedPresetIDs,
                                    currentSpaces: spaces, timeZone: self.timeZone, localization: self.localization)
        }
        var fresh = make(nil)
        // Read live Spaces only for a selected current topology with presets; other topologies
        // cannot have meaningful live shortages.
        if let selected = fresh.selected, selected.isCurrent, !selected.rows.isEmpty, let spaces = currentSpaces() {
            fresh = make(spaces)
        }
        selectedDisplayUUID = fresh.selectedDisplayUUID
        collapsedPresetIDs = fresh.collapsedPresetIDs
        selectedTopologyRecord = topologies.first { $0.key == fresh.selectedKey }
        expandedDetails = details(for: fresh)
        state = fresh
    }

    /// Select a topology and clear display filtering/collapsed rows, expanding details again.
    public func selectTopology(_ key: String) {
        manualSelectedKey = key
        selectedDisplayUUID = nil
        collapsedPresetIDs = []
        reload()
    }

    /// Follow the current topology when Manage Presets opens the window; clear display filtering and collapsed rows.
    public func selectCurrentTopology() {
        manualSelectedKey = nil
        selectedDisplayUUID = nil
        collapsedPresetIDs = []
        reload()
    }

    /// Select a display; selecting it again clears filtering.
    public func selectDisplay(_ uuid: String?) {
        selectedDisplayUUID = uuid == selectedDisplayUUID ? nil : uuid
        reload()
    }

    /// Toggle preset details, initially expanded.
    public func toggleExpanded(presetID: String) {
        if collapsedPresetIDs.remove(presetID) == nil { collapsedPresetIDs.insert(presetID) }
        reload()
    }

    /// Expanded details for a preset; nil if collapsed or missing.
    public func detail(presetID: String) -> PresetDetail? { expandedDetails[presetID] }

    public func hasChanges(presetID: String) -> Bool {
        guard let key = state.selectedKey else { return false }
        return drafts[DraftKey(topology: key, preset: presetID)] != nil
    }

    @discardableResult
    func moveApp(_ drag: PresetAppDrag, toDisplay displayUUID: String, spaceIndex: Int, presetID: String) -> Bool {
        guard let (key, draft) = editedDraft(for: drag, toDisplay: displayUUID,
                                            spaceIndex: spaceIndex, presetID: presetID) else { return false }
        drafts[key] = draft.snapshot == draft.original ? nil : draft
        expandedDetails = details(for: state)
        return true
    }

    /// Preview using the same snapshot transformation as commit, without changing drafts or disk.
    func previewDetail(for drag: PresetAppDrag, toDisplay displayUUID: String, spaceIndex: Int,
                       presetID: String) -> PresetDetail? {
        guard let selected = state.selected,
              let (_, draft) = editedDraft(for: drag, toDisplay: displayUUID,
                                           spaceIndex: spaceIndex, presetID: presetID) else { return nil }
        return PresetDetail.make(snapshot: draft.snapshot, displays: selected.displays,
                                 displayFilter: state.selectedDisplayUUID, appName: appName, localization: localization)
    }

    /// Preview and commit share identity validation, draft baseline and snapshot transformation.
    private func editedDraft(for drag: PresetAppDrag, toDisplay displayUUID: String, spaceIndex: Int,
                             presetID: String) -> (DraftKey, Draft)? {
        guard drag.sessionID == dragSessionID, drag.topologyKey == state.selectedKey,
              drag.presetID == presetID, drag.displayUUID == displayUUID,
              let preset = selectedTopologyRecord?.presets.first(where: { $0.id == presetID }) else { return nil }
        let key = DraftKey(topology: drag.topologyKey, preset: presetID)
        var draft = drafts[key] ?? Draft(original: preset.snapshot, snapshot: preset.snapshot)
        guard let edited = PresetEditing.movingApp(drag.bundleID, on: displayUUID, from: drag.spaceIndex,
                                                   to: spaceIndex, in: draft.snapshot) else { return nil }
        draft.snapshot = edited
        return (key, draft)
    }

    public func discardChanges(presetID: String) {
        guard let key = state.selectedKey else { return }
        drafts.removeValue(forKey: DraftKey(topology: key, preset: presetID))
        reload()
    }

    /// Drafts last only for this window session. Closing also discards drafts for other presets and topologies.
    func discardAllChanges() {
        guard !drafts.isEmpty else { return }
        drafts.removeAll()
        reload()
    }

    public func saveChanges(presetID: String) {
        guard let topology = state.selectedKey else { return }
        let key = DraftKey(topology: topology, preset: presetID)
        guard let draft = drafts[key] else { return }
        do {
            try store.saveEditedSnapshot(id: presetID, topologyKey: topology,
                                         original: draft.original, snapshot: draft.snapshot)
            drafts.removeValue(forKey: key)
        } catch { fail(localization.text("error.edit", table: "Presets"), error) }
        reload()
    }

    // MARK: Preset actions

    /// Save Current Layout, available only for the current topology.
    public func savePreset() {
        guard state.selected?.canSavePreset == true else { return }
        saveAction()
    }

    /// Dispatch row menu actions; each operation independently checks availability.
    public func perform(_ action: PresetRowAction, presetID: String) {
        switch action {
        case .overwrite: overwrite(presetID: presetID)
        case .rename: rename(presetID: presetID)
        case .delete: delete(presetID: presetID)
        }
    }

    public func restore(presetID: String) {
        guard let (key, row) = selectedRow(presetID), row.canRestore, !hasChanges(presetID: presetID) else { return }
        restoreAction(presetID, key)
    }

    public func overwrite(presetID: String) {
        guard let (key, row) = selectedRow(presetID), row.canOverwrite, !hasChanges(presetID: presetID) else { return }
        overwriteFlow.runAsync(presetID: presetID, topologyKey: key) { [weak self] _ in self?.reload() }
    }

    public func rename(presetID: String) {
        guard let (key, row) = selectedRow(presetID) else { return }
        var proposed = row.name
        var message: String?
        // Retry duplicate/empty names with the entered value until valid or cancelled (spec §4.1).
        while let name = dialogs.promptRename(currentName: proposed, message: message) {
            do {
                try store.renamePreset(id: presetID, topologyKey: key, to: name)
                break
            } catch PresetStoreError.duplicateName(let existing) {
                message = localization.format("error.duplicate", table: "Presets", existing)
            } catch PresetStoreError.emptyName {
                message = localization.text("error.empty", table: "Presets")
            } catch {
                fail(localization.text("error.rename", table: "Presets"), error)
                break
            }
            proposed = name
        }
        reload()
    }

    public func delete(presetID: String) {
        guard let (key, row) = selectedRow(presetID), dialogs.confirmDelete(presetName: row.name) else { return }
        perform(localization.text("error.delete", table: "Presets")) {
            try store.deletePreset(id: presetID, topologyKey: key)
            drafts.removeValue(forKey: DraftKey(topology: key, preset: presetID))
        }
    }

    public func deleteTopology() {
        guard let record = selectedTopologyRecord, let selected = state.selected,
              dialogs.confirmDeleteTopology(name: selected.title, presetCount: record.presets.count) else { return }
        perform(localization.text("error.deleteArrangement", table: "Presets")) {
            try store.deleteTopology(key: record.key)
            drafts = drafts.filter { $0.key.topology != record.key }
        }
    }

    /// Set Auto exclusively within the topology; storage enforces this invariant.
    public func setAuto(_ isAuto: Bool, presetID: String) {
        guard let key = state.selectedKey else { return }
        perform(localization.text("error.auto", table: "Presets")) { try store.setAuto(isAuto, presetID: presetID, topologyKey: key) }
    }

    /// Edit the selected topology alias; whitespace clears it and restores the default display-name title.
    public func editAlias() {
        guard let selected = state.selected, selected.canEditAlias else { return }
        let alias = store.topology(key: selected.key)?.alias
        let placeholder = PresetManagerState.defaultTitle(for: selected.displays, localization: localization)
        guard let answer = dialogs.promptAlias(currentAlias: alias, placeholder: placeholder) else { return }
        perform(localization.text("error.alias", table: "Presets")) { try store.setAlias(answer, topologyKey: selected.key) }
    }

    // MARK: Internal helpers

    /// Derive each expanded preset's details through the pure PresetDetail boundary.
    private func details(for state: PresetManagerState) -> [String: PresetDetail] {
        guard let selected = state.selected, let presets = selectedTopologyRecord?.presets else { return [:] }
        var details: [String: PresetDetail] = [:]
        for preset in presets where state.isDetailExpanded(presetID: preset.id) {
            let snapshot = drafts[DraftKey(topology: selected.key, preset: preset.id)]?.snapshot ?? preset.snapshot
            details[preset.id] = PresetDetail.make(snapshot: snapshot, displays: selected.displays,
                                                   displayFilter: state.selectedDisplayUUID, appName: appName, localization: localization)
        }
        return details
    }

    private func selectedRow(_ presetID: String) -> (String, PresetRowState)? {
        guard let selected = state.selected, let row = selected.rows.first(where: { $0.id == presetID }) else {
            return nil
        }
        return (selected.key, row)
    }

    private func perform(_ failureTitle: String, _ work: () throws -> Void) {
        do { try work() } catch { fail(failureTitle, error) }
        reload()
    }

    private func fail(_ title: String, _ error: Error) {
        let reason: String
        switch error as? PresetStoreError {
        case .presetNotFound?: reason = localization.text("error.missing", table: "Presets")
        case .topologyNotFound?: reason = localization.text("error.arrangement", table: "Presets")
        case .snapshotChanged?: reason = localization.text("error.changed", table: "Presets")
        default: reason = String(describing: error)
        }
        dialogs.showError(localization.format("error.reason", table: "Presets", title, reason))
    }
}
