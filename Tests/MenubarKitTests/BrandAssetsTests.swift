import AppKit
import XCTest
@testable import MenubarKit

// Brand resource entry points (ui-refactor 01, spec §3); transparent subject supplies UI app icons from 08 onward.
// Seams: loading three menu frame/scale pairs, transparent subject, and rounded white UI icon.
// Expected dimensions come from the assets: 21×22 / 42×44 RGBA menu frames and 841×696 alpha-cropped subject.
// Non-app execution reads Resources/Brand; packaged apps read only Contents/Resources.
// A temporary app fixture verifies missing packaged resources fail instead of falling back to the checkout.
final class BrandAssetsTests: XCTestCase {
    func testMenuBarFinalRepresentationsLoadAtBothScalesWithAlpha() throws {
        for art in BrandAssets.MenuBarArt.allCases {
            for scale in [1, 2] {
                let rep = try XCTUnwrap(BrandAssets.menuBarRepresentation(art, scale: scale))
                XCTAssertEqual(rep.pixelsWide, 21 * scale)
                XCTAssertEqual(rep.pixelsHigh, 22 * scale)
                XCTAssertTrue(rep.hasAlpha)
            }
            XCTAssertNil(BrandAssets.menuBarRepresentation(art, scale: 3))
        }
        let idle = try XCTUnwrap(BrandAssets.menuBarRepresentation(.idle, scale: 2))
        let restoring = try XCTUnwrap(BrandAssets.menuBarRepresentation(.restoring, scale: 2))
        XCTAssertNotEqual(idle.representation(using: .png, properties: [:]), restoring.representation(using: .png, properties: [:]))
    }

    // MARK: App icon

    /// Transparent 841×696 subject has pixel-equal logical size; outer white background is removed with transparent corners.
    /// Internal white details remain opaque, including bow tie, window dots, and face.
    func testAppIconSubjectIsTransparentWithInteriorWhitesKept() throws {
        let image = try XCTUnwrap(BrandAssets.appIconSubject())
        XCTAssertEqual(image.size, NSSize(width: 841, height: 696))
        let rep = try XCTUnwrap(image.representations.first as? NSBitmapImageRep)
        XCTAssertTrue(rep.hasAlpha)
        let last = (x: rep.pixelsWide - 1, y: rep.pixelsHigh - 1)
        for (x, y) in [(0, 0), (last.x, 0), (0, last.y), (last.x, last.y), (590, 40)] {
            XCTAssertEqual(alpha(rep, x, y), 0, accuracy: 0.01, "(\(x),\(y)) must be removed background")
        }
        for (x, y, what) in [(410, 600, "bow tie"), (65, 305, "green window dot"), (400, 500, "face")] {
            let color = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
            XCTAssertEqual(color.alphaComponent, 1, accuracy: 0.01, "\(what) must be opaque")
            XCTAssertGreaterThan(color.brightnessComponent, 0.9, "\(what) must remain white")
        }
    }

    /// Alpha crop has nonzero pixels on every edge, with no extra transparent padding.
    func testAppIconSubjectIsTrimmedToAlphaBounds() throws {
        let rep = try XCTUnwrap(BrandAssets.appIconSubject()?.representations.first as? NSBitmapImageRep)
        let w = rep.pixelsWide, h = rep.pixelsHigh
        let edges: [(String, [(Int, Int)])] = [
            ("top", (0 ..< w).map { ($0, 0) }), ("bottom", (0 ..< w).map { ($0, h - 1) }),
            ("left", (0 ..< h).map { (0, $0) }), ("right", (0 ..< h).map { (w - 1, $0) }),
        ]
        for (name, points) in edges {
            XCTAssertTrue(points.contains { alpha(rep, $0.0, $0.1) > 0 }, "The \(name) edge is entirely transparent; the image is not cropped")
        }
    }

    /// Decode once for each resource directory.
    func testAppIconSubjectIsCached() throws {
        let first = try XCTUnwrap(BrandAssets.appIconSubject())
        XCTAssertTrue(first === BrandAssets.appIconSubject())
    }

    /// Requested logical side length is honored for About and permission icons (spec §3).
    func testAppIconHasRequestedSide() throws {
        for side: CGFloat in [36, 64] {
            let image = try XCTUnwrap(BrandAssets.appIcon(side: side))
            XCTAssertEqual(image.size, NSSize(width: side, height: side))
        }
    }

    /// Continuous corners at side × 0.225 leave corners transparent; white center and edge midpoints have no outline or inset.
    func testAppIconIsClippedToRoundedCornersWithoutStroke() throws {
        let image = try XCTUnwrap(BrandAssets.appIcon(side: 36))
        let rep = render(image, scale: 2)
        let last = rep.pixelsWide - 1
        XCTAssertEqual(rep.pixelsWide, 72)

        for (x, y) in [(1, 1), (last - 1, 1), (1, last - 1), (last - 1, last - 1)] {
            XCTAssertEqual(alpha(rep, x, y), 0, accuracy: 0.01, "Corner (\(x),\(y)) must be transparent")
        }
        XCTAssertEqual(alpha(rep, 36, 36), 1, accuracy: 0.01, "The center must be opaque")
        for (x, y) in [(36, 0), (36, last), (0, 36), (last, 36)] {
            let color = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
            XCTAssertGreaterThan(color.alphaComponent, 0.9, "Edge midpoint (\(x),\(y)) must be opaque to the edge")
            XCTAssertGreaterThan(color.brightnessComponent, 0.85, "Edge midpoint (\(x),\(y)) must be white background rather than an outline")
        }
    }

    // MARK: Packaged app resource locations

    /// Load scale-specific menu PNGs and AppIconSubject.png from Contents/Resources, matching make-app.sh.
    func testInsideAppBundleLoadsFromContentsResources() throws {
        let app = try makeFakeApp(populated: true)
        let bundle = try XCTUnwrap(Bundle(url: app))
        for art in BrandAssets.MenuBarArt.allCases {
            for scale in [1, 2] {
                let rep = try XCTUnwrap(BrandAssets.menuBarRepresentation(art, scale: scale, bundle: bundle))
                XCTAssertEqual(rep.pixelsWide, 21 * scale)
            }
        }
        XCTAssertNotNil(MenuBarIconImages.make(bundle: bundle))
        let subject = try XCTUnwrap(BrandAssets.appIconSubject(bundle: bundle))
        XCTAssertEqual(subject.size, NSSize(width: 841, height: 696))
        let icon = try XCTUnwrap(BrandAssets.appIcon(side: 64, bundle: bundle))
        XCTAssertEqual(icon.size, NSSize(width: 64, height: 64))
    }

    /// Missing packaged resources must fail without falling back to the source tree and hiding packaging omissions.
    func testInsideAppBundleDoesNotFallBackToSourceTree() throws {
        let app = try makeFakeApp(populated: false)
        let bundle = try XCTUnwrap(Bundle(url: app))
        for art in BrandAssets.MenuBarArt.allCases {
            for scale in [1, 2] {
                XCTAssertNil(BrandAssets.menuBarRepresentation(art, scale: scale, bundle: bundle))
            }
        }
        XCTAssertNil(MenuBarIconImages.make(bundle: bundle))
        XCTAssertNil(BrandAssets.appIconSubject(bundle: bundle))
        XCTAssertNil(BrandAssets.appIcon(side: 36, bundle: bundle))
    }

    /// Packaging gate: modern icons use Composer; legacy notification consumers have a complete separate icns.
    /// WINDUCTOR_APP_BUNDLE_PATH=<app> swift test --filter testPackagedAppHasCompleteLegacyIcon
    func testPackagedAppHasCompleteLegacyIcon() throws {
        guard let path = ProcessInfo.processInfo.environment["WINDUCTOR_APP_BUNDLE_PATH"] else {
            throw XCTSkip("No app supplied for acceptance verification")
        }
        let bundle = try XCTUnwrap(Bundle(path: path))
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleIconName") as? String, "AppIcon")
        XCTAssertEqual(bundle.object(forInfoDictionaryKey: "CFBundleIconFile") as? String, "AppIconLegacy")
        let file = try XCTUnwrap(bundle.url(forResource: "AppIconLegacy", withExtension: "icns"))
        let reps = try XCTUnwrap(NSImageRep.imageReps(withContentsOf: file))
        XCTAssertEqual(Set(reps.map(\.pixelsWide)), [16, 32, 64, 128, 256, 512, 1024])
        for rep in reps {
            XCTAssertEqual(rep.pixelsWide, rep.pixelsHigh)
        }
        let image = try XCTUnwrap(NSImage(contentsOf: file))
        image.size = NSSize(width: 64, height: 64)
        let bitmap = render(image, scale: 1)
        let colorful = (0..<64).reduce(0) { count, y in
            count + (0..<64).filter { x in
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return false }
                return color.alphaComponent > 0.9 && color.saturationComponent > 0.25
            }.count
        }
        XCTAssertGreaterThan(colorful, 200, "Must contain the colorful brand subject, not an empty or generic grid image")
    }

    func testMissingRetinaFrameFailsRatherThanFallingBackToSourceTree() throws {
        let app = try makeFakeApp(populated: true)
        try FileManager.default.removeItem(at: app.appendingPathComponent("Contents/Resources/MenuBarNotReady@2x.png"))
        XCTAssertNil(MenuBarIconImages.make(bundle: try XCTUnwrap(Bundle(url: app))))
    }

    func testPackagedAppContainsAllFinalMenuBarResources() throws {
        guard let path = ProcessInfo.processInfo.environment["WINDUCTOR_APP_BUNDLE_PATH"] else {
            throw XCTSkip("No app supplied for acceptance verification")
        }
        let bundle = try XCTUnwrap(Bundle(path: path))
        XCTAssertNotNil(MenuBarIconImages.make(bundle: bundle))
        for art in BrandAssets.MenuBarArt.allCases {
            for scale in [1, 2] {
                let name = BrandAssets.menuBarFileName(art, scale: scale)
                let packaged = try Data(contentsOf: bundle.resourceURL!.appendingPathComponent(name))
                XCTAssertEqual(packaged, try Data(contentsOf: BrandAssets.sourceTreeDirectory.appendingPathComponent(name)))
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: bundle.resourceURL!.appendingPathComponent("MenuBarIdle_128px.png").path))
    }

    // MARK: - Helpers

    private func render(_ image: NSImage, scale: CGFloat) -> NSBitmapImageRep {
        let pixels = Int(image.size.width * scale)
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    private func alpha(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> CGFloat {
        rep.colorAt(x: x, y: y)?.alphaComponent ?? -1
    }

    /// Temporary app fixture optionally populated with make-app.sh's menu frames and transparent subject.
    private func makeFakeApp(populated: Bool) throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("BrandAssetsTests-\(UUID().uuidString)")
        addTeardownBlock { try? fm.removeItem(at: root) }
        let app = root.appendingPathComponent("Fake.app")
        let resources = app.appendingPathComponent("Contents/Resources")
        try fm.createDirectory(at: resources, withIntermediateDirectories: true)
        let plist: [String: Any] = ["CFBundleIdentifier": "test.fake", "CFBundlePackageType": "APPL"]
        try (plist as NSDictionary).write(to: app.appendingPathComponent("Contents/Info.plist"))
        guard populated else { return app }

        let source = BrandAssets.sourceTreeDirectory
        for art in BrandAssets.MenuBarArt.allCases {
            for scale in [1, 2] {
                let name = BrandAssets.menuBarFileName(art, scale: scale)
                try fm.copyItem(at: source.appendingPathComponent(name), to: resources.appendingPathComponent(name))
            }
        }
        let subject = BrandAssets.appIconSubjectFileName
        try fm.copyItem(at: source.appendingPathComponent(subject), to: resources.appendingPathComponent(subject))
        return app
    }
}
