import Foundation
import Localization

/// Baseline selection is independent of window enumeration and report rendering.
public enum VerifyBaseline: Equatable, Sendable {
    /// The Preset most recently restored for the current Topology.
    case lastRestored
    case preset(name: String)
    case snapshotFile(path: String)

    /// Accept at most one baseline option. Option names remain language independent.
    public static func parse(_ args: [String]) throws -> VerifyBaseline {
        var source: VerifyBaseline?
        var i = args.startIndex
        while i < args.endIndex {
            let flag = args[i]
            guard flag == "--preset" || flag == "--snapshot" else {
                throw VerifyBaselineError.usage(.unknownArgument(flag))
            }
            guard args.indices.contains(i + 1) else { throw VerifyBaselineError.usage(.missingValue(flag)) }
            guard source == nil else { throw VerifyBaselineError.usage(.conflictingOptions) }
            let value = args[i + 1]
            source = flag == "--preset" ? .preset(name: value) : .snapshotFile(path: value)
            i += 2
        }
        return source ?? .lastRestored
    }

    /// Resolve within the current Topology. Snapshot files are read by the caller.
    public func resolvePreset(in store: PresetStore, topology: ObservedTopology) throws -> Preset {
        guard !topology.isMirrored else { throw VerifyBaselineError.noBaseline(.mirrored) }
        let key = topology.identity.key
        let current = store.topology(key: key)
        switch self {
        case .lastRestored:
            guard let current, !current.presets.isEmpty else {
                throw VerifyBaselineError.noBaseline(.noPresets(key))
            }
            guard let preset = current.presets.first(where: { $0.id == current.lastRestoredPresetID }) else {
                throw VerifyBaselineError.noBaseline(.neverRestored(key))
            }
            return preset
        case .preset(let name):
            guard let preset = current?.preset(named: name) else {
                throw VerifyBaselineError.presetNotFound(name: name, available: current?.presets.map(\.name) ?? [])
            }
            return preset
        case .snapshotFile:
            throw VerifyBaselineError.usage(.snapshotOutsideStore)
        }
    }
}

/// Baseline errors exit with usage status 2. Structured reasons keep diagnostics English.
public enum VerifyBaselineError: Error, Equatable {
    public enum Usage: Equatable {
        case unknownArgument(String), missingValue(String), conflictingOptions, snapshotOutsideStore
    }
    public enum Missing: Equatable {
        case mirrored, noPresets(String), neverRestored(String)
    }
    case usage(Usage)
    case noBaseline(Missing)
    case presetNotFound(name: String, available: [String])

    public var message: String { message(localization: L10n.current) }

    public func message(localization: Localization) -> String {
        func text(_ key: String) -> String { localization.text(key, table: "VerifyCLI") }
        func format(_ key: String, _ value: String) -> String { localization.format(key, table: "VerifyCLI", value) }
        switch self {
        case .usage(let why):
            switch why {
            case .unknownArgument(let argument): return format("unknownArgument", argument)
            case .missingValue(let flag): return format("missingValue", flag)
            case .conflictingOptions: return text("conflictingOptions")
            case .snapshotOutsideStore: return text("snapshotOutsideStore")
            }
        case .noBaseline(let why):
            let detail: String
            switch why {
            case .mirrored: detail = text("mirroredBaseline")
            case .noPresets(let key): detail = format("noPresets", key)
            case .neverRestored(let key): detail = format("neverRestored", key)
            }
            return format("noBaseline", detail)
        case .presetNotFound(let name, let available):
            let list = available.isEmpty ? text("none") : available.map { "「\($0)」" }.joined(separator: " ")
            return localization.format("presetNotFound", table: "VerifyCLI", name, list)
        }
    }
}

extension PresetTopology {
    /// Trim surrounding whitespace, then compare names exactly within this Topology.
    public func preset(named name: String) -> Preset? {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return presets.first { $0.name == wanted }
    }
}
