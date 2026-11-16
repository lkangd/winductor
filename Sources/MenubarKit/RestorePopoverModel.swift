import Localization
import Core
import Foundation
import RestoreEngine

// Value models for Restore Prompt and Auto Restore notices. Core.PresetSummary supplies shared summary/shortage text; AppKit rendering lives in RestorePopoverView.

/// A preset option with precomputed summaries and shortages; selection changes do not reread live state.
public struct RestorePromptOption: Equatable {
    public let presetID: String
    public let name: String
    /// Per-display app/window counts, ordered left to right.
    public let summaryLines: [String]
    /// Desktop shortage guidance; empty when live Spaces cannot be read (spec §5.3).
    public let shortageLines: [String]
}

/// Restore Prompt content (spec §6.2).
public struct RestorePromptContent: Equatable {
    public let topologyKey: String
    /// Topology alias, otherwise combined display names.
    public let title: String
    /// Preset options sorted by save time, matching PresetTopology.presets.
    public let options: [RestorePromptOption]
    /// Current selection used by Restore.
    public var selectedPresetID: String

    public var selected: RestorePromptOption? {
        options.first { $0.presetID == selectedPresetID }
    }

    /// A single preset displays its name and summary without a picker.
    public var showsPicker: Bool { options.count > 1 }

    /// Build from the evaluated topology; nil if it has no presets. Prefer the last-restored preset if present, otherwise the latest saved preset.
    public static func make(topology: PresetTopology, currentSpaces: [SpaceEntry]?,
                            localization: Localization = L10n.current) -> RestorePromptContent? {
        guard let latest = topology.presets.last else { return nil }
        let options = topology.presets.map { preset in
            RestorePromptOption(
                presetID: preset.id, name: preset.name,
                summaryLines: PresetSummary.displays(of: preset.snapshot, displays: topology.displays).map { $0.text(localization: localization) },
                shortageLines: PresetSummary.spaceShortages(of: preset.snapshot, displays: topology.displays,
                                                            currentSpaces: currentSpaces).map { $0.text(localization: localization) })
        }
        let lastRestored = topology.presets.first { $0.id == topology.lastRestoredPresetID }
        return RestorePromptContent(topologyKey: topology.key,
                                    title: TopologyNaming.title(alias: topology.alias, displays: topology.displays, localization: localization),
                                    options: options,
                                    selectedPresetID: (lastRestored ?? latest).id)
    }
}

/// Auto Restore notice content (spec §6.3).
public struct AutoRestoreNoticeContent: Equatable {
    public let topologyKey: String
    /// Localized completion/failure headline interpolating the unchanged preset name.
    public let headline: String
    /// Completion counts or failure explanation.
    public let detail: String
    /// Separate secondary-style degradation note. Nil on failure or when no degradation exists.
    public var degradeNote: String? = nil
    /// Show Undo only after completion; an aborted pipeline has no Restore to undo.
    public let showsUndo: Bool
    /// Offer another preset when the topology has alternatives; opens the Restore Prompt.
    public let showsSwitchPreset: Bool

    public static func make(_ outcome: AutoRestoredOutcome, localization: Localization = L10n.current) -> AutoRestoreNoticeContent {
        let failed = outcome.notice.failureDetail
        return AutoRestoreNoticeContent(
            topologyKey: outcome.topologyKey,
            headline: localization.format(failed == nil ? "auto.complete" : "auto.failed", table: "Restore", outcome.presetName),
            detail: failed ?? outcome.notice.tallyText(localization: localization),
            degradeNote: failed == nil ? outcome.notice.degradeNote(localization: localization) : nil,
            showsUndo: failed == nil,
            showsSwitchPreset: outcome.hasOtherPresets)
    }
}

/// At most one prompt or notice is anchored to the menu bar icon at a time.
public enum RestorePopoverPresentation: Equatable {
    case hidden
    case prompt(RestorePromptContent)
    /// Increment generation for each notice; an old expiry must not dismiss newer content.
    case notice(AutoRestoreNoticeContent, generation: Int)
}

/// Input events from evaluated outcomes, user actions, and notice expiry.
public enum RestorePopoverEvent: Equatable {
    /// Evaluation requests a prompt, or the user chooses another preset from a notice.
    case promptNeeded(RestorePromptContent)
    /// Auto Restore completed.
    case autoRestored(AutoRestoreNoticeContent)
    /// Dismiss on absent presets, mirroring, or Not Ready.
    case dismiss
    /// Change the selected preset.
    case select(presetID: String)
    case restoreTapped
    case ignoreTapped
    /// Undo from the notice.
    case undoTapped
    /// Choose another preset from the notice.
    case switchPresetTapped
    /// The notice expires after its display interval.
    case noticeExpired(generation: Int)
}

/// State-machine effects executed by the coordinator.
public enum RestorePopoverEffect: Equatable {
    /// Prompt Restore invokes TriggerChain.restorePresetAsync through the shared pipeline.
    case restore(presetID: String, topologyKey: String)
    /// Notice Undo invokes the existing pipeline, including Two-stage Undo.
    case undo
    /// Build a prompt from the topology's current presets and feed it back as promptNeeded.
    case openPrompt(topologyKey: String)
    /// Schedule noticeExpired for this generation after its display interval.
    case scheduleNoticeExpiry(generation: Int)
}

/// Main-thread presentation state machine for replacement and dismissal. TriggerChain emits promptNeeded only after topology changes, so Ignore simply dismisses until the next change.
public struct RestorePopoverState {
    public private(set) var presentation: RestorePopoverPresentation = .hidden
    private var generation = 0

    public init() {}

    @discardableResult
    public mutating func apply(_ event: RestorePopoverEvent) -> [RestorePopoverEffect] {
        switch (event, presentation) {
        case (.promptNeeded(let content), _):
            presentation = .prompt(content)
        case (.autoRestored(let content), _):
            generation += 1
            presentation = .notice(content, generation: generation)
            return [.scheduleNoticeExpiry(generation: generation)]
        case (.dismiss, _):
            presentation = .hidden
        case (.select(let id), .prompt(var content)) where content.options.contains(where: { $0.presetID == id }):
            content.selectedPresetID = id
            presentation = .prompt(content)
        case (.restoreTapped, .prompt(let content)):
            presentation = .hidden
            return [.restore(presetID: content.selectedPresetID, topologyKey: content.topologyKey)]
        case (.ignoreTapped, .prompt):
            presentation = .hidden
        case (.undoTapped, .notice(let content, _)) where content.showsUndo:
            presentation = .hidden
            return [.undo]
        case (.switchPresetTapped, .notice(let content, _)) where content.showsSwitchPreset:
            return [.openPrompt(topologyKey: content.topologyKey)]
        case (.noticeExpired(let expired), .notice(_, let current)) where expired == current:
            presentation = .hidden
        default:
            break  // Ignore actions inconsistent with hidden or replaced content.
        }
        return []
    }
}
