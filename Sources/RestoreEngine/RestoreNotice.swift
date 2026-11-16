import Localization
import Core
import Foundation

// Restore notification payloads (spec §8.5) and TriggerChain outcomes (display-presets §5.1). Notification delivery is separate; degradation notes come from the shared DegradeCollectingLog sink.

/// Restore origin, shared by notification presentation and the trigger= diagnostic field.
public enum RestoreTriggerKind: String, Equatable, Sendable {
    /// Automatic Restore after TriggerChain evaluation.
    case auto
    /// Manual Restore from the menu, Restore Prompt, or Main Window.
    case manual
}

/// Completion notification: entry counts and degradation notes (spec §§6.3, 8.5).
public struct RestoreCompletionNotice: Equatable, Sendable {
    public let trigger: RestoreTriggerKind
    /// Entry counts match RestoreReport; degraded skips are not failures.
    public let okCount: Int
    public let skipCount: Int
    public let failCount: Int
    /// Layer names collected from degradation records; empty means no degradation note.
    public let degradedLayerNames: [String]
    /// Pipeline startup failure detail, or nil on completion.
    public let failureDetail: String?
    /// Skipped fullscreen apps on other displays, matching RestoreReport.
    public let fullscreenOnOtherDisplayCount: Int

    public init(trigger: RestoreTriggerKind, okCount: Int, skipCount: Int, failCount: Int,
                degradedLayerNames: [String], failureDetail: String?,
                fullscreenOnOtherDisplayCount: Int = 0) {
        self.trigger = trigger
        self.okCount = okCount
        self.skipCount = skipCount
        self.failCount = failCount
        self.degradedLayerNames = degradedLayerNames
        self.failureDetail = failureDetail
        self.fullscreenOnOtherDisplayCount = fullscreenOnOtherDisplayCount
    }

    public var title: String { title(localization: L10n.current) }
    public var body: String { body(localization: L10n.current) }
    public var countsText: String { countsText(localization: L10n.current) }
    public var tallyText: String { tallyText(localization: L10n.current) }
    public var degradeNote: String? { degradeNote(localization: L10n.current) }

    public func title(localization: Localization) -> String {
        localization.text(failureDetail == nil ? "restore.complete" : "restore.failed", table: "Restore")
    }

    public func body(localization: Localization) -> String {
        if let failureDetail {
            return localization.format("restore.failure", table: "Restore", failureDetail)
        }
        return localization.format("restore.success", table: "Restore", countsText(localization: localization))
    }

    public func countsText(localization: Localization) -> String {
        guard let note = degradeNote(localization: localization) else { return tallyText(localization: localization) }
        return tallyText(localization: localization) + localization.text("note.separator", table: "Restore") + note
    }

    public func tallyText(localization: Localization) -> String {
        localization.format("result.counts", table: "Restore", localization.number(Double(okCount)),
                            localization.number(Double(skipCount)), localization.number(Double(failCount)))
    }

    public func degradeNote(localization: Localization) -> String? {
        var notes: [String] = []
        if !degradedLayerNames.isEmpty {
            notes.append(localization.format("result.degraded", table: "Restore",
                         degradedLayerNames.joined(separator: localization.text("list.separator", table: "Restore"))))
        }
        if fullscreenOnOtherDisplayCount > 0 {
            notes.append(localization.format("result.fullscreen", table: "Restore",
                         localization.number(Double(fullscreenOnOtherDisplayCount))))
        }
        return notes.isEmpty ? nil : notes.joined(separator: localization.text("note.separator", table: "Restore"))
    }

}

/// System notification payload. Only completion notifications remain under display-presets §5.1.
public enum RestoreNotice: Equatable, Sendable {
    case completed(RestoreCompletionNotice)

    /// Stable hyphenated kind= diagnostic value.
    public var kind: String {
        switch self {
        case .completed: return "completed"
        }
    }

    public var title: String { title(localization: L10n.current) }
    public var body: String { body(localization: L10n.current) }

    public func title(localization: Localization) -> String {
        switch self { case .completed(let notice): return notice.title(localization: localization) }
    }
    public func body(localization: Localization) -> String {
        switch self { case .completed(let notice): return notice.body(localization: localization) }
    }

    /// Origin of the completed Restore.
    public var trigger: RestoreTriggerKind? {
        switch self {
        case .completed(let notice): return notice.trigger
        }
    }
}

/// TriggerChain outcomes for menu UI. Emitted only after topology changes: topologyChanging immediately, then the settled decision. Startup, unchanged events, and cancelled rounds produce no final outcome.
public enum TriggerOutcome: Equatable, Sendable {
    /// A topology event invalidates the open prompt immediately, before debounce and stability checks complete.
    case topologyChanging
    /// An Auto Preset was restored. Includes failures via notice.failureDetail.
    case autoRestored(AutoRestoredOutcome)
    /// Presets exist without an Auto Preset: open or replace the Restore Prompt using the evaluated topology and preset list.
    case promptNeeded(PresetTopology)
    /// No presets, mirroring, or Not Ready: do not restore or prompt; dismiss any existing prompt.
    case dismissPrompt

    /// Stable result= diagnostic value.
    public var kind: String {
        switch self {
        case .topologyChanging: return "topology-changing"
        case .autoRestored: return "auto-restored"
        case .promptNeeded: return "prompt"
        case .dismissPrompt: return "dismiss-prompt"
        }
    }
}

/// Reasons TriggerChain rejects manual Restore. Callers present these reasons instead of silently dropping actions.
public enum ManualRestoreRejection: Error, Equatable, Sendable {
    /// Accessibility and Screen Recording permissions are incomplete.
    case notReady
    /// The selected preset no longer belongs to the current topology (spec §5.2).
    case topologyChanged
    /// Mirroring disables Restore (spec §3.3).
    case mirrored
    /// The preset was deleted after the action became available.
    case presetMissing
    /// A Restore or Undo pipeline is already running.
    case restoreInProgress
}

/// Auto Restore outcome for its notice: preset name, counts, degradation notes, and alternate-preset availability.
public struct AutoRestoredOutcome: Equatable, Sendable {
    public let topologyKey: String
    public let presetID: String
    public let presetName: String
    /// Counts and degradation notes use the manual completion notification rules.
    public let notice: RestoreCompletionNotice
    /// Other presets exist for this topology, enabling the alternate-preset action.
    public let hasOtherPresets: Bool

    public init(topologyKey: String, presetID: String, presetName: String,
                notice: RestoreCompletionNotice, hasOtherPresets: Bool) {
        self.topologyKey = topologyKey
        self.presetID = presetID
        self.presetName = presetName
        self.notice = notice
        self.hasOtherPresets = hasOtherPresets
    }
}

/// Map Degradation Ladder numbers to user-facing layer names.
public enum RestoreNoticeLayers {
    public static func name(forDegradeLayer layer: Int, localization: Localization = L10n.current) -> String {
        switch layer {
        case 2: return localization.text("layer.2", table: "Restore")
        case 3: return localization.text("layer.3", table: "Restore")
        case 4: return localization.text("layer.4", table: "Restore")
        default: return "L\(layer)"
        }
    }
}

/// Forward every log line while collecting layer numbers from [degrade] layer=L<n>. Share one instance between TriggerChain and RestoreEngine/SpaceAdapter to summarize all round degradation.
public final class DegradeCollectingLog: LogWriting, @unchecked Sendable {
    private let inner: LogWriting?
    private let lock = NSLock()
    private var layers: [Int] = []

    public init(inner: LogWriting? = nil) {
        self.inner = inner
    }

    public func write(_ line: String) {
        if let layer = Self.degradeLayer(in: line) {
            lock.lock()
            layers.append(layer)
            lock.unlock()
        }
        inner?.write(line)
    }

    /// Take and clear collected layer numbers once after Restore completes.
    public func drainDegradeLayers() -> [Int] {
        lock.lock()
        defer { lock.unlock() }
        let out = layers
        layers = []
        return out
    }

    /// Parse the spec §10.4 degradation prefix; return nil for unrelated records.
    public static func degradeLayer(in line: String) -> Int? {
        let prefix = "[degrade] layer=L"
        guard line.hasPrefix(prefix) else { return nil }
        let digits = line.dropFirst(prefix.count).prefix(while: \.isNumber)
        guard let layer = Int(digits) else { return nil }
        return layer
    }
}
