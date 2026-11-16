import AppKit
import SwiftUI

// Brand asset loading (ui-refactor 01, spec §3; transparent subject introduced in 08).
// Resources/Brand contains final-size 1×/2× monochrome menu templates and transparent AppIconSubject.png.
// The subject was extracted and alpha-cropped by Scripts/brand-subject.swift; AppIcon.icon is compiled only by make-app.sh.
// Brand images use explicit resource lookup rather than SwiftPM's default Bundle.module app layout,
// which can mask packaging errors or fail when the generated bundle is absent.
// In a packaged app, load only Contents/Resources, populated by make-app.sh.
// Missing assets return nil; never fall back to the source tree for packaged execution.
// In swift test/run, use Resources/Brand under RuntimeBundle.sourceTreeRoot.
// These images serve menu icons, the About title subject, and the permission header's 64pt subject.

public enum BrandAssets {
    /// Three menu bar image states.
    public enum MenuBarArt: CaseIterable {
        case idle
        case restoring
        case notReady
    }

    /// App icon continuous corner radius as a fraction of the side length (spec §3).
    public static let appIconCornerRatio: CGFloat = 0.225

    /// Subject position inside the approved white icon, in side-length fractions; y increases downward.
    /// Approved subject bounds: x 92…919, y 142…826 within 1024×1024.
    static let appIconSubjectFrame = CGRect(x: 92.0 / 1024, y: 142.0 / 1024, width: 828.0 / 1024, height: 685.0 / 1024)

    /// Final-size PNG rasterized directly from SVG using the shared crop (21×22 / 42×44 pixels).
    public static func menuBarRepresentation(_ art: MenuBarArt, scale: Int, bundle: Bundle = .main) -> NSBitmapImageRep? {
        guard scale == 1 || scale == 2 else { return nil }
        let url = directory(for: bundle).appendingPathComponent(menuBarFileName(art, scale: scale))
        return NSImageRep(contentsOf: url) as? NSBitmapImageRep
    }

    /// Transparent conductor and three windows, without white background or shadow; cropped to alpha bounds.
    /// Logical size equals pixel size (841×696); callers scale proportionally. Decode once per resource directory.
    public static func appIconSubject(bundle: Bundle = .main) -> NSImage? {
        let url = directory(for: bundle).appendingPathComponent(appIconSubjectFileName)
        return subjectCache.image(for: url)
    }

    /// UI app icon: a white square with continuous corners and no outline, containing the approved subject composition.
    /// Render lazily at the requested resolution.
    public static func appIcon(side: CGFloat, bundle: Bundle = .main) -> NSImage? {
        guard let subject = appIconSubject(bundle: bundle) else { return nil }
        let radius = side * appIconCornerRatio
        let frame = appIconSubjectFrame
        return NSImage(size: NSSize(width: side, height: side), flipped: false) { rect in
            guard let ctx = NSGraphicsContext.current?.cgContext else { return false }
            ctx.saveGState()
            ctx.addPath(RoundedRectangle(cornerRadius: radius, style: .continuous).path(in: rect).cgPath)
            ctx.clip()
            ctx.setFillColor(.white)
            ctx.fill(rect)
            subject.draw(in: NSRect(x: rect.minX + frame.minX * rect.width,
                                    y: rect.minY + (1 - frame.maxY) * rect.height,
                                    width: frame.width * rect.width, height: frame.height * rect.height))
            ctx.restoreGState()
            return true
        }
    }

    // MARK: - Resource locations

    /// Repository asset directory: Resources/Brand.
    static let sourceTreeDirectory = RuntimeBundle.sourceTreeRoot
        .appendingPathComponent("Resources/Brand", isDirectory: true)

    static let appIconSubjectFileName = "AppIconSubject.png"

    static func menuBarFileName(_ art: MenuBarArt, scale: Int) -> String {
        let name: String
        switch art {
        case .idle: name = "Idle"
        case .restoring: name = "Restoring"
        case .notReady: name = "NotReady"
        }
        return "MenuBar\(name)\(scale == 2 ? "@2x" : "").png"
    }

    private static func directory(for bundle: Bundle) -> URL {
        if RuntimeBundle.isApp(bundle) {
            return bundle.resourceURL ?? bundle.bundleURL.appendingPathComponent("Contents/Resources")
        }
        return sourceTreeDirectory
    }
}

/// Decoded subjects cached by file URL; do not cache misses, so newly available resources can be retried.
private final class BrandImageCache: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [URL: NSImage] = [:]

    func image(for url: URL) -> NSImage? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = images[url] { return cached }
        guard let rep = NSImageRep(contentsOf: url) else { return nil }
        rep.size = NSSize(width: rep.pixelsWide, height: rep.pixelsHigh)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        images[url] = image
        return image
    }
}

private extension BrandAssets {
    static let subjectCache = BrandImageCache()
}
