import Localization
// Menu status states (display-presets 06, spec §6.1), replacing the former current-snapshot status.
// Present preset counts with optional Auto Preset, no presets, or mirroring.
// Derive from observed display count, mirroring, and the topology's saved presets; format counts using the region.
// Not Ready is presented separately through PlaceholderMenu and ScreenCaptureReconfirmGuide.

public enum StatusLineState: Equatable {
    /// Current topology has presets; autoPresetName is nil when none is automatic.
    case presets(displayCount: Int, count: Int, autoPresetName: String?)
    /// Current topology has no presets.
    case noPresets(displayCount: Int)
    /// Any mirrored display disables the arrangement (spec §3.3).
    case mirrored

    /// Derive state during menu construction; mirroring takes priority.
    public static func state(displayCount: Int, isMirrored: Bool,
                             presetCount: Int, autoPresetName: String?) -> StatusLineState {
        if isMirrored { return .mirrored }
        guard presetCount > 0 else { return .noPresets(displayCount: displayCount) }
        return .presets(displayCount: displayCount, count: presetCount, autoPresetName: autoPresetName)
    }

    /// Localized menu status title.
    public var title: String { title(localization: L10n.current) }

    public func title(localization: Localization) -> String {
        switch self {
        case .mirrored:
            return localization.text("status.mirrored", table: "Shell")
        case .noPresets(let displays):
            return localization.format("status.empty", table: "Shell", localization.number(Double(displays)))
        case .presets(let displays, let count, let autoName?):
            return localization.format("status.auto", table: "Shell", localization.number(Double(displays)), localization.number(Double(count)), autoName)
        case .presets(let displays, let count, nil):
            return localization.format("status.presets", table: "Shell", localization.number(Double(displays)), localization.number(Double(count)))
        }
    }

    /// Convenience entry point combining state derivation and title formatting.
    public static func title(displayCount: Int, isMirrored: Bool,
                             presetCount: Int, autoPresetName: String?, localization: Localization = L10n.current) -> String {
        state(displayCount: displayCount, isMirrored: isMirrored,
              presetCount: presetCount, autoPresetName: autoPresetName).title(localization: localization)
    }
}
