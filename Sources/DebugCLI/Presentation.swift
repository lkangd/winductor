import Core
import RestoreEngine
import SnapshotEngine
import SpaceAdapter
import Foundation
import Localization

/// Human explanations surround stable command names, option spellings and result fields.
enum DebugPresentation {
    static func usage(_ command: String, arguments: String = "", localization: Localization = L10n.current) -> String {
        "usage: swift run DebugCLI \(command)\(arguments) — " + localization.text("help.\(command)", table: "DebugCLI")
    }

    /// Counts after machine keys keep their ASCII representation in every region.
    static func completion(_ command: String, ok: Int, skip: Int, fail: Int, matched: Int, untouched: Int,
                           localization: Localization = L10n.current) -> String {
        "\(command) " + debugText("completed", localization: localization)
            + ": ok=\(ok) skip=\(skip) fail=\(fail) matched=\(matched) untouched=\(untouched)"
    }

    static func presetSaved(name: String, id: String, isAuto: Bool, topology: String,
                            localization: Localization = L10n.current) -> String {
        debugText("presetSaved", name, localization: localization)
            + " id=\(id) auto=\(isAuto) topology=\(topology)"
    }

    static func spaceKind(_ kind: Int, localization: Localization = L10n.current) -> String {
        let key = kind == SpaceKind.user ? "desktop" : kind == SpaceKind.fullscreen ? "fullscreen" : "unknownKind"
        return "\(kind)(\(SpaceKind.kindName(kind))) — " + debugText(key, localization: localization)
    }

    static func probe(_ probe: LayerProbe, localization: Localization = L10n.current) -> String {
        let state = probe.available ? "available" : "UNAVAILABLE"
        var line = "layer L\(probe.layer.layerNumber) \(probe.layer.rawValue): \(state)"
        if !probe.reason.isEmpty { line += " reason=\(probe.reason)" }
        if !probe.detail.isEmpty { line += " detail=\(probe.detail)" }
        return line + " — " + debugText(probe.available ? "available" : "unavailable", localization: localization)
    }

    static func moveResult(moved: Bool, localization: Localization = L10n.current) -> String {
        moved ? "RESULT: moved — " + debugText("moved", localization: localization)
            : "RESULT: no-op — " + debugText("bridgeDegraded", localization: localization)
    }

    /// Domain errors use their presentation API; external details remain verbatim.
    static func error(_ error: Error, localization: Localization = L10n.current) -> String {
        switch error {
        case let error as PresetStoreError: return error.message(localization: localization)
        case let error as RestoreEngineError: return error.message(localization: localization)
        case let error as SnapshotCaptureError:
            switch error {
            case .restoreInProgress: return debugText("error.busy", localization: localization)
            case .noActiveDisplay: return debugText("error.noDisplay", localization: localization)
            case .topologyChangedWhileComposing: return debugText("error.topologyChanged", localization: localization)
            }
        case let error as SpaceAdapterError:
            switch error {
            case .skyLightUnavailable: return debugText("error.skyLight", localization: localization)
            case .slsFailed(let detail): return debugText("error.sls", detail, localization: localization)
            case .bridgedOpFailed(let detail): return debugText("error.bridge", detail, localization: localization)
            case .layerUnavailable(let layer): return debugText("error.layer", layer.rawValue, localization: localization)
            }
        case let error as SnapshotSchemaError:
            switch error {
            case .unsupportedVersion(let found, let supported):
                return debugText("error.versionUnsupported", localization.number(Double(found)), localization.number(Double(supported)), localization: localization)
            case .invalidVersion(let found):
                return debugText("error.versionInvalid", localization.number(Double(found)), localization: localization)
            }
        default: return String(describing: error)
        }
    }
}

/// The formatter only translates authored prose; its arguments are preserved data.
func debugText(_ key: String, _ arguments: CVarArg..., localization: Localization = L10n.current) -> String {
    String(format: localization.text(key, table: "DebugCLI"), locale: localization.region, arguments: arguments)
}
