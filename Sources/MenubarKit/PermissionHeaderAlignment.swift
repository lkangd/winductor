import AppKit
import CoreText
import SwiftUI

/// Align visible content, not transparent canvases or font line boxes: alpha centroid for icons, glyph edges for text.
enum PermissionHeaderAlignment {
    private enum VisualCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat { dimensions[VerticalAlignment.center] }
    }

    static let vertical = VerticalAlignment(VisualCenter.self)

    static func iconCenter(_ image: NSImage, side: CGFloat) -> CGFloat {
        let height = min(side, side * image.size.height / image.size.width)
        return (side - height) / 2 + height * alphaCentroidY(image)
    }

    /// Image rows run top to bottom. Sum bitmap values without allocating NSColor per pixel; transparent/unknown formats use the geometric center.
    static func alphaCentroidY(_ image: NSImage) -> CGFloat {
        guard let rep = image.representations.first as? NSBitmapImageRep,
              rep.hasAlpha, !rep.isPlanar, rep.bitsPerSample == 8,
              let data = rep.bitmapData else { return 0.5 }
        let alpha = rep.bitmapFormat.contains(.alphaFirst) ? 0 : rep.samplesPerPixel - 1
        var total: Double = 0, weighted: Double = 0
        for y in 0..<rep.pixelsHigh {
            var row: Double = 0
            for x in 0..<rep.pixelsWide {
                row += Double(data[y * rep.bytesPerRow + x * rep.samplesPerPixel + alpha])
            }
            total += row
            weighted += row * (Double(y) + 0.5)
        }
        return total > 0 ? CGFloat(weighted / total / Double(rep.pixelsHigh)) : 0.5
    }

    /// SwiftUI baselines increase downward while Core Text glyph y increases upward; support the last baseline of wrapped captions.
    static func textCenter(firstBaseline: CGFloat, lastBaseline: CGFloat, title: String, subtitle: String) -> CGFloat {
        let top = firstBaseline - inkBounds(title, font: .systemFont(ofSize: 20, weight: .bold)).maxY
        let bottom = lastBaseline - inkBounds(subtitle, font: .systemFont(ofSize: 12)).minY
        return (top + bottom) / 2
    }

    private static func inkBounds(_ text: String, font: NSFont) -> CGRect {
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [.font: font]))
        return CTLineGetImageBounds(line, nil)
    }
}
