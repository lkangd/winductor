import AppKit
import XCTest
import Localization
@testable import MenubarKit

// Menu icon images (ui-refactor 02, spec §4.1/§4.2).
// Seam: MenuBarIconImages.make loads SVG-derived 1×/2× templates using one crop for all frames.
// Independent reference: prototype 21×22pt geometry and badge pixel shape with a transparent ring and hollow exclamation mark.
final class MenuBarIconImagesTests: XCTestCase {
    func testAccessibilityDescriptionsFollowTheApplicationLanguage() throws {
        let expected: [(Language, String, String)] = [
            (.english, "Winductor (Restoring)", "Winductor (Not Ready)"),
            (.simplifiedChinese, "Winductor（恢复中）", "Winductor（未就绪）"),
            (.traditionalChinese, "Winductor（還原中）", "Winductor（尚未就緒）")
        ]
        for (language, restoring, notReady) in expected {
            let images = try XCTUnwrap(MenuBarIconImages.make(localization: Localization(language: language)))
            XCTAssertEqual(images.image(for: .idle).accessibilityDescription, "Winductor")
            XCTAssertEqual(images.image(for: .restoring).accessibilityDescription, restoring)
            XCTAssertEqual(images.image(for: .notReady).accessibilityDescription, notReady)
        }
    }

    private let frames: [MenuBarIconFrame] = [.idle, .restoring, .notReady]

    private func images() throws -> MenuBarIconImages {
        try XCTUnwrap(MenuBarIconImages.make(), "The three scale-specific images in Resources/Brand must load")
    }

    /// All frames, including the badge, are system-tinted templates adapting to light/dark appearance.
    func testAllFramesAreTemplateImages() throws {
        let images = try images()
        for frame in frames {
            XCTAssertTrue(images.image(for: frame).isTemplate, "\(frame)")
        }
    }

    /// Shared 21×22pt dimensions prevent positional jumps across states after the 18pt × 1.35 crop.
    func testFramesShareSizeOfPrototype() throws {
        let images = try images()
        for frame in frames {
            XCTAssertEqual(images.image(for: frame).size, NSSize(width: 21, height: 22), "\(frame)")
        }
    }

    /// The idle window group is vertically centered within ±0.5pt; frame changes do not jump.
    func testIdleBodyIsVerticallyCentered() throws {
        let images = try images()
        let body = images.bodyRect
        XCTAssertEqual(body.minY, images.size.height - body.maxY, accuracy: 0.5)
    }

    /// Repeated frame lookup returns the same cached instance, avoiding rendering or disk reads during 0.6s animation.
    func testFramesAreCached() throws {
        let images = try images()
        for frame in frames {
            XCTAssertTrue(images.image(for: frame) === images.image(for: frame), "\(frame)")
        }
    }

    func testExplicitRepresentationsAndTransparentBackgroundAtBothScales() throws {
        let images = try images()
        for frame in frames {
            let image = images.image(for: frame)
            let reps = image.representations.compactMap { $0 as? NSBitmapImageRep }
            XCTAssertEqual(reps.count, 2)
            XCTAssertEqual(reps.map(\.pixelsWide).sorted(), [21, 42])
            for rep in reps {
                XCTAssertEqual(rep.size, NSSize(width: 21, height: 22))
                XCTAssertEqual(rep.pixelsHigh * 21, rep.pixelsWide * 22)
                XCTAssertTrue(rep.hasAlpha)
                for (x, y) in [(0, 0), (rep.pixelsWide - 1, 0), (0, rep.pixelsHigh - 1), (rep.pixelsWide - 1, rep.pixelsHigh - 1)] {
                    XCTAssertEqual(rep.colorAt(x: x, y: y)?.alphaComponent, 0)
                }
                // The common crop leaves no fully opaque pixel touching a frame edge.
                let edges = (0..<rep.pixelsWide).flatMap { [($0, 0), ($0, rep.pixelsHigh - 1)] }
                    + (0..<rep.pixelsHigh).flatMap { [(0, $0), (rep.pixelsWide - 1, $0)] }
                XCTAssertTrue(edges.allSatisfy { (rep.colorAt(x: $0.0, y: $0.1)?.alphaComponent ?? 1) < 0.9 }, "\(frame) edge clipping")
            }
        }
    }

    func testWindowBodiesStayPixelAlignedBetweenIdleAndRestoringAtBothScales() throws {
        for scale in [1, 2] {
            let idle = try XCTUnwrap(BrandAssets.menuBarRepresentation(.idle, scale: scale))
            let restoring = try XCTUnwrap(BrandAssets.menuBarRepresentation(.restoring, scale: scale))
            // Left satellite window is unchanged in the SVG, away from rays and interior restore arrows.
            for y in (10 * scale)..<(17 * scale) {
                for x in 0..<(4 * scale) {
                    XCTAssertEqual(idle.colorAt(x: x, y: y)?.alphaComponent ?? 0,
                                   restoring.colorAt(x: x, y: y)?.alphaComponent ?? 0, accuracy: 0.01)
                }
            }
        }
    }

    /// Badge radius stays approximately 3.6pt independently of image scale.
    func testBadgeRadius() {
        XCTAssertEqual(MenuBarIconImages.badgeRadius, 3.6, accuracy: 0.1)
    }

    /// Verify 1×/2× pixels: opaque disc, hollow exclamation stroke/dot, and a transparent ring over formerly opaque content.
    /// Anchor the badge inside the subject's lower-right bounds; all pixels outside it match idle.
    func testNotReadyBadgeIsKnockedOutExclamation() throws {
        let images = try images()
        for scale: CGFloat in [1, 2] {
            let idle = render(images.image(for: .idle), scale: scale)
            let badge = render(images.image(for: .notReady), scale: scale)
            let center = images.badgeCenter
            let radius = MenuBarIconImages.badgeRadius
            let body = images.bodyRect

            XCTAssertTrue(body.contains(center), "Badge center must lie inside the subject near its lower-right corner")
            XCTAssertGreaterThan(center.x, body.midX)
            XCTAssertLessThan(center.y, body.midY)

            XCTAssertGreaterThan(alpha(badge, center.x + 2.2, center.y), 0.9, "Badge disc must be opaque")
            XCTAssertLessThan(alpha(badge, center.x, center.y + 1.2), 0.1, "Exclamation stroke must be transparent")
            // A 1px circular knockout retains antialiased corner coverage.
            XCTAssertLessThan(alpha(badge, center.x, center.y - 1.65), scale == 1 ? 0.35 : 0.1, "Exclamation dot must be transparent")

            let ring = CGPoint(x: center.x - radius - 0.55, y: center.y)
            XCTAssertGreaterThan(alpha(idle, ring.x, ring.y), 0.9, "The sampled idle pixel must be inside the subject")
            // At 1x the 1.1pt curved ring straddles pixel edges; it must still visibly separate the badge.
            XCTAssertLessThan(alpha(badge, ring.x, ring.y), scale == 1 ? 0.55 : 0.1, "Badge outer ring must be transparent")

            let farPoint = CGPoint(x: body.minX + 3, y: body.midY)
            XCTAssertEqual(alpha(badge, farPoint.x, farPoint.y), alpha(idle, farPoint.x, farPoint.y), accuracy: 0.01)
        }
    }

    /// Missing assets make make() return nil for the caller's fallback.
    func testMissingSourcesReturnNil() throws {
        let empty = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-empty-\(UUID().uuidString).app")
        try FileManager.default.createDirectory(at: empty.appendingPathComponent("Contents/Resources"),
                                                withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: empty) }
        let bundle = try XCTUnwrap(Bundle(url: empty))
        XCTAssertNil(MenuBarIconImages.make(bundle: bundle))
    }

    // MARK: Pixel reading at 1×/2× with point coordinates and upward y.

    private func render(_ image: NSImage, scale: CGFloat = 2) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width * scale),
                                   pixelsHigh: Int(image.size.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                   hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private func alpha(_ rep: NSBitmapImageRep, _ x: CGFloat, _ y: CGFloat) -> CGFloat {
        let scale = CGFloat(rep.pixelsWide) / rep.size.width
        let px = Int(x * scale)
        let py = rep.pixelsHigh - 1 - Int(y * scale)
        return rep.colorAt(x: px, y: py)?.alphaComponent ?? 0
    }
}
