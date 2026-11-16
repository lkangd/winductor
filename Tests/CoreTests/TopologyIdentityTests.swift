import CoreGraphics
import XCTest
import Localization
@testable import Core

// TopologyIdentityTests — topology identity acceptance (spec §3.1/§3.2/§3.3, ADR 0002).
// Seam: ObservedTopology(screens:) (pure: display list → identity + presentation data + mirroring flag).
// CGDisplayBounds coordinates: origin at main display's top-left, points with y increasing downward.
final class TopologyIdentityTests: XCTestCase {
    private let main = "11111111-1111-1111-1111-111111111111"
    private let laptop = "22222222-2222-2222-2222-222222222222"
    private let side = "33333333-3333-3333-3333-333333333333"

    private func screen(_ uuid: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat,
                        rotation: Int = 0, mirrored: Bool = false, name: String = "D",
                        pixels: (Int, Int)? = nil) -> TopologyScreen {
        TopologyScreen(uuid: uuid, name: name, frame: CGRect(x: x, y: y, width: w, height: h),
                       pixelWidth: pixels?.0 ?? Int(w * 2), pixelHeight: pixels?.1 ?? Int(h * 2),
                       rotation: rotation, isMirrored: mirrored)
    }

    private func key(_ screens: [TopologyScreen]) -> String {
        ObservedTopology(screens: screens).identity.key
    }

    func testDisplayNameLocalizesOnlyMissingExternalNames() {
        let cases: [(Language, String)] = [
            (.english, "Display 42"),
            (.simplifiedChinese, "屏幕 42"),
            (.traditionalChinese, "螢幕 42")
        ]
        for (language, expected) in cases {
            let localization = Localization(language: language, region: Locale(identifier: "ar_EG"))
            XCTAssertEqual(Displays.localizedName(for: 42, localization: localization, nameProvider: { _ in nil }), expected)
            XCTAssertEqual(Displays.localizedName(for: 42, localization: localization,
                                                  nameProvider: { _ in "外接螢幕 — Studio" }), "外接螢幕 — Studio")
        }
    }

    /// Baseline three displays: built-in on left, main in middle, portrait on right (rotation 90).
    private func home() -> [TopologyScreen] {
        [screen(laptop, -1512, 400, 1512, 982),
         screen(main, 0, 0, 2560, 1440),
         screen(side, 2560, -200, 1440, 2560, rotation: 90)]
    }

    // MARK: Enumeration order independence

    func testKeyIsIndependentOfEnumerationOrder() {
        let screens = home()
        XCTAssertEqual(key(screens), key(screens.reversed()))
        XCTAssertEqual(key(screens), key([screens[1], screens[2], screens[0]]))
        XCTAssertEqual(ObservedTopology(screens: screens).identity.canonicalDescription,
                       ObservedTopology(screens: screens.reversed()).identity.canonicalDescription)
    }

    // MARK: spec §3.1 scenarios

    /// Drag right portrait display to the left (left of built-in) → different topology.
    func testMovingScreenToAnotherEdgeChangesKey() {
        var moved = home()
        moved[2] = screen(side, -1512 - 1440, -100, 1440, 2560, rotation: 90)
        XCTAssertNotEqual(key(home()), key(moved))
    }

    /// Drag right portrait display slightly upward in System Settings (edge offset changes) → same topology.
    func testNudgingAlongSameEdgeKeepsKey() {
        var nudged = home()
        nudged[2] = screen(side, 2560, -600, 1440, 2560, rotation: 90)
        XCTAssertEqual(key(home()), key(nudged))
    }

    /// Middle display resolution 4K → 1440p: point size changes, right display origin shifts → same topology.
    func testChangingResolutionKeepsKey() {
        let changed = [screen(laptop, -1512, 400, 1512, 982),
                       screen(main, 0, 0, 3840, 2160, pixels: (3840, 2160)),
                       screen(side, 3840, -200, 1440, 2560, rotation: 90)]
        XCTAssertEqual(key(home()), key(changed))
    }

    /// Change main display (built-in becomes origin): translate all frames together → same topology.
    func testChangingPrimaryKeepsKey() {
        let shifted = home().map {
            screen($0.uuid, $0.frame.minX + 1512, $0.frame.minY - 400, $0.frame.width, $0.frame.height,
                   rotation: $0.rotation)
        }
        XCTAssertEqual(key(home()), key(shifted))
    }

    /// Rotate portrait back to landscape → different topology.
    func testRotationChangesKey() {
        var rotated = home()
        rotated[2] = screen(side, 2560, 0, 2560, 1440, rotation: 0)
        XCTAssertNotEqual(key(home()), key(rotated))
    }

    /// Resolution changes shift other origins: translation + scaling retain the same key.
    func testWholeLayoutTranslatedAndScaledKeepsKey() {
        let drifted = home().map {
            screen($0.uuid, $0.frame.minX * 1.5 - 300, $0.frame.minY * 1.5 + 77,
                   $0.frame.width * 1.5, $0.frame.height * 1.5, rotation: $0.rotation)
        }
        XCTAssertEqual(key(home()), key(drifted))
    }

    /// Contact tolerance: coordinate rounding (1pt gap/overlap) does not affect adjacency.
    func testAdjacencyToleratesRoundingError() {
        let jittered = [screen(laptop, -1513, 400, 1512, 982),
                        screen(main, 0, 0, 2560, 1440),
                        screen(side, 2559, -200, 1440, 2560, rotation: 90)]
        XCTAssertEqual(key(home()), key(jittered))
    }

    /// Different UUID set → different topology (replace one display with the same arrangement).
    func testDifferentDisplaySetChangesKey() {
        var swapped = home()
        swapped[0] = screen("44444444-4444-4444-4444-444444444444", -1512, 400, 1512, 982)
        XCTAssertNotEqual(key(home()), key(swapped))
    }

    // MARK: Display count and arrangement

    func testSingleScreenKeyIgnoresResolutionAndOrigin() {
        XCTAssertEqual(key([screen(laptop, 0, 0, 1512, 982)]),
                       key([screen(laptop, 0, 0, 1800, 1169)]))
        XCTAssertNotEqual(key([screen(laptop, 0, 0, 1512, 982)]),
                          key([screen(main, 0, 0, 1512, 982)]))
    }

    /// Swap two displays left/right → different topology.
    func testTwoScreensSwappingSidesChangesKey() {
        let a = [screen(laptop, -1512, 200, 1512, 982), screen(main, 0, 0, 2560, 1440)]
        let b = [screen(laptop, 2560, 200, 1512, 982), screen(main, 0, 0, 2560, 1440)]
        XCTAssertNotEqual(key(a), key(b))
    }

    /// Vertical stack: swapping top/bottom changes key; horizontal offset preserves key.
    func testStackedVertically() {
        let stacked = [screen(main, 0, 0, 2560, 1440), screen(laptop, 500, 1440, 1512, 982)]
        let offset = [screen(main, 0, 0, 2560, 1440), screen(laptop, 0, 1440, 1512, 982)]
        let flipped = [screen(main, 0, 0, 2560, 1440), screen(laptop, 500, -982, 1512, 982)]
        XCTAssertEqual(key(stacked), key(offset))
        XCTAssertNotEqual(key(stacked), key(flipped))
        XCTAssertNotEqual(key(stacked), key([screen(main, 0, 0, 2560, 1440), screen(laptop, 2560, 0, 1512, 982)]),
                          "Below and right are different edges")
    }

    /// L shape: B right of A, C below A; move C below B → different topology.
    func testLShape() {
        let a = main, b = laptop, c = side
        let lShape = [screen(a, 0, 0, 1920, 1080), screen(b, 1920, 0, 1920, 1080), screen(c, 0, 1080, 1920, 1080)]
        let other = [screen(a, 0, 0, 1920, 1080), screen(b, 1920, 0, 1920, 1080), screen(c, 1920, 1080, 1920, 1080)]
        XCTAssertNotEqual(key(lShape), key(other))
        XCTAssertEqual(key(lShape), key(lShape.reversed()))
    }

    /// Four displays: two above main (edge order) + one right. Leave a gap between the top two (not adjacent to each other);
    /// order still contributes to identity: swap them → different topology.
    func testFourScreensOrderAlongSharedEdge() {
        let t1 = "55555555-5555-5555-5555-555555555555", t2 = "66666666-6666-6666-6666-666666666666"
        let base = [screen(main, 0, 0, 3840, 2160),
                    screen(t1, 200, -900, 1600, 900),
                    screen(t2, 2000, -900, 1600, 900),
                    screen(side, 3840, 0, 1440, 2560, rotation: 90)]
        let swapped = [screen(main, 0, 0, 3840, 2160),
                       screen(t2, 200, -900, 1600, 900),
                       screen(t1, 2000, -900, 1600, 900),
                       screen(side, 3840, 0, 1440, 2560, rotation: 90)]
        // Offset each along its edge (still not touching); move right display upward.
        let shifted = [screen(main, 0, 0, 3840, 2160),
                       screen(t1, 0, -900, 1600, 900),
                       screen(t2, 2100, -900, 1600, 900),
                       screen(side, 3840, -300, 1440, 2560, rotation: 90)]
        // Move top displays into contact → new adjacency pair, hence different topology per spec §3.1.
        let touching = [screen(main, 0, 0, 3840, 2160),
                        screen(t1, 200, -900, 1600, 900),
                        screen(t2, 1800, -900, 1600, 900),
                        screen(side, 3840, 0, 1440, 2560, rotation: 90)]
        XCTAssertNotEqual(key(base), key(touching))
        XCTAssertNotEqual(key(base), key(swapped))
        XCTAssertEqual(key(base), key(shifted))
        XCTAssertEqual(key(base), key([base[3], base[1], base[0], base[2]]))
    }

    // MARK: Mirroring (spec §3.3)

    func testAnyScreenInMirrorSetMarksTopologyMirrored() {
        XCTAssertFalse(ObservedTopology(screens: home()).isMirrored)
        var mirrored = home()
        mirrored[0] = screen(laptop, -1512, 400, 1512, 982, mirrored: true)
        XCTAssertTrue(ObservedTopology(screens: mirrored).isMirrored)
    }

    // MARK: Presentation data (spec §3.2, excluded from identity)

    func testDisplayDataCarriesNameFrameResolutionAndRotation() {
        let observed = ObservedTopology(screens: [
            screen(main, 0, 0, 2560, 1440, name: "DELL U2723QE", pixels: (5120, 2880)),
            screen(laptop, -1512, 400, 1512, 982, name: "内置视网膜显示器", pixels: (3024, 1964)),
        ])
        XCTAssertEqual(observed.displays, [
            TopologyDisplayInfo(uuid: laptop, name: "内置视网膜显示器",
                                frame: SnapshotDisplayFrame(x: -1512, y: 400, w: 1512, h: 982),
                                pixelWidth: 3024, pixelHeight: 1964, rotation: 0),
            TopologyDisplayInfo(uuid: main, name: "DELL U2723QE",
                                frame: SnapshotDisplayFrame(x: 0, y: 0, w: 2560, h: 1440),
                                pixelWidth: 5120, pixelHeight: 2880, rotation: 0),
        ], "Sort left to right, then top to bottom")
        XCTAssertEqual(observed.identity.displayUUIDs, [laptop, main].sorted())
    }

    func testDisplayNameDoesNotAffectKey() {
        var renamed = home()
        renamed[1] = screen(main, 0, 0, 2560, 1440, name: "Other")
        XCTAssertEqual(key(home()), key(renamed))
    }

    // MARK: Built-in flag (ui-refactor ticket 04: arrangement diagram notch; presentation only, excluded from identity)

    /// Observation carries built-in status into persisted presentation data; excluded from topology key.
    func testBuiltinFlagCarriedIntoDisplayDataButNotIdentity() {
        var flagged = home()
        flagged[0] = TopologyScreen(uuid: laptop, name: "内置", frame: CGRect(x: -1512, y: 400, width: 1512, height: 982),
                                    pixelWidth: 3024, pixelHeight: 1964, rotation: 0, isMirrored: false, isBuiltin: true)
        flagged[1] = TopologyScreen(uuid: main, name: "D", frame: CGRect(x: 0, y: 0, width: 2560, height: 1440),
                                    pixelWidth: 5120, pixelHeight: 2880, rotation: 0, isMirrored: false, isBuiltin: false)
        let observed = ObservedTopology(screens: flagged)

        XCTAssertEqual(observed.displays.map(\.isBuiltin), [true, false, nil])
        XCTAssertEqual(observed.identity, ObservedTopology(screens: home()).identity)
        XCTAssertEqual(observed.identity.key, key(home()))
    }

    /// Old data (topology.json without isBuiltin) decodes to nil; present values round-trip; nil omits the key.
    func testBuiltinFlagDecodesMissingKeyAsNilAndRoundTrips() throws {
        let legacy = Data(#"{"uuid":"U","name":"内置","frame":{"x":0,"y":0,"w":1512,"h":982},"pixelWidth":3024,"pixelHeight":1964,"rotation":0}"#.utf8)
        let decoded = try JSONDecoder().decode(TopologyDisplayInfo.self, from: legacy)
        XCTAssertNil(decoded.isBuiltin)
        XCTAssertEqual(decoded.name, "内置")

        var builtin = decoded
        builtin.isBuiltin = true
        let roundTripped = try JSONDecoder().decode(TopologyDisplayInfo.self, from: JSONEncoder().encode(builtin))
        XCTAssertEqual(roundTripped.isBuiltin, true)
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(decoded), as: UTF8.self).contains("isBuiltin"))
    }

    // MARK: Topology key format

    /// Topology keys are safe file/directory names: lowercase hex only, fixed length 32, independent of display count and UUID length.
    func testKeyIsFileNameSafeAndBounded() {
        let many = (0..<8).map { i in
            screen(String(repeating: "\(i)", count: 8) + "-AAAA-BBBB-CCCC-DDDDDDDDDDDD/:", CGFloat(i) * 1920, 0, 1920, 1080)
        }
        for k in [key([screen(laptop, 0, 0, 1512, 982)]), key(home()), key(many)] {
            XCTAssertEqual(k.count, 32)
            XCTAssertTrue(k.allSatisfy { "0123456789abcdef".contains($0) }, k)
        }
    }

    // MARK: Direct Displays.Info calculation (restore engine Undo Snapshot key)

    /// Compute identity directly from active display info + rotation: same as TopologyScreen with matching geometry/rotation; exclude displays without UUIDs.
    func testIdentityFromDisplayInfosMatchesObservedTopology() {
        let infos = [Displays.Info(id: 1, bounds: CGRect(x: -1512, y: 400, width: 1512, height: 982), uuid: laptop),
                     Displays.Info(id: 2, bounds: CGRect(x: 0, y: 0, width: 2560, height: 1440), uuid: main),
                     Displays.Info(id: 3, bounds: CGRect(x: 2560, y: -200, width: 1440, height: 2560), uuid: side),
                     Displays.Info(id: 4, bounds: CGRect(x: 0, y: 1440, width: 100, height: 100), uuid: nil)]
        let identity = Displays.topologyIdentity(of: infos, rotation: { $0 == 3 ? 90 : 0 })
        XCTAssertEqual(identity, ObservedTopology(screens: home()).identity)
    }
}
