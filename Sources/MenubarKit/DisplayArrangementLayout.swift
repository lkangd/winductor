import Localization
import Core
import CoreGraphics

// Pure arrangement geometry based on the latest observed global point frames (display-presets 07;
// ui-refactor §5.4). Uniformly scale and center the bounding box inside the padded canvas, preserving
// portrait geometry and relative positions. Canvas coordinates share CGDisplayBounds' top-left origin and
// downward Y axis. Labels contain disambiguated display names, regional pixel dimensions, and
// built-in-display status.

/// One display in canvas coordinates.
public struct ArrangedDisplay: Equatable, Identifiable {
    public var id: String { uuid }
    public let uuid: String
    public let name: String
    /// Pixel resolution label: width × height.
    public let resolutionText: String
    /// Built-in displays draw a centered notch; missing legacy data defaults to external.
    public let isBuiltin: Bool
    /// Scaled view rectangle.
    public let rect: CGRect
}

public enum DisplayArrangementLayout {
    /// Map display metadata to canvas rectangles in input order. Empty/degenerate bounds or
    /// insufficient padded space produce no rectangles.
    public static func layout(_ displays: [TopologyDisplayInfo], in canvas: CGSize,
                              padding: CGFloat = 12, localization: Localization = L10n.current) -> [ArrangedDisplay] {
        let frames = displays.map { CGRect(x: $0.frame.x, y: $0.frame.y, width: $0.frame.w, height: $0.frame.h) }
        guard let first = frames.first else { return [] }
        let bounds = frames.dropFirst().reduce(first) { $0.union($1) }
        let available = CGSize(width: canvas.width - padding * 2, height: canvas.height - padding * 2)
        guard bounds.width > 0, bounds.height > 0, available.width > 0, available.height > 0 else { return [] }

        let scale = min(available.width / bounds.width, available.height / bounds.height)
        // Center content by splitting unused space equally.
        let origin = CGPoint(x: padding + (available.width - bounds.width * scale) / 2,
                             y: padding + (available.height - bounds.height * scale) / 2)
        // Disambiguate duplicate display names from left to right, matching
        // TopologyNaming.orderedDisplays and detail cards.
        let leftToRight = displays.sorted { ($0.frame.x, $0.frame.y) < ($1.frame.x, $1.frame.y) }
        let names = Dictionary(zip(leftToRight.map(\.uuid), TopologyNaming.disambiguated(leftToRight.map(\.name))),
                               uniquingKeysWith: { first, _ in first })
        return zip(displays, frames).map { info, frame in
            ArrangedDisplay(
                uuid: info.uuid,
                name: names[info.uuid] ?? info.name,
                resolutionText: "\(localization.number(Double(info.pixelWidth))) × \(localization.number(Double(info.pixelHeight)))",
                isBuiltin: info.isBuiltin ?? false,
                rect: CGRect(x: origin.x + (frame.minX - bounds.minX) * scale,
                             y: origin.y + (frame.minY - bounds.minY) * scale,
                             width: frame.width * scale,
                             height: frame.height * scale))
        }
    }
}
