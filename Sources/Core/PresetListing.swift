import Foundation
import Localization

// Human-readable DebugCLI list-presets output. Each arrangement block lists its key, alias/current marker,
// display names and resolutions, then presets by save time with Auto and Last Restored markers. Explain
// unsaved or mirrored current arrangements after the list.

public enum PresetListing {
    public static func render(_ topologies: [PresetTopology], current: ObservedTopology,
                              timeZone: TimeZone = .current, localization: Localization = L10n.current) -> String {
        let formatter = PresetDateFormat.savedAt.formatter(timeZone: timeZone, locale: localization.region)
        let currentKey = current.isMirrored ? nil : current.identity.key

        var blocks = topologies.map { topology in
            var head = localization.format("listing.arrangement", table: "Presets", topology.key)
            if let alias = topology.alias { head += localization.format("listing.alias", table: "Presets", alias) }
            if topology.key == currentKey { head += localization.text("listing.current", table: "Presets") }
            var lines = [head]
            lines.append(localization.text("listing.displays", table: "Presets") + topology.displays
                .map { "\($0.name) \(localization.number(Double($0.pixelWidth)))×\(localization.number(Double($0.pixelHeight)))" }
                .joined(separator: " · "))
            for preset in topology.presets {
                var line = "  · \(preset.name)  \(formatter.string(from: preset.savedAt))"
                if preset.isAuto { line += localization.text("listing.auto", table: "Presets") }
                if preset.id == topology.lastRestoredPresetID { line += localization.text("listing.restored", table: "Presets") }
                lines.append(line + "  id=\(preset.id)")
            }
            return lines.joined(separator: "\n")
        }
        // Explain an unsaved or mirrored current arrangement explicitly so it does not appear accidentally omitted.
        if let currentKey {
            if !topologies.contains(where: { $0.key == currentKey }) {
                blocks.append(localization.format("listing.empty", table: "Presets", currentKey))
            }
        } else {
            blocks.append(localization.text("listing.mirrored", table: "Presets"))
        }
        return blocks.joined(separator: "\n\n")
    }
}
