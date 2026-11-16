import Localization
import RestoreEngine
import SpaceAdapter

// Capability status presentation (ticket 19, spec §8.5), shared with restore notification degradation notes.
// SpaceAdapter.probeLayers() combines startup probes, FORCE_DEGRADED, and runtime no-op detection.
// Show either all capabilities available or an ordered list of unavailable restore capabilities with a log hint.
// Layer names share RestoreNoticeLayers vocabulary with restore notifications.

/// Value seam for one layer; production uses SpaceAdapterCapabilityProbe and tests inject values.
public struct CapabilityLayerStatus: Equatable, Sendable {
    public let layerNumber: Int
    public let displayName: String
    public let available: Bool

    public init(layerNumber: Int, displayName: String, available: Bool) {
        self.layerNumber = layerNumber
        self.displayName = displayName
        self.available = available
    }

    /// Map a layer number to the shared restore-notification name (spec §8.5).
    public static func name(forLayerNumber layerNumber: Int, localization: Localization = L10n.current) -> String {
        RestoreNoticeLayers.name(forDegradeLayer: layerNumber, localization: localization)
    }
}

public enum CapabilityStatusLine {
    /// List unavailable layers in input order using the localized list separator.
    public static func title(for layers: [CapabilityLayerStatus], localization: Localization = L10n.current) -> String {
        let unavailable = layers.filter { !$0.available }
        guard !unavailable.isEmpty else { return localization.text("capability.ready", table: "Shell") }
        let names = unavailable.map { (2...4).contains($0.layerNumber) ? CapabilityLayerStatus.name(forLayerNumber: $0.layerNumber, localization: localization) : $0.displayName }.joined(separator: localization.text("list.separator", table: "Shell"))
        return localization.format("capability.unavailable", table: "Shell", names)
    }
}

/// Adapt SpaceAdapter's startup probe into MenubarKit's capability values.
/// The app entry point accesses the adapter through MenubarKit's transitive RestoreEngine dependency.
public struct SpaceAdapterCapabilityProbe {
    private let adapter: SpaceAdapter

    public init(adapter: SpaceAdapter) {
        self.adapter = adapter
    }

    /// All probed layers, used by the menu capability line.
    public func probe() -> [CapabilityLayerStatus] {
        adapter.probeLayers().map { probe in
            CapabilityLayerStatus(
                layerNumber: probe.layer.layerNumber,
                displayName: CapabilityLayerStatus.name(forLayerNumber: probe.layer.layerNumber),
                available: probe.available)
        }
    }
}
