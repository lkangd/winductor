import AppKit
import XCTest
@testable import MenubarKit

// About title subject is 20% larger than the previous 1.1× cap-height size (ui-refactor 08).
// Independent reference: 34pt heavy font capHeight and the original subject's 841:696 aspect ratio.
@MainActor
final class AboutPageTests: XCTestCase {
    /// Height is 34pt heavy capHeight × 1.1 × 1.2; proportional width avoids distortion.
    func testSubjectIsTwentyPercentLargerThanPreviousSize() throws {
        let subject = try XCTUnwrap(BrandAssets.appIconSubject())
        let capHeight = NSFont.systemFont(ofSize: 34, weight: .heavy).capHeight
        let size = AboutPage.subjectSize(for: subject)
        XCTAssertEqual(size.height, capHeight * 1.1 * 1.2, accuracy: 0.001)
        XCTAssertEqual(size.width / size.height, 841.0 / 696.0, accuracy: 0.001)
        XCTAssertGreaterThan(capHeight, 20, "The 34pt font should have a cap height near 24pt")
    }
}
