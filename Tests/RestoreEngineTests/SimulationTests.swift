@testable import Core
import CoreGraphics
import Foundation
import RestoreEngine
import XCTest

// Simulation tests cover fixture defaults, a three-display production dry run, and missing-target-display skips without hardware.

final class SimulationTests: XCTestCase {
    func testFullscreenFromBuiltinToThirdPortraitDisplay() throws {
        let fixture = SimulatedTopologyFixture(
            displays: [
                .init(uuid: "builtin", x: -1512, y: 0, w: 1512, h: 982),
                .init(uuid: "middle", x: 0, y: 0, w: 1920, h: 1080),
                .init(uuid: "portrait", x: 1920, y: -419, w: 1080, h: 1920, rotation: 90),
            ],
            spaces: [
                .init(displayUUID: "builtin", spaceID: 110, index: 1, kind: 0),
                .init(displayUUID: "middle", spaceID: 3, index: 1, kind: 0),
                .init(displayUUID: "portrait", spaceID: 113, index: 1, kind: 0),
            ],
            windows: [.init(windowID: 134, pid: 100, bundleID: "notion.id", title: "Doc",
                            x: -1416, y: 34, w: 1320, h: 860, onscreen: true, spaceID: 110)])
        let snapshot = Snapshot(capturedAt: Date(), topology: [],
                                spaces: [.init(displayUUID: "portrait", index: 2, kind: .fullscreen,
                                               fullscreenAppBundleID: "notion.id")], windows: [])
        let (report, actions) = try SimulatedRestore.run(snapshot: snapshot, fixture: fixture,
                                                        log: nil, storeDirectory: makeTempDir())
        XCTAssertEqual(report.okCount, 1)
        XCTAssertEqual(report.failCount, 0)
        XCTAssertEqual(actions.bridgeMoves.map(\.spaceID), [113])
        let placement = try XCTUnwrap(actions.geometryWrites.first)
        XCTAssertEqual(actions.geometryWrites.count, 1)
        XCTAssertEqual(placement.windowID, 134)
        XCTAssertTrue(CGRect(x: 1920, y: -419, width: 1080, height: 1920)
            .contains(CGRect(origin: placement.position, size: placement.size)))
        XCTAssertEqual(actions.fullscreenSets.map(\.windowID), [134])
    }

    // MARK: - Fixture decoding

    func testFixtureDecodeWithDefaults() throws {
        let json = """
        {"displays":[{"uuid":"U1","x":0,"y":0,"w":1512,"h":982}],
         "spaces":[],
         "windows":[{"windowID":1,"pid":100,"bundleID":"com.app.A","title":"A",
                     "x":10,"y":20,"w":300,"h":200,"spaceID":11}]}
        """
        let fixture = try JSONDecoder().decode(SimulatedTopologyFixture.self, from: Data(json.utf8))
        XCTAssertEqual(fixture.displays.first?.rotation, 0, "Rotation defaults to zero")
        XCTAssertEqual(fixture.windows.first?.onscreen, false, "Missing onscreen defaults to false, matching CG")
        XCTAssertEqual(fixture.windows.first?.minimized, false, "Minimized defaults to false")
        XCTAssertTrue(fixture.layers.bridge, "Capabilities default to available")
        XCTAssertTrue(fixture.layers.fullscreen)
        XCTAssertTrue(fixture.layers.minimized)
    }

    // MARK: - Fixture topology identity for preset lookup

    /// Fixture identity matches equivalent live adjacency/rotation; names and resolution do not participate.
    func testFixtureTopologyIdentityMatchesEquivalentObservedScreens() {
        let fixture = SimulatedTopologyFixture(
            displays: [SimulatedTopologyFixture.Display(uuid: "U2", x: 1512, y: 0, w: 1920, h: 1080, rotation: 90),
                       SimulatedTopologyFixture.Display(uuid: "U1", x: 0, y: 0, w: 1512, h: 982)],
            spaces: [], windows: [])
        let observed = ObservedTopology(screens: [
            TopologyScreen(uuid: "U1", name: "内置", frame: CGRect(x: 0, y: 0, width: 1512, height: 982),
                           pixelWidth: 3024, pixelHeight: 1964, rotation: 0, isMirrored: false),
            TopologyScreen(uuid: "U2", name: "DELL", frame: CGRect(x: 1512, y: 0, width: 1920, height: 1080),
                           pixelWidth: 1920, pixelHeight: 1080, rotation: 90, isMirrored: false),
        ])
        XCTAssertEqual(fixture.topologyIdentity, observed.identity)
    }

    // MARK: - Fully matched three-display dry run

    /// Three saved windows on three displays start on wrong Spaces with shifted geometry; match and restore all.
    func testThreeDisplayHappyPathDrivesRealPipeline() throws {
        let displays = [
            SimulatedTopologyFixture.Display(uuid: "U1", x: 0, y: 0, w: 1512, h: 982),
            SimulatedTopologyFixture.Display(uuid: "U2", x: 1512, y: 0, w: 1920, h: 1080),
            SimulatedTopologyFixture.Display(uuid: "U3", x: 0, y: 982, w: 2560, h: 1440),
        ]
        // Each display has one desktop; place live windows on wrong Space 99 to require real pipeline bridging.
        let spaces = [
            SimulatedTopologyFixture.Space(displayUUID: "U1", spaceID: 11, index: 1, kind: 0),
            SimulatedTopologyFixture.Space(displayUUID: "U2", spaceID: 12, index: 1, kind: 0),
            SimulatedTopologyFixture.Space(displayUUID: "U3", spaceID: 13, index: 1, kind: 0),
        ]
        let windows = [
            SimulatedTopologyFixture.Window(windowID: 1, pid: 101, bundleID: "com.app.A", title: "Doc",
                                            x: 30, y: 40, w: 800, h: 600, onscreen: true, spaceID: 99),
            SimulatedTopologyFixture.Window(windowID: 2, pid: 102, bundleID: "com.app.B", title: "Mail",
                                            x: 1600, y: 60, w: 900, h: 700, onscreen: true, spaceID: 99),
            SimulatedTopologyFixture.Window(windowID: 3, pid: 103, bundleID: "com.app.C", title: "Code",
                                            x: 100, y: 1100, w: 1200, h: 800, onscreen: true, spaceID: 99),
        ]
        let fixture = SimulatedTopologyFixture(displays: displays, spaces: spaces, windows: windows)

        // Save each window at normalized (0.1,0.1,0.5,0.5), desktop index one.
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                TopologyDisplay(uuid: "U1", localizedName: "Built-in",
                                frame: .init(x: 0, y: 0, w: 1512, h: 982), orientation: 0),
                TopologyDisplay(uuid: "U2", localizedName: "Left Ext",
                                frame: .init(x: 1512, y: 0, w: 1920, h: 1080), orientation: 0),
                TopologyDisplay(uuid: "U3", localizedName: "Below",
                                frame: .init(x: 0, y: 982, w: 2560, h: 1440), orientation: 0),
            ],
            spaces: [
                SnapshotSpace(displayUUID: "U1", index: 1, kind: .user, fullscreenAppBundleID: nil),
                SnapshotSpace(displayUUID: "U2", index: 1, kind: .user, fullscreenAppBundleID: nil),
                SnapshotSpace(displayUUID: "U3", index: 1, kind: .user, fullscreenAppBundleID: nil),
            ],
            windows: [
                SnapshotWindow(bundleID: "com.app.A", title: "Doc", siblingIndex: 0,
                               displayUUID: "U1", spaceIndex: 1, x: 0.1, y: 0.1, w: 0.5, h: 0.5, minimized: false),
                SnapshotWindow(bundleID: "com.app.B", title: "Mail", siblingIndex: 0,
                               displayUUID: "U2", spaceIndex: 1, x: 0.1, y: 0.1, w: 0.5, h: 0.5, minimized: false),
                SnapshotWindow(bundleID: "com.app.C", title: "Code", siblingIndex: 0,
                               displayUUID: "U3", spaceIndex: 1, x: 0.1, y: 0.1, w: 0.5, h: 0.5, minimized: false),
            ])

        let sink = LogSpy()  // Locking sink supports eight concurrent L1 lanes.
        let storeDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("simulate-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storeDir) }

        let (report, actions) = try SimulatedRestore.run(
            snapshot: snapshot, fixture: fixture, log: sink, storeDirectory: storeDir)

        // All entries match and succeed.
        XCTAssertEqual(report.matchedCount, 3)
        XCTAssertEqual(report.okCount, 3)
        XCTAssertEqual(report.failCount, 0)
        XCTAssertEqual(report.skipCount, 0)

        // Resolve saved display UUID/desktop index to the fixture's live Space ID.
        XCTAssertEqual(actions.bridgeMoves.count, 3)
        XCTAssertEqual(Set(actions.bridgeMoves.map(\.spaceID)), Set<Int64>([11, 12, 13]))

        // Multiply saved ratios by fixture bounds to obtain absolute geometry.
        XCTAssertEqual(actions.geometryWrites.count, 3)
        let byWindow = Dictionary(uniqueKeysWithValues: actions.geometryWrites.map { ($0.windowID, $0) })
        XCTAssertEqual(byWindow[1]?.position.x ?? -1, 0.1 * 1512, accuracy: 0.5, "U1 x is proportional to display width")
        XCTAssertEqual(byWindow[2]?.position.x ?? -1, 1512 + 0.1 * 1920, accuracy: 0.5, "U2 x includes display origin")
        XCTAssertEqual(byWindow[3]?.position.y ?? -1, 982 + 0.1 * 1440, accuracy: 0.5, "U3 y includes display origin")

        // Write the Undo Snapshot only to the temporary store.
        XCTAssertTrue(FileManager.default.fileExists(atPath: storeDir.path), "Save Undo only to the temporary directory")
    }

    // MARK: - Partial topology

    /// With one of two saved displays absent, skip its window while restoring the remaining display's window.
    func testPartialTopologySkipsMissingDisplay() throws {
        let fixture = SimulatedTopologyFixture(
            displays: [SimulatedTopologyFixture.Display(uuid: "U1", x: 0, y: 0, w: 1512, h: 982)],
            spaces: [SimulatedTopologyFixture.Space(displayUUID: "U1", spaceID: 11, index: 1, kind: 0)],
            windows: [
                SimulatedTopologyFixture.Window(windowID: 1, pid: 101, bundleID: "com.app.A", title: "Doc",
                                                x: 30, y: 40, w: 800, h: 600, onscreen: true, spaceID: 99),
                SimulatedTopologyFixture.Window(windowID: 2, pid: 102, bundleID: "com.app.B", title: "Mail",
                                                x: 1600, y: 60, w: 900, h: 700, onscreen: true, spaceID: 98),
            ])
        let snapshot = Snapshot(
            capturedAt: Date(),
            topology: [
                TopologyDisplay(uuid: "U1", localizedName: "Built-in",
                                frame: .init(x: 0, y: 0, w: 1512, h: 982), orientation: 0),
                TopologyDisplay(uuid: "U2", localizedName: "Gone",
                                frame: .init(x: 1512, y: 0, w: 1920, h: 1080), orientation: 0),
            ],
            spaces: [
                SnapshotSpace(displayUUID: "U1", index: 1, kind: .user, fullscreenAppBundleID: nil),
                SnapshotSpace(displayUUID: "U2", index: 1, kind: .user, fullscreenAppBundleID: nil),
            ],
            windows: [
                SnapshotWindow(bundleID: "com.app.A", title: "Doc", siblingIndex: 0,
                               displayUUID: "U1", spaceIndex: 1, x: 0.1, y: 0.1, w: 0.5, h: 0.5, minimized: false),
                SnapshotWindow(bundleID: "com.app.B", title: "Mail", siblingIndex: 0,
                               displayUUID: "U2", spaceIndex: 1, x: 0.1, y: 0.1, w: 0.5, h: 0.5, minimized: false),
            ])

        let storeDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("simulate-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: storeDir) }

        let (report, actions) = try SimulatedRestore.run(
            snapshot: snapshot, fixture: fixture, log: LogSpy(),
            storeDirectory: storeDir)

        XCTAssertEqual(report.okCount, 1, "Restore windows on present displays")
        XCTAssertEqual(report.skipCount, 1, "Missing target displays count skips")
        XCTAssertEqual(report.failCount, 0)
        XCTAssertEqual(actions.bridgeMoves.count, 1)
        XCTAssertEqual(actions.bridgeMoves.first?.spaceID, 11)
    }
}

/// Test diagnostic collector matching ConsoleLogSink semantics.
