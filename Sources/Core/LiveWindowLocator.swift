import CoreGraphics
import Foundation

// LiveWindowLocator.swift — live-window location: Display Ownership + Space + display-relative proportional geometry (spec §7.2).
// Shared by snapshot composition, restore live collection, and VerifyCLI (GLOSSARY: Display Ownership).
// Pure functions: no SLS or AX reads; callers supply previously queried Space data.
// Display Ownership:
//   - Use the display of the window's Space: background windows on invisible Spaces have stale frames that can identify the wrong display
//     (measured 11-03: a background window on the built-in display was recorded on the middle display and restored there incorrectly).
//   - No Space ownership (or its display is absent from this topology): largest frame overlap; wholly offscreen: nearest center.
//   - Owning display lacks a stable UUID or has zero size: discard the window (cannot record/compare it).
// Proportional geometry: normalize to the owning display's full bounds and clamp to [0,1] (snapshot values are clamped; both comparison sides must agree).

/// Located live window.
public struct LocatedWindow: Equatable, Sendable {
    public let sample: CGWindowSample
    /// Owning display.
    public let display: Displays.Info
    /// Owning Space; nil when SLS has no ownership (sticky/auxiliary windows), Space data is unavailable, or its display is absent from this topology.
    public let space: SpaceEntry?
    /// Proportional coordinates normalized to the owning display's full bounds (spec §7.2).
    public let x: Double, y: Double, w: Double, h: Double
}

public enum LiveWindowLocator {
    public static func locate(samples: [CGWindowSample], displays: [Displays.Info],
                              spaceIDByWindow: [UInt32: Int64],
                              spaceEntries: [SpaceEntry]) -> [LocatedWindow] {
        let spaceByID = Dictionary(spaceEntries.map { ($0.spaceID, $0) }, uniquingKeysWith: { a, _ in a })
        return samples.compactMap { sample in
            let slsSpace = spaceIDByWindow[sample.windowID].flatMap { spaceByID[$0] }
            let spaceDisplay = slsSpace.flatMap { s in displays.first(where: { $0.uuid == s.displayUUID }) }
            // A Space on a display absent from this topology has stale ownership: discard the Space too, avoiding a fallback display paired with an old Space index.
            let space = spaceDisplay == nil ? nil : slsSpace
            guard let display = spaceDisplay
                ?? largestIntersection(sample.bounds, in: displays)
                ?? nearestCenter(sample.bounds, in: displays) else { return nil }
            let b = display.bounds
            guard let uuid = display.uuid, !uuid.isEmpty, b.width > 0, b.height > 0 else { return nil }
            return LocatedWindow(
                sample: sample, display: display, space: space,
                x: clampRatio(Double((sample.bounds.minX - b.minX) / b.width)),
                y: clampRatio(Double((sample.bounds.minY - b.minY) / b.height)),
                w: clampRatio(Double(sample.bounds.width / b.width)),
                h: clampRatio(Double(sample.bounds.height / b.height)))
        }
    }

    /// Clamp proportional geometry to [0,1]: shared by snapshot recording, live location, and deferred writes.
    public static func clampRatio(_ v: Double) -> Double { min(max(v, 0), 1) }

    /// Largest bounds intersection (displays are sorted left to right; first wins equal-area ties).
    private static func largestIntersection(_ bounds: CGRect, in displays: [Displays.Info]) -> Displays.Info? {
        var best: (info: Displays.Info, area: Double)?
        for info in displays {
            let inter = info.bounds.intersection(bounds)
            guard !inter.isNull, inter.width > 0, inter.height > 0 else { continue }
            let area = Double(inter.width * inter.height)
            if best == nil || area > best!.area { best = (info, area) }
        }
        return best?.info
    }

    /// Display whose center is nearest the window center.
    private static func nearestCenter(_ bounds: CGRect, in displays: [Displays.Info]) -> Displays.Info? {
        displays.min {
            hypot($0.bounds.midX - bounds.midX, $0.bounds.midY - bounds.midY)
                < hypot($1.bounds.midX - bounds.midX, $1.bounds.midY - bounds.midY)
        }
    }
}
