import Localization
import Core
import CoreGraphics
import XCTest
@testable import MenubarKit

// Public DisplayArrangementLayout geometry (display-presets §6.4). Expected rectangles are independently
// hand-calculated uniform scaling and centering results; coordinates have a top-left origin and downward Y
// axis.
final class DisplayArrangementLayoutTests: XCTestCase {
    func testResolutionUsesRegionWithoutTranslatingDisplayName() {
        for language in Language.allCases {
            let arranged = DisplayArrangementLayout.layout([display("a", 0, 0, 1920, 1080, name: "外部 Display")],
                in: CGSize(width: 240, height: 150), localization: Localization(language: language, region: Locale(identifier: "de_DE")))
            XCTAssertEqual(arranged.first?.name, "外部 Display")
            XCTAssertEqual(arranged.first?.resolutionText, "3.840 × 2.160")
        }
    }

    private func display(_ uuid: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double,
                         name: String = "屏", pixels: (Int, Int)? = nil, rotation: Int = 0) -> TopologyDisplayInfo {
        TopologyDisplayInfo(uuid: uuid, name: name, frame: SnapshotDisplayFrame(x: x, y: y, w: w, h: h),
                            pixelWidth: pixels?.0 ?? Int(w) * 2, pixelHeight: pixels?.1 ?? Int(h) * 2,
                            rotation: rotation)
    }

    /// Two side-by-side screens scale uniformly and center on the short axis.
    func testSideBySideScreensScaleToFitAndCenterVertically() {
        let arranged = DisplayArrangementLayout.layout(
            [display("a", 0, 0, 2000, 1000), display("b", 2000, 0, 2000, 1000)],
            in: CGSize(width: 400, height: 300), padding: 0)

        XCTAssertEqual(arranged.map(\.uuid), ["a", "b"])
        XCTAssertEqual(arranged.map(\.rect), [
            CGRect(x: 0, y: 100, width: 200, height: 100),
            CGRect(x: 200, y: 100, width: 200, height: 100),
        ])
    }

    /// Preserve a right-hand portrait display's relative negative-Y offset and tall geometry.
    func testPortraitScreenDrawnTallAtItsRelativeOffset() {
        let arranged = DisplayArrangementLayout.layout(
            [display("main", 0, 0, 1920, 1080), display("tall", 1920, -420, 1080, 1920, rotation: 90)],
            in: CGSize(width: 300, height: 300), padding: 0)

        XCTAssertEqual(arranged.map(\.rect), [
            CGRect(x: 0, y: 96, width: 192, height: 108),
            CGRect(x: 192, y: 54, width: 108, height: 192),
        ])
    }

    /// Vertically constrained stacked displays center horizontally, preserving the narrower upper display's offset.
    func testStackedScreensKeepVerticalOrderAndHorizontalOffset() {
        let arranged = DisplayArrangementLayout.layout(
            [display("main", 0, 0, 2560, 1440), display("top", 320, -1080, 1920, 1080)],
            in: CGSize(width: 512, height: 252), padding: 0)

        XCTAssertEqual(arranged.map(\.rect), [
            CGRect(x: 128, y: 108, width: 256, height: 144),
            CGRect(x: 160, y: 0, width: 192, height: 108),
        ])
    }

    /// Four-screen grid: available canvas excludes padding on every edge.
    func testFourScreenGridRespectsPadding() {
        let arranged = DisplayArrangementLayout.layout(
            [display("tl", 0, 0, 1000, 500), display("tr", 1000, 0, 1000, 500),
             display("bl", 0, 500, 1000, 500), display("br", 1000, 500, 1000, 500)],
            in: CGSize(width: 220, height: 120), padding: 10)

        XCTAssertEqual(arranged.map(\.rect), [
            CGRect(x: 10, y: 10, width: 100, height: 50),
            CGRect(x: 110, y: 10, width: 100, height: 50),
            CGRect(x: 10, y: 60, width: 100, height: 50),
            CGRect(x: 110, y: 60, width: 100, height: 50),
        ])
    }

    /// Labels preserve display names and regional pixel dimensions. Built-in status controls the notch;
    /// missing legacy data is external.
    func testLabelsCarryNameAndPixelResolution() {
        let arranged = DisplayArrangementLayout.layout(
            [display("a", 0, 0, 1920, 1080, name: "DELL U2723QE", pixels: (3840, 2160))],
            in: CGSize(width: 100, height: 100))

        XCTAssertEqual(arranged.first?.name, "DELL U2723QE")
        XCTAssertEqual(arranged.first?.resolutionText, "3,840 × 2,160")
        XCTAssertEqual(arranged.first?.isBuiltin, false)

        var builtin = display("b", 0, 0, 1512, 982)
        builtin.isBuiltin = true
        XCTAssertEqual(DisplayArrangementLayout.layout([builtin], in: CGSize(width: 100, height: 100)).first?.isBuiltin,
                       true)
    }

    /// Duplicate names receive arrangement-order #n suffixes matching detail cards.
    func testSameNamedScreensDisambiguatedLikeDetailCards() {
        let arranged = DisplayArrangementLayout.layout(
            [display("a", 0, 0, 2560, 1440, name: "DELL"), display("b", 2560, 0, 2560, 1440, name: "DELL"),
             display("c", 5120, 0, 1512, 982, name: "内置")],
            in: CGSize(width: 300, height: 100))

        XCTAssertEqual(arranged.map(\.name), ["DELL #1", "DELL #2", "内置"])
    }

    /// No displays or insufficient padded canvas returns an empty result without division by zero.
    func testEmptyInputOrDegenerateCanvasYieldsNothing() {
        XCTAssertEqual(DisplayArrangementLayout.layout([], in: CGSize(width: 100, height: 100)), [])
        XCTAssertEqual(DisplayArrangementLayout.layout([display("a", 0, 0, 100, 100)],
                                                       in: CGSize(width: 10, height: 10), padding: 10), [])
    }
}
