import Localization
import AppKit
import Core
import SnapshotEngine
import SwiftUI
import XCTest
import Vision
@testable import MenubarKit

// Render production windows with test-owned fixtures. Output is opt-in via
// WINDUCTOR_MAINWINDOW_RENDER_DIR; use the matched-SDK runner for acceptance.
// Captures include General/About, arrangements, header blur/borders and draft actions.
// Composited test-owned windows preserve materials, corners and traffic lights without
// Screen Recording permission. Captures must settle at the actual backing size or fail.
final class MainWindowRenderHarness: XCTestCase {
    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
        /// Keep test windows offscreen instead of letting title bars constrain them into view.
        override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
    }

    private final class NoDialogs: PresetManagerDialogs, PresetOverwriteConfirming {
        func promptRename(currentName: String, message: String?) -> String? { nil }
        func promptAlias(currentAlias: String?, placeholder: String) -> String? { nil }
        func confirmDelete(presetName: String) -> Bool { false }
        func showError(_ message: String) {}
        func confirmOverwrite(presetName: String) -> Bool { false }
    }

    private var directory: URL!
    private var preferenceDomains: [String] = []
    private var localization: Localization { RenderEnvironment.localization }

    private func languageSettings() -> LanguageSettings {
        let domain = "test.winductor.render.\(UUID().uuidString)"
        preferenceDomains.append(domain)
        let store = LanguagePreferenceStore(defaults: UserDefaults(suiteName: domain)!)
        return LanguageSettings(store: store, startupPreference: .system)
    }


    override func tearDownWithError() throws {
        for domain in preferenceDomains { UserDefaults().removePersistentDomain(forName: domain) }
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testRenderMainWindowPages() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("Set WINDUCTOR_MAINWINDOW_RENDER_DIR to render test windows")
        }
        let prefix = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_PREFIX"] ?? "ui-main-"
        let model = try makeModel()
        let output = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)

        for (name, page) in [("general", MainWindowPage.general), ("about", .about)] {
            model.select(page)
            for dark in [false, true] {
                for inactive in [false, true] {
                    let file = "\(prefix)\(name)-\(dark ? "dark" : "light")-\(inactive ? "inactive" : "key").png"
                    try png(MainWindowView(model: model), dark: dark, inactive: inactive)
                        .write(to: output.appendingPathComponent(file))
                }
            }
        }
    }

    func testRenderTopologyPages() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("Set WINDUCTOR_MAINWINDOW_RENDER_DIR to render test windows")
        }
        let prefix = ProcessInfo.processInfo.environment["WINDUCTOR_TOPOLOGY_RENDER_PREFIX"] ?? "ui-topo-"
        let fixture = try makeTopologyFixture()
        let model = fixture.model
        let output = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        func render(_ name: String, inactive: Bool = false, darkVariants: [Bool] = [false, true]) throws {
            for dark in darkVariants {
                let file = "\(prefix)\(name)-\(dark ? "dark" : "light")\(inactive ? "-inactive" : "").png"
                try png(MainWindowView(model: model), dark: dark, inactive: inactive)
                    .write(to: output.appendingPathComponent(file))
            }
        }

        // Collapse current details to show the demo shortage, then expand Work (main-current.png).
        model.selectCurrentTopology()
        let presetIDs = model.presets.state.selected?.rows.map(\.id) ?? []
        presetIDs.forEach { model.presets.toggleExpanded(presetID: $0) }
        try render("current-collapsed", darkVariants: [false])
        presetIDs.forEach { model.presets.toggleExpanded(presetID: $0) }  // Details start expanded (ticket 10).
        try render("current")
        try render("current", inactive: true, darkVariants: [false])
        // Filter to DELL #1.
        model.presets.selectDisplay("DELL-1")
        try render("filter")
        // Disconnected Home arrangement; details start expanded.
        model.select(.topology(fixture.homeKey))
        try render("other")
    }

    func testClosingWindowDiscardsAllPresetDraftsBeforeReopening() throws {
        let fixture = try makeTopologyFixture()
        let model = fixture.model.presets
        let demoID = try XCTUnwrap(model.state.selected?.rows.first { $0.name == "演示" }?.id)
        let controller = MainWindowController(model: fixture.model, settleDelay: 2, setDockVisible: { _ in }) { window in
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderFront(nil)
        }
        controller.show()
        let window = try XCTUnwrap(controller.window)
        defer { window.close() }
        let originals = [fixture.workID, demoID].compactMap { model.detail(presetID: $0) }
        XCTAssertEqual(originals.count, 2)
        for (id, bundleID) in [(fixture.workID, "com.apple.dt.Xcode"), (demoID, "com.apple.finder")] {
            let item = PresetAppDrag(sessionID: model.dragSessionID,
                topologyKey: try XCTUnwrap(model.state.selectedKey), presetID: id,
                displayUUID: "DELL-1", spaceIndex: 1, bundleID: bundleID)
            XCTAssertTrue(model.moveApp(item, toDisplay: "DELL-1", spaceIndex: 2, presetID: id))
        }
        // Changing pages and refreshing must not discard drafts before closing.
        controller.showGeneral()
        controller.reloadIfVisible()
        for id in [fixture.workID, demoID] { XCTAssertTrue(model.hasChanges(presetID: id)) }
        window.performClose(nil)
        for id in [fixture.workID, demoID] { XCTAssertFalse(model.hasChanges(presetID: id)) }
        controller.showCurrentTopology()
        XCTAssertTrue(controller.window === window)
        XCTAssertEqual([fixture.workID, demoID].compactMap { model.detail(presetID: $0) }, originals)
        for id in [fixture.workID, demoID] { XCTAssertFalse(model.hasChanges(presetID: id)) }
    }

    func testProductionWindowDragUsesSameSessionAtSourceAndDestination() throws {
        let hostSDK = try linkedSDK(XCTUnwrap(Bundle.main.executableURL))
        let testSDK = try linkedSDK(XCTUnwrap(Bundle(for: Self.self).executableURL))
        guard hostSDK == testSDK else {
            throw XCTSkip("Native drag requires SDK-matched host (host=\(hostSDK), tests=\(testSDK)); required by Scripts/test-mainwindow-render.sh")
        }
        let fixture = try makeTopologyFixture()
        let model = fixture.model.presets
        for row in model.state.selected?.rows ?? [] where row.id != fixture.workID {
            if model.state.isDetailExpanded(presetID: row.id) { model.toggleExpanded(presetID: row.id) }
        }
        let host = NSHostingView(rootView: MainWindowView(model: fixture.model))
        let window = KeyWindow(contentRect: NSRect(x: -3000, y: -3000, width: 1000, height: 900),
                               styleMask: MainWindowController.styleMask, backing: .buffered, defer: false)
        let lights = MainWindowController.install(host, in: window)
        window.orderFront(nil)
        defer { window.orderOut(nil); withExtendedLifetime(lights) {} }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.4)) }
        settle()
        let backdrop = NSHostingView(rootView: HeaderBackdrop { MainWindowView(model: fixture.model) })
        let backdropWindow = KeyWindow(contentRect: window.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        backdropWindow.contentView = backdrop
        backdropWindow.orderFront(nil)
        settle()
        XCTAssertTrue(descendants(backdrop).compactMap { $0 as? PresetAppDragSource.DragSourceView }.isEmpty,
                      "Read-only backdrop must not create native drag sources")
        XCTAssertTrue(descendants(backdrop).compactMap { $0 as? PresetDisplayDropTarget.DropTargetView }.isEmpty,
                      "Read-only backdrop must not register native drop destinations")
        backdropWindow.orderOut(nil)
        for targetIndex in [2, 1, 2, 1] {
            let expectedSpace = try XCTUnwrap(model.detail(presetID: fixture.workID)?.displays
                .first { $0.uuid == "DELL-1" }?.spaces.first { $0.apps.contains { $0.bundleID == "com.apple.dt.Xcode" } }?.index)
            let started = Date(), deadline = started.addingTimeInterval(2)
            var interactive: [PresetAppDragSource.DragSourceView] = []
            repeat {
                let sources = descendants(host).compactMap { $0 as? PresetAppDragSource.DragSourceView }
                    .filter { $0.item?.bundleID == "com.apple.dt.Xcode" && $0.item?.presetID == fixture.workID }
                // An outgoing lifted row can remain in the tree while the incoming row is not
                // yet hit-test-ready. Only actual mouse targets count; ambiguity fails immediately.
                interactive = sources.filter { source in
                    guard source.window === window, !source.visibleRect.isEmpty,
                          !source.isHiddenOrHasHiddenAncestor else { return false }
                    let point = source.convert(NSPoint(x: source.visibleRect.midX, y: source.visibleRect.midY), to: host.superview)
                    return host.hitTest(point) === source
                }
                if interactive.count == 1, interactive[0].item?.spaceIndex == expectedSpace {
                    if Date().timeIntervalSince(started) >= 0.05 {
                        print("[native-source-ready] source=\(expectedSpace) elapsed=\(Date().timeIntervalSince(started))")
                    }
                    break
                }
                let geometry = sources.map { source in
                    "space=\(source.item?.spaceIndex ?? -1) bounds=\(source.bounds) visible=\(source.visibleRect) hit=\(interactive.contains { $0 === source })"
                }
                print("[native-source-readiness] target=\(targetIndex) expectedSource=\(expectedSpace) elapsed=\(Date().timeIntervalSince(started)) candidates=\(geometry)")
                if interactive.count > 1 {
                    XCTFail("Multiple production rows accept the same drag: \(geometry)")
                    throw NSError(domain: "NativeDragReadiness", code: 1)
                }
                window.layoutIfNeeded()
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
            } while Date() < deadline
            XCTAssertEqual(interactive.count, 1, "A unique production row must become hit-test-ready within two seconds")
            let source = try XCTUnwrap(interactive.first)
            XCTAssertEqual(source.item?.spaceIndex, expectedSpace, "The interactive source must reflect the committed Desktop")
            let item = try XCTUnwrap(source.item)
            source.onBegin?()
            settle()
            let targets = descendants(host).compactMap { $0 as? PresetDisplayDropTarget.DropTargetView }
                .filter { $0.regions.first?.target.displayUUID == "DELL-1" }
            XCTAssertEqual(targets.count, 1, "Read-only backdrop copies must not register native drop destinations")
            let target = try XCTUnwrap(targets.first)
            XCTAssertEqual(target.session?.item, item, "The production destination must share the current drag session")
            let region = try XCTUnwrap(target.regions.first { $0.target.spaceIndex == targetIndex })
            let info = TestDraggingInfo(window: window, source: source,
                location: target.convert(NSPoint(x: target.bounds.midX, y: region.frame.midY), to: nil),
                payload: try JSONEncoder().encode(item))
            XCTAssertEqual(target.draggingEntered(info), .move)
            XCTAssertTrue(target.performDragOperation(info))
            source.onEnd?()
            settle()
            let display = try XCTUnwrap(model.detail(presetID: fixture.workID)?.displays.first { $0.uuid == "DELL-1" })
            XCTAssertEqual(display.spaces.filter { $0.apps.contains { $0.bundleID == "com.apple.dt.Xcode" } }.map(\.index),
                           [targetIndex])
        }
        XCTAssertFalse(model.hasChanges(presetID: fixture.workID), "Returning to the original layout clears the draft")
    }

    func testPresetDropThroughNativeDestination() throws {
        let fixture = try makeTopologyFixture()
        let model = fixture.model.presets
        let session = PresetDragSession()
        let host = NSHostingView(rootView: DragInteractionPreview(model: model, presetID: fixture.workID, session: session))
        let window = KeyWindow(contentRect: NSRect(x: -3000, y: -3000, width: 960, height: 440),
                               styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        window.layoutIfNeeded()
        let rows = descendants(host).compactMap { $0 as? PresetAppDragSource.DragSourceView }
        let source = try XCTUnwrap(rows.first { $0.item?.bundleID == "com.apple.dt.Xcode" })
        let target = try XCTUnwrap(rows.first { $0.item?.bundleID == "com.tinyspeck.slackmacgap" })
        let safari = try XCTUnwrap(rows.first { $0.item?.bundleID == "com.apple.Safari" })
        let safariBefore = safari.convert(.zero, to: nil).y
        let sourcePoint = source.convert(NSPoint(x: 20, y: source.bounds.midY), to: host.superview)
        XCTAssertTrue(host.hitTest(sourcePoint) === source, "Idle drop overlays must allow grabbing an app")
        source.onBegin?()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertGreaterThan(safari.convert(.zero, to: nil).y - safariBefore, 18,
                             "Remaining source apps must move up to fill the gap")
        let targetBefore = target.convert(.zero, to: nil).y
        let info = TestDraggingInfo(window: window, source: source,
                                    location: target.convert(NSPoint(x: 20, y: target.bounds.midY), to: nil),
                                    payload: try JSONEncoder().encode(XCTUnwrap(source.item)))
        var candidate: NSView? = host.hitTest(host.superview!.convert(info.draggingLocation, from: nil))
        while let view = candidate, view.registeredDraggedTypes.isEmpty {
            candidate = view.superview
        }
        let destination = try XCTUnwrap(candidate, "Target Desktop must register a native drop destination")
        let operation = destination.draggingEntered(info)
        XCTAssertEqual(operation, .move)
        _ = destination.draggingUpdated(info)
        XCTAssertEqual(session.target, .init(displayUUID: "DELL-1", spaceIndex: 2), "Hover must select the target Desktop")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertGreaterThan(targetBefore - target.convert(.zero, to: nil).y, 18,
                             "Placeholder must move existing target apps aside")
        XCTAssertFalse(model.hasChanges(presetID: fixture.workID), "Preview must not write the draft")
        let previewPosition = target.convert(.zero, to: nil).y
        XCTAssertTrue(destination.prepareForDragOperation(info))
        XCTAssertTrue(destination.performDragOperation(info), "Dropping must accept the move")
        XCTAssertTrue(model.hasChanges(presetID: fixture.workID), "Dropping must create a draft")
        let display = try XCTUnwrap(model.detail(presetID: fixture.workID)?.displays.first { $0.uuid == "DELL-1" })
        XCTAssertFalse(display.spaces[0].apps.contains { $0.bundleID == "com.apple.dt.Xcode" })
        XCTAssertTrue(display.spaces[1].apps.contains { $0.bundleID == "com.apple.dt.Xcode" })
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertEqual(target.convert(.zero, to: nil).y, previewPosition, accuracy: 1,
                       "Committed order must match the preview without jumping back")
        XCTAssertNil(session.item)
        XCTAssertNil(session.target)
    }

    func testHoverBackToSourceRestoresPlaceholderWithoutChangingPreset() throws {
        let fixture = try makeTopologyFixture()
        let model = fixture.model.presets
        let original = try XCTUnwrap(model.detail(presetID: fixture.workID))
        let session = PresetDragSession()
        let host = NSHostingView(rootView: DragInteractionPreview(model: model, presetID: fixture.workID, session: session))
        let window = KeyWindow(contentRect: NSRect(x: -3000, y: -3000, width: 960, height: 440),
                               styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.35)) }
        settle()
        let rows = descendants(host).compactMap { $0 as? PresetAppDragSource.DragSourceView }
        let source = try XCTUnwrap(rows.first { $0.item?.bundleID == "com.apple.dt.Xcode" })
        let neighbor = try XCTUnwrap(rows.first { $0.item?.bundleID == "com.apple.Safari" })
        let originalY = neighbor.convert(.zero, to: nil).y
        let item = try XCTUnwrap(source.item)
        source.onBegin?()
        settle()
        let receiver = try XCTUnwrap(descendants(host).compactMap { $0 as? PresetDisplayDropTarget.DropTargetView }
            .first { $0.regions.first?.target.displayUUID == "DELL-1" })
        var lastInfo: TestDraggingInfo?
        for index in [2, 1, 2, 1] {
            let region = try XCTUnwrap(receiver.regions.first { $0.target.spaceIndex == index })
            let info = TestDraggingInfo(window: window, source: source,
                location: receiver.convert(NSPoint(x: receiver.bounds.maxX - 2, y: region.frame.midY), to: nil),
                payload: try JSONEncoder().encode(item))
            XCTAssertEqual(receiver.draggingUpdated(info), .move, "Returning to the source in the same drag must accept hover")
            settle()
            XCTAssertEqual(session.target, .init(displayUUID: "DELL-1", spaceIndex: index))
            XCTAssertNotNil(session.preview)
            XCTAssertTrue(descendants(host).contains { $0 === source }, "Native source must survive until drag end")
            if index == 1 {
                XCTAssertEqual(neighbor.convert(.zero, to: nil).y, originalY, accuracy: 1,
                               "Returning placeholder must move neighbors aside and restore row height")
                XCTAssertGreaterThan(source.bounds.height, 20, "Source row must regain its placeholder height")
            } else {
                XCTAssertGreaterThan(neighbor.convert(.zero, to: nil).y - originalY, 18)
            }
            XCTAssertEqual(model.detail(presetID: fixture.workID), original)
            XCTAssertFalse(model.hasChanges(presetID: fixture.workID))
            lastInfo = info
        }
        XCTAssertTrue(receiver.performDragOperation(try XCTUnwrap(lastInfo)))
        source.onEnd?()
        settle()
        XCTAssertNil(session.item)
        XCTAssertNil(session.preview)
        XCTAssertFalse(model.hasChanges(presetID: fixture.workID), "Dropping back on source must not create changes")
        XCTAssertEqual(model.detail(presetID: fixture.workID), original)
    }

    func testNativeDropCancellationRestoresLayout() throws {
        let fixture = try makeTopologyFixture()
        let model = fixture.model.presets
        let original = try XCTUnwrap(model.detail(presetID: fixture.workID))
        let session = PresetDragSession()
        let host = NSHostingView(rootView: DragInteractionPreview(model: model, presetID: fixture.workID, session: session))
        let window = KeyWindow(contentRect: NSRect(x: -3000, y: -3000, width: 960, height: 440),
                               styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.1))
        let rows = descendants(host).compactMap { $0 as? PresetAppDragSource.DragSourceView }
        let source = try XCTUnwrap(rows.first { $0.item?.bundleID == "com.apple.dt.Xcode" })
        let target = try XCTUnwrap(rows.first { $0.item?.bundleID == "com.tinyspeck.slackmacgap" })
        let otherScreen = try XCTUnwrap(rows.first { $0.item?.bundleID == "com.apple.Music" })
        let sourceOrigin = source.convert(NSPoint.zero, to: host)
        let targetOrigin = target.convert(NSPoint.zero, to: host)
        source.onBegin?()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        func destination(at row: NSView) throws -> (NSView, TestDraggingInfo) {
            let info = TestDraggingInfo(window: window, source: source,
                                        location: row.convert(NSPoint(x: 20, y: row.bounds.midY), to: nil),
                                        payload: try JSONEncoder().encode(XCTUnwrap(source.item)))
            var view = host.hitTest(host.superview!.convert(info.draggingLocation, from: nil))
            while let candidate = view, candidate.registeredDraggedTypes.isEmpty { view = candidate.superview }
            return (try XCTUnwrap(view), info)
        }
        let (accepted, info) = try destination(at: target)
        XCTAssertEqual(accepted.draggingEntered(info), .move)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertNotNil(session.preview)
        accepted.draggingExited(info)
        let (rejected, invalid) = try destination(at: otherScreen)
        XCTAssertEqual(rejected.draggingEntered(invalid), [])
        XCTAssertFalse(rejected.prepareForDragOperation(invalid))
        XCTAssertFalse(rejected.performDragOperation(invalid))
        source.onEnd?() // Same native completion callback as Escape, leaving the window, or an invalid drop.
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertNil(session.item)
        XCTAssertNil(session.target)
        XCTAssertNil(session.preview)
        XCTAssertFalse(model.hasChanges(presetID: fixture.workID))
        XCTAssertEqual(model.detail(presetID: fixture.workID), original)
        XCTAssertEqual(source.convert(.zero, to: host).y, sourceOrigin.y, accuracy: 1)
        XCTAssertEqual(target.convert(.zero, to: host).y, targetOrigin.y, accuracy: 1)
    }

    func testRepeatedNativeDropsCanReturnToEveryPreviousDesktop() throws {
        let fixture = try makeTopologyFixture()
        let model = fixture.model.presets
        let presetID = try XCTUnwrap(model.state.selected?.rows.first { $0.name == "演示" }?.id)
        let session = PresetDragSession()
        let host = NSHostingView(rootView: DragInteractionPreview(model: model, presetID: presetID, session: session))
        let window = KeyWindow(contentRect: NSRect(x: -3000, y: -3000, width: 960, height: 640),
                               styleMask: [.titled], backing: .buffered, defer: false)
        window.contentView = host
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.35)) }
        settle()
        var sourceIndex = 1
        var receiver: NSView?
        for targetIndex in [2, 1, 2, 3, 1, 2, 3, 2, 1] {
            let route = "Desktop \(sourceIndex) → \(targetIndex)"
            let source = try XCTUnwrap(descendants(host).compactMap { $0 as? PresetAppDragSource.DragSourceView }
                .first { $0.item?.bundleID == "com.apple.finder" && $0.item?.spaceIndex == sourceIndex }, route)
            let item = try XCTUnwrap(source.item)
            let grab = source.convert(NSPoint(x: source.bounds.midX, y: source.bounds.midY), to: host.superview)
            XCTAssertTrue(host.hitTest(grab) === source, "\(route): must be able to grab the newly dropped app")
            source.onBegin?()
            settle()
            let target = try XCTUnwrap(descendants(host).compactMap { $0 as? PresetDisplayDropTarget.DropTargetView }
                .first { $0.regions.first?.target.displayUUID == "DELL-1" })
            let region = try XCTUnwrap(target.regions.first { $0.target.spaceIndex == targetIndex })
            XCTAssertGreaterThanOrEqual(region.frame.height, 64, "Empty Desktops need sufficient drop area")
            // One stable destination handles card margins and the top/bottom of each Desktop.
            for x in [CGFloat(2), target.bounds.midX, target.bounds.maxX - 2] {
                for y in [region.frame.minY + 2, region.frame.midY, region.frame.maxY - 2] {
                    let probe = target.convert(NSPoint(x: x, y: y), to: host.superview)
                    XCTAssertTrue(host.hitTest(probe) === target, "\(route): the whole Desktop must accept drops")
                }
            }
            let point = NSPoint(x: target.bounds.midX, y: region.frame.midY)
            var info = TestDraggingInfo(window: window, source: source, location: target.convert(point, to: nil),
                                        payload: try JSONEncoder().encode(item))
            var hit = host.hitTest(host.superview!.convert(info.draggingLocation, from: nil))
            while let candidate = hit, candidate.registeredDraggedTypes.isEmpty { hit = candidate.superview }
            let destination = try XCTUnwrap(hit, "\(route): the source Desktop must remain a drop destination")
            XCTAssertTrue(destination === target, "\(route): hit testing must reach the target display")
            if let receiver { XCTAssertTrue(destination === receiver, "Round trips must retain the same native destination") }
            receiver = destination
            XCTAssertEqual(destination.draggingEntered(info), .move, route)
            settle()
            XCTAssertEqual(session.target, .init(displayUUID: "DELL-1", spaceIndex: targetIndex), route)
            XCTAssertEqual(destination.draggingUpdated(info), .move, "Reflow must not lose the target under a stationary pointer")
            XCTAssertEqual(session.target, .init(displayUUID: "DELL-1", spaceIndex: targetIndex), route)
            // Crossing another Desktop and returning sends updated, without a second entered callback.
            let alternateIndex = try XCTUnwrap([1, 2, 3].first { $0 != sourceIndex && $0 != targetIndex })
            for hoveredIndex in [alternateIndex, targetIndex] {
                let hoveredRegion = try XCTUnwrap(target.regions.first { $0.target.spaceIndex == hoveredIndex })
                info = TestDraggingInfo(window: window, source: source,
                    location: target.convert(NSPoint(x: target.bounds.maxX - 2, y: hoveredRegion.frame.midY), to: nil),
                    payload: try JSONEncoder().encode(item))
                XCTAssertEqual(destination.draggingUpdated(info), .move, "Hovering Desktop \(hoveredIndex) again must show the preview")
                settle()
                XCTAssertEqual(session.target, .init(displayUUID: "DELL-1", spaceIndex: hoveredIndex))
            }
            XCTAssertTrue(destination.prepareForDragOperation(info), route)
            XCTAssertTrue(destination.performDragOperation(info), route)
            source.onEnd?()
            settle()
            let display = try XCTUnwrap(model.detail(presetID: presetID)?.displays.first { $0.uuid == "DELL-1" })
            XCTAssertEqual(display.spaces.filter { $0.apps.contains { $0.bundleID == "com.apple.finder" } }.map(\.index),
                           [targetIndex], "\(route): app must remain only on the target Desktop")
            XCTAssertNil(session.item)
            sourceIndex = targetIndex
        }
    }

    private func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }

    private final class TestDraggingInfo: NSObject, NSDraggingInfo {
        let draggingDestinationWindow: NSWindow?
        let draggingSource: Any?
        let draggingLocation: NSPoint
        let draggingPasteboard = NSPasteboard.withUniqueName()
        var draggingSourceOperationMask: NSDragOperation { .move }
        var draggedImageLocation: NSPoint { draggingLocation }
        var draggedImage: NSImage? { nil }
        var draggingSequenceNumber: Int { 1 }
        var draggingFormation: NSDraggingFormation = .none
        var animatesToDestination = false
        var numberOfValidItemsForDrop = 1
        var springLoadingHighlight: NSSpringLoadingHighlight { .none }
        init(window: NSWindow, source: NSView, location: NSPoint, payload: Data) {
            draggingDestinationWindow = window
            draggingSource = source
            draggingLocation = location
            super.init()
            draggingPasteboard.setData(payload, forType: .init("app.winductor.preset-app"))
        }
        deinit { draggingPasteboard.releaseGlobally() }
        func slideDraggedImage(to screenPoint: NSPoint) {}
        override func namesOfPromisedFilesDropped(atDestination dropDestination: URL) -> [String]? { nil }
        func resetSpringLoading() {}
        func enumerateDraggingItems(options: NSDraggingItemEnumerationOptions, for view: NSView?,
                                    classes classArray: [AnyClass], searchOptions: [NSPasteboard.ReadingOptionKey: Any],
                                    using block: (NSDraggingItem, Int, UnsafeMutablePointer<ObjCBool>) -> Void) {
            guard let item = draggingPasteboard.pasteboardItems?.first else { return }
            var stop = ObjCBool(false)
            block(NSDraggingItem(pasteboardWriter: item), 0, &stop)
        }
    }

    /// Optional real-pointer acceptance with temporary Presets and no production Restore pipeline.
    func testInteractivePresetDrag() throws {
        guard ProcessInfo.processInfo.environment["WINDUCTOR_INTERACTIVE_DRAG_TEST"] == "1" else {
            throw XCTSkip("Interactive drag acceptance is not enabled")
        }
        let fixture = try makeTopologyFixture()
        let session = PresetDragSession()
        let host = NSHostingView(rootView: DragInteractionPreview(model: fixture.model.presets,
                                                                 presetID: fixture.workID, session: session))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 440),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Winductor Drag Preview — Temporary Fixtures"
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.contentView = host
        window.center()
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.finishLaunching()
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        NSApplication.shared.activate(ignoringOtherApps: true)
        defer { window.orderOut(nil) }
        let deadline = Date().addingTimeInterval(150)
        while window.isVisible && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.05)) }
        XCTAssertTrue(fixture.model.presets.hasChanges(presetID: fixture.workID), "Complete one real drag and drop")
        XCTAssertNil(session.item, "Clear source state after drag ends")
        XCTAssertNil(session.target, "Clear drop preview after drag ends")
    }

    private struct DragInteractionPreview: View {
        @ObservedObject var model: PresetManagerModel
        let presetID: String
        @ObservedObject var session: PresetDragSession

        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                Text(model.hasChanges(presetID: presetID) ? "Preset changes are pending" : "Drag Xcode to Desktop 2 on the same display")
                if let detail = model.detail(presetID: presetID) {
                    PresetDetailView(detail: detail, model: model, presetID: presetID, dragSession: session)
                }
                Text(session.target == nil ? "No drop preview" : "Previewing target Desktop")
                Spacer()
            }.padding(24)
        }
    }

    func testRenderDragPreview() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("Render output directory is not set")
        }
        let fixture = try makeTopologyFixture()
        let model = fixture.model.presets
        let detail = try XCTUnwrap(model.detail(presetID: fixture.workID))
        let source = try XCTUnwrap(detail.displays.first { $0.uuid == "DELL-1" })
        let app = try XCTUnwrap(source.spaces.first?.apps.first)
        let session = PresetDragSession()
        session.begin(item: PresetAppDrag(sessionID: model.dragSessionID,
                                         topologyKey: try XCTUnwrap(model.state.selectedKey), presetID: fixture.workID,
                                         displayUUID: "DELL-1", spaceIndex: 1, bundleID: app.bundleID), app: app)
        session.enter(.init(displayUUID: "DELL-1", spaceIndex: 2), isFullscreen: false,
                      preview: model.previewDetail(for: try XCTUnwrap(session.item), toDisplay: "DELL-1",
                                                   spaceIndex: 2, presetID: fixture.workID))
        for dark in [false, true] {
            try png(DragInteractionPreview(model: model, presetID: fixture.workID, session: session),
                    dark: dark, inactive: false)
                .write(to: URL(fileURLWithPath: dir).appendingPathComponent("ui-drag-preview-\(dark).png"))
        }
        XCTAssertFalse(model.hasChanges(presetID: fixture.workID))
    }

    func testRenderPresetDraftActions() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("Render output directory is not set")
        }
        let fixture = try makeTopologyFixture()
        let model = fixture.model
        let presets = model.presets
        let key = try XCTUnwrap(presets.state.selectedKey)
        let drag = PresetAppDrag(sessionID: presets.dragSessionID, topologyKey: key,
                                 presetID: fixture.workID, displayUUID: "DELL-1", spaceIndex: 1,
                                 bundleID: "com.apple.dt.Xcode")
        for action in ["undo", "save"] {
            XCTAssertTrue(presets.moveApp(drag, toDisplay: "DELL-1", spaceIndex: 2, presetID: fixture.workID))
            let data = try png(MainWindowView(model: model), dark: false, inactive: false,
                               size: action == "save" ? MainWindowController.minimumSize : MainWindowController.defaultSize)
            try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("ui-preset-draft-\(action).png"))
            let request = VNRecognizeTextRequest()
            request.recognitionLanguages = ["zh-Hans", "en-US"]
            request.recognitionLevel = .accurate
            try VNImageRequestHandler(data: data).perform([request])
            let text = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined()
            XCTAssertTrue(text.contains(localization.text("discard", table: "Presets")), text)
            XCTAssertTrue(text.contains(localization.text("saveChanges", table: "Presets")), text)
            if action == "undo" { presets.discardChanges(presetID: fixture.workID) }
            else { presets.saveChanges(presetID: fixture.workID) }
            XCTAssertFalse(presets.hasChanges(presetID: fixture.workID))
        }
        try png(MainWindowView(model: model), dark: true, inactive: false)
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("ui-preset-saved-dark.png"))
    }

    /// Fixed header: three pages in both appearances, plus an arrangement scrolled under the header.
    func testRenderHeaderPages() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("Set WINDUCTOR_MAINWINDOW_RENDER_DIR to render test windows")
        }
        let fixture = try makeTopologyFixture()
        let model = fixture.model
        let output = URL(fileURLWithPath: dir, isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        let pages: [(String, MainWindowPage?, CGFloat)] = [("topology", nil, 0), ("general", .general, 0),
                                                           ("about", .about, 0), ("topology-scrolled", nil, 64)]
        for (name, page, scroll) in pages {
            if let page { model.select(page) } else { model.selectCurrentTopology() }
            for dark in [false, true] {
                try png(MainWindowView(model: model), dark: dark, inactive: false, scrollBy: scroll)
                    .write(to: output.appendingPathComponent("ui-main-header-\(name)-\(dark ? "dark" : "light").png"))
            }
        }
    }

    /// Black/white step measures the 10%–90% brightness transition separately from opacity.
    func testRenderHeaderBlurProfile() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("Render output directory is not set")
        }
        let view = ZStack(alignment: .top) {
            HStack(spacing: 0) { Color.black; Color.white }
            MainWindowHeader()
                .background {
                    HeaderBackdrop {
                        HStack(spacing: 0) { Color.black; Color.white }
                    }
                }
        }
        .ignoresSafeArea()
        let data = try png(view, dark: false, inactive: false)
        try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("ui-header-blur-profile.png"))
        let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
        let scale = CGFloat(rep.pixelsWide) / MainWindowController.defaultSize.width
        let row = Int(25 * scale)
        let values = (0..<rep.pixelsWide).map { x -> CGFloat in
            guard let c = rep.colorAt(x: x, y: row)?.usingColorSpace(.deviceRGB) else { return 0 }
            return (c.redComponent + c.greenComponent + c.blueComponent) / 3
        }
        let center = rep.pixelsWide / 2
        let low = values[center - 150], high = values[center + 150]
        let left = try XCTUnwrap((center - 140..<center + 140).first { values[$0] >= low + (high - low) * 0.1 })
        let right = try XCTUnwrap((center - 140..<center + 140).first { values[$0] >= low + (high - low) * 0.9 })
        print("[header-blur-profile] transition10to90=\(CGFloat(right - left) / scale)pt; sigma≈\(CGFloat(right - left) / scale / 2.563)pt")
        let transition = CGFloat(right - left) / scale
        XCTAssertEqual(transition, 43.5 * 0.5, accuracy: 1.5, "Original glass measured 43.5pt; Gaussian transition width must halve")
    }

    /// Header left/bottom borders match content; the corner must not double-composite translucent lines.
    func testRenderHeaderBordersMatchContentSeparator() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("Render output directory is not set")
        }
        let fixture = try makeTopologyFixture()
        fixture.model.select(.about)
        for dark in [false, true] {
            let data = try png(MainWindowView(model: fixture.model), dark: dark, inactive: false)
            try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("ui-header-borders-\(dark ? "dark" : "light").png"))
            let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
            let scale = CGFloat(rep.pixelsWide) / MainWindowController.defaultSize.width
            let left = Int(MainWindowMetrics.sidebarWidth * scale)
            let bottom = Int(MainWindowMetrics.headerHeight * scale)
            func rgb(_ x: Int, _ y: Int) throws -> [CGFloat] {
                let color = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                return [color.redComponent, color.greenComponent, color.blueComponent]
            }
            let base = try rgb(left + Int(4 * scale), Int(25 * scale))
            let line = try rgb(left, Int(25 * scale))
            if !dark {
                let bodyBase = try rgb(left + Int(4 * scale), Int(80 * scale))
                for component in base + bodyBase {
                    XCTAssertEqual(component, 1, accuracy: 0.01, "Light header and blank content must both be white")
                }
            }
            XCTAssertGreaterThan(zip(base, line).map { abs($0 - $1) }.max() ?? 0, 0.03, "Border must remain visible")
            let samples = [(left, Int(80 * scale)), (left + Int(200 * scale), bottom - 1), (left, bottom - 1)]
            for (x, y) in samples {
                for (actual, expected) in zip(try rgb(x, y), line) {
                    XCTAssertEqual(actual, expected, accuracy: 0.01, "Vertical, horizontal and crossing lines must match in both appearances")
                }
            }
            // One point spans scale physical pixels; the adjacent interior returns to page background.
            for (actual, expected) in zip(try rgb(left + Int(scale), Int(25 * scale)), base) {
                XCTAssertEqual(actual, expected, accuracy: 0.01, "Left border must be exactly 1pt wide")
            }
            for (actual, expected) in zip(try rgb(left + Int(200 * scale), bottom - Int(scale) - 1), base) {
                XCTAssertEqual(actual, expected, accuracy: 0.01, "Bottom border must be exactly 1pt high")
            }
        }
    }

    /// Inspect production native buttons, using AppKit alignment geometry rather than shadows or OCR.
    func testContentButtonLabelsAreVerticallyCentered() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("Render output directory is not set")
        }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = ProcessInfo.processInfo.environment["WINDUCTOR_APP_BUNDLE_PATH"].map(URL.init(fileURLWithPath:))
            ?? repo.appendingPathComponent("build/Winductor.app")
        let productSDK = try linkedSDK(app.appendingPathComponent("Contents/MacOS/Winductor"))
        let hostSDK = try linkedSDK(XCTUnwrap(Bundle.main.executableURL))
        print("[render-sdk] product=\(productSDK) host=\(hostSDK)")
        guard hostSDK == productSDK else { throw XCTSkip("Use the product-SDK-matched test host") }
        let model = try makeModel()
        let cases: [(MainWindowPage, [(String, String, Bool)])] = [
            (model.state.selection, [("save", localization.text("save.action", table: "Presets"), false),
                                    ("restore-1", localization.text("restore", table: "Presets"), false), ("more-1", "", true),
                                    ("restore-2", localization.text("restore", table: "Presets"), false), ("more-2", "", true)]),
            (.general, [("guide", localization.text("general.guide", table: "Shell"), false),
                        ("undo", localization.text("general.undo", table: "Shell"), false),
                        ("presets-folder", localization.text("general.finder", table: "Shell"), false),
                        ("logs-folder", localization.text("general.finder", table: "Shell"), false)]),
            (.about, [("release-notes", localization.text("about.releaseNotes", table: "Shell"), false)]),
        ]
        for (page, labels) in cases {
            model.select(page)
            for dark in [false, true] {
                var captures: [(CGRect, CGFloat)] = []
                let data = try png(MainWindowView(model: model), dark: dark, inactive: false, inspect: { host, window in
                    // Content actions are bordered push buttons in the content pane. Sidebar
                    // navigation, borderless disclosure controls and the language picker are
                    // different public control roles; no fixed bezel insets identify these controls.
                    let buttons = self.descendants(host).compactMap { $0 as? NSButton }
                        .filter { button in
                            let frame = button.convert(button.bounds, to: host)
                            return button.isEnabled && button.isBordered && !(button is NSPopUpButton)
                                && frame.minX >= MainWindowMetrics.sidebarWidth && !button.visibleRect.isEmpty
                        }
                        .sorted {
                            let a = $0.convert($0.bounds, to: nil), b = $1.convert($1.bounds, to: nil)
                            return abs(a.midY - b.midY) > 1 ? a.midY > b.midY : a.minX < b.minX
                        }
                    for button in buttons {
                        let alignment = button.convert(button.alignmentRect(forFrame: button.frame), from: button.superview)
                        let frame = button.convert(alignment, to: nil)
                        let face = CGRect(x: frame.minX, y: window.frame.height - frame.maxY,
                                          width: frame.width, height: frame.height)
                        captures.append((face, window.backingScaleFactor))
                    }
                })
                try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("ui-button-centers-\(page)-\(dark ? "dark" : "light").png"))
                XCTAssertEqual(captures.count, labels.count, "All production content buttons must be inspected: \(captures.map { $0.0 })")
                guard captures.count == labels.count else { continue }
                for (capture, label) in zip(captures, labels) {
                    let (face, scale) = capture
                    let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
                    let crop = CGRect(x: (face.minX - 3) * scale, y: (face.minY - 3) * scale,
                                      width: (face.width + 6) * scale, height: (face.height + 6) * scale)
                    let image = try XCTUnwrap(rep.cgImage?.cropping(to: crop))
                    try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])).write(to:
                        URL(fileURLWithPath: dir).appendingPathComponent("button-\(label.0)-\(dark ? "dark" : "light").png"))
                    var ink: [(x: Int, y: Int)] = []
                    for y in Int((face.minY + 2) * scale)..<Int((face.maxY - 2) * scale) {
                        for x in Int((face.minX + 3) * scale)..<Int((face.maxX - 3) * scale) {
                            let color = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                            let value = (color.redComponent + color.greenComponent + color.blueComponent) / 3
                            if dark ? value > 0.55 : value < 0.55 { ink.append((x, y)) }
                        }
                    }
                    // The public system font's capital box supplies the optical center. Its CJK
                    // fallback runs share the same ascent/descent but have different ink extents.
                    // Compare native raster offsets from H, whose ink spans that capital box;
                    // neither independent reference uses ContentButtonStyle or its label offset.
                    func referenceOffset(_ title: String, suffix: String) throws -> CGFloat {
                        let reference = NSButton(title: title, target: nil, action: nil)
                        reference.font = NSFont.systemFont(ofSize: 13)
                        reference.bezelStyle = .rounded
                        reference.controlSize = .regular
                        reference.frame.size = reference.frame(forAlignmentRect: CGRect(origin: .zero, size: face.size)).size
                        reference.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        let screen = try RenderEnvironment.screen()
                        let nativeWindow = KeyWindow(contentRect: NSRect(x: screen.frame.midX, y: screen.frame.maxY - 1,
                            width: reference.frame.width, height: reference.frame.height),
                            styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
                        nativeWindow.animationBehavior = .none
                        nativeWindow.appearance = reference.appearance
                        nativeWindow.contentView = reference
                        nativeWindow.makeKeyAndOrderFront(nil)
                        defer { nativeWindow.orderOut(nil) }
                        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                        XCTAssertEqual(nativeWindow.backingScaleFactor, scale, "Native reference must use the production backing scale")
                        let bitmap = NSBitmapImageRep(cgImage: try Self.settledComposited(nativeWindow))
                        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to:
                            URL(fileURLWithPath: dir).appendingPathComponent("reference-\(label.0)-\(suffix)-\(dark ? "dark" : "light").png"))
                        let alignment = reference.convert(reference.alignmentRect(forFrame: reference.frame), from: reference.superview)
                        let nativeFace = reference.convert(alignment, to: nil)
                        let top = nativeWindow.frame.height - nativeFace.maxY
                        var rows: [Int] = []
                        for y in Int((top + 2) * scale)..<Int((top + alignment.height - 2) * scale) {
                            for x in Int((alignment.minX + 3) * scale)..<Int((alignment.maxX - 3) * scale) {
                                let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                                let value = (color.redComponent + color.greenComponent + color.blueComponent) / 3
                                if color.alphaComponent > 0.5, dark ? value > 0.55 : value < 0.55 { rows.append(y) }
                            }
                        }
                        let first = try XCTUnwrap(rows.min()), last = try XCTUnwrap(rows.max())
                        return CGFloat(first + last + 1) / (2 * scale) - (top + alignment.height / 2)
                    }
                    func symbolReferenceOffset() throws -> CGFloat {
                        let screen = try RenderEnvironment.screen()
                        let symbol = try XCTUnwrap(NSImage(systemSymbolName: "ellipsis", accessibilityDescription: nil)?
                            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .regular)))
                        let view = NSImageView(frame: NSRect(origin: .zero, size: face.size))
                        view.image = symbol
                        view.imageScaling = .scaleNone
                        view.imageAlignment = .alignCenter
                        view.contentTintColor = .labelColor
                        let nativeWindow = KeyWindow(contentRect: NSRect(x: screen.frame.midX, y: screen.frame.maxY - 1,
                            width: face.width, height: face.height), styleMask: [.borderless], backing: .buffered, defer: false, screen: screen)
                        nativeWindow.animationBehavior = .none
                        nativeWindow.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                        nativeWindow.backgroundColor = dark ? .black : .white
                        nativeWindow.contentView = view
                        nativeWindow.orderFront(nil)
                        defer { nativeWindow.orderOut(nil) }
                        RunLoop.main.run(until: Date().addingTimeInterval(0.15))
                        XCTAssertEqual(nativeWindow.backingScaleFactor, scale)
                        let bitmap = NSBitmapImageRep(cgImage: try Self.settledComposited(nativeWindow))
                        try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to:
                            URL(fileURLWithPath: dir).appendingPathComponent("reference-\(label.0)-symbol-\(dark ? "dark" : "light").png"))
                        var rows: [Int] = []
                        for y in 0..<bitmap.pixelsHigh {
                            for x in 0..<bitmap.pixelsWide {
                                let color = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                                let value = (color.redComponent + color.greenComponent + color.blueComponent) / 3
                                if dark ? value > 0.55 : value < 0.55 { rows.append(y) }
                            }
                        }
                        return CGFloat(try XCTUnwrap(rows.min()) + XCTUnwrap(rows.max()) + 1) / (2 * scale) - face.height / 2
                    }
                    let textReference = label.2 ? 0 : try referenceOffset(label.1, suffix: "label")
                    let anchor = "H"
                    let anchorReference = label.2 ? 0 : try referenceOffset(anchor, suffix: "anchor")
                    let expected = label.2 ? try symbolReferenceOffset() : textReference - anchorReference
                    var components = [(label.0, ink, expected)]
                    if page == .about {
                        // The trailing chevron is the final contiguous ink-column component.
                        // Its separating whitespace is discovered from this localized raster.
                        let columns = Set(ink.map(\.x))
                        var arrowLeft = try XCTUnwrap(columns.max())
                        while columns.contains(arrowLeft - 1) { arrowLeft -= 1 }
                        let textInk = ink.filter { $0.x < arrowLeft }
                        let arrowInk = ink.filter { $0.x >= arrowLeft }
                        XCTAssertFalse(textInk.isEmpty)
                        XCTAssertFalse(arrowInk.isEmpty)
                        components = [("release-notes-label", textInk, expected), ("release-notes-arrow", arrowInk, 0)]
                    }
                    for (name, pixels, reference) in components {
                        let top = try XCTUnwrap(pixels.map(\.y).min()), bottom = try XCTUnwrap(pixels.map(\.y).max())
                        let delta = CGFloat(top + bottom + 1) / (2 * scale) - face.midY
                        print("[button-centering] \(name) dark=\(dark) inkMinusAlignmentCenter=\(delta)pt expectedFromNativeReference=\(reference)pt alignment=\(face) ink=\(top)...\(bottom)")
                        XCTAssertEqual(delta, reference, accuracy: 0.5 / scale,
                                       "\(name): typographic center must agree within half a physical pixel")
                    }
                }
                let disabled = try png(MainWindowView(model: model).disabled(true), dark: dark, inactive: false)
                try disabled.write(to: URL(fileURLWithPath: dir).appendingPathComponent("ui-button-centers-\(page)-\(dark ? "dark" : "light")-disabled.png"))
            }
        }
    }

    func testContentButtonStyleKeepsActionsAndDisabledState() throws {
        // Exercise text and icon callers; deletion confirmation still uses NSAlert.
        for hasText in [true, false] {
            for enabled in [true, false] {
                var calls = 0
                let control = hasText
                    ? AnyView(Button(localization.text("restore", table: "Presets")) { calls += 1 }.contentButtonStyle())
                    : AnyView(Button { calls += 1 } label: {
                        Image(systemName: "ellipsis").frame(width: 16, height: 16)
                    }.contentButtonStyle())
                let button = control.disabled(!enabled)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                let host = NSHostingView(rootView: button)
                let window = KeyWindow(contentRect: NSRect(x: -8000, y: -8000, width: 160, height: 60),
                                       styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.contentView = host
                NSApplication.shared.activate(ignoringOtherApps: true)
                window.makeKeyAndOrderFront(nil)
                RunLoop.main.run(until: Date().addingTimeInterval(0.3))
                for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: NSPoint(x: 80, y: 30),
                        modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: window.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    NSApplication.shared.sendEvent(event)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.1))
                window.orderOut(nil)
                XCTAssertEqual(calls, enabled ? 1 : 0, "hasText=\(hasText) enabled=\(enabled): preserve a single click and disabled behavior")
            }
        }
    }

    func testEveryDisplayTileReceivesClicks() throws {
        try assertEveryTileReceivesClicks(portrait: false, width: 645)
        try assertEveryTileReceivesClicks(portrait: true, width: 505)
    }

    /// Real events exercise hit testing for stacked and portrait displays; click again to clear the filter.
    private func assertEveryTileReceivesClicks(portrait: Bool, width: CGFloat) throws {
        let fixture = try makeTopologyFixture(portrait: portrait)
        let fixtureDirectory = try XCTUnwrap(directory)
        defer { try? FileManager.default.removeItem(at: fixtureDirectory) }
        let model = fixture.model
        let selected = try XCTUnwrap(model.presets.state.selected)
        let size = CGSize(width: width, height: 150)
        let host = NSHostingView(rootView: ArrangementDiagram(state: model.presets.state,
            displays: selected.displays, isDimmed: false, onSelect: model.presets.selectDisplay))
        let window = KeyWindow(contentRect: NSRect(x: -8000, y: -8000, width: size.width, height: size.height),
                               styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil) }
        RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        let arranged = DisplayArrangementLayout.layout(selected.displays, in: size, padding: 16)
        for display in arranged {
            let point = NSPoint(x: display.rect.midX, y: size.height - display.rect.midY)
            for expected: String? in [display.uuid, nil] {
                for type: NSEvent.EventType in [.leftMouseDown, .leftMouseUp] {
                    let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                        context: nil, eventNumber: 1, clickCount: 1, pressure: 1))
                    NSApplication.shared.sendEvent(event)
                    RunLoop.main.run(until: Date().addingTimeInterval(0.02))
                }
                RunLoop.main.run(until: Date().addingTimeInterval(0.05))
                XCTAssertEqual(model.presets.state.selectedDisplayUUID, expected, "Click \(display.uuid)")
            }
        }
    }

    // MARK: Fixtures: current built-in + two DELLs with two Presets; Home with three; laptop with one.

    private func makeModel() throws -> MainWindowModel {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-mainrender-\(UUID().uuidString)", isDirectory: true)
        let clock = Unboxed(Date(timeIntervalSince1970: 1_794_148_200))
        let store = PresetStore(directory: directory, now: { clock.value })
        let office = topology([("BUILTIN", "内置视网膜显示器", 0), ("DELL-1", "DELL U2723QE", 1512),
                               ("DELL-2", "DELL U2723QE", 4072)])
        let home = topology([("BUILTIN", "内置视网膜显示器", 0), ("LG-1", "LG HDR 4K", 1512)])
        let laptop = topology([("BUILTIN", "内置视网膜显示器", 0)])
        for (name, topo) in [("旧", laptop), ("家", home), ("周末", home), ("游戏", home), ("工作", office), ("演示", office)] {
            try store.addPreset(name: name, snapshot: Snapshot(capturedAt: clock.value, topology: [], spaces: [], windows: []),
                                topology: topo)
            clock.value = clock.value.addingTimeInterval(60)
        }
        try store.setAlias("家里", topologyKey: home.identity.key)
        try store.setAlias("内置 + DELL U2723QE ×2", topologyKey: office.identity.key)

        let dialogs = NoDialogs()
        let overwrite = OverwritePresetFlow(
            store: store,
            capture: { LayoutCapture(snapshot: Snapshot(capturedAt: clock.value, topology: [], spaces: [], windows: []),
                                     topology: office) },
            availability: { .available }, confirm: dialogs,
            localization: localization, captureExecutor: { $0() }, mainExecutor: { $0() })
        let presets = PresetManagerModel(store: store, topologyProvider: { office }, overwrite: overwrite,
                                         restore: { _, _ in }, dialogs: dialogs, localization: localization)
        let undo = LastRestoreUndo(performer: TestUndoPerformer(canUndo: true), readiness: { true },
                                   enqueue: { $0() }, notifier: TestNotificationRecorder(), refresh: {}, localization: localization)
        let login = TestLoginItem()
        login.enabled = true
        // General has Screen Recording missing, matching the prototype yellow status dot.
        let notReady = PermissionMonitor.Status(accessibilityGranted: true, screenCaptureGranted: false,
                                                screenCaptureNeedsReconfirm: false)
        return MainWindowModel(presets: presets, permissionStatus: notReady, undo: undo, loginItem: login,
                               openPermissionGuide: {},
                               presetsFolder: PresetStore.defaultDirectory,
                               logsFolder: SnapshotStore.defaultLogDirectory,
                               refreshPresentations: {}, localization: localization, languageSettings: languageSettings())
    }

    // MARK: Arrangement fixtures: office DELL pair above built-in, Home LG + built-in, laptop only.

    private struct TopologyFixture {
        let model: MainWindowModel
        let workID: String
        let homeKey: String
    }

    private func makeTopologyFixture(portrait: Bool = false, longLabels: Bool = false) throws -> TopologyFixture {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("winductor-toporender-\(UUID().uuidString)", isDirectory: true)
        let clock = Unboxed(Date(timeIntervalSince1970: 1_794_148_200))
        let store = PresetStore(directory: directory, now: { clock.value })
        let office = portrait
            ? screens([("BUILTIN", "内置视网膜显示器", CGRect(x: 0, y: 0, width: 1512, height: 982), true),
                       ("DELL-1", "DELL P2419H", CGRect(x: 1512, y: 0, width: 1920, height: 1080), false),
                       ("DELL-2", "DELL P2419H", CGRect(x: 3432, y: -480, width: 1080, height: 1920), false)])
            : screens([("DELL-1", "DELL U2723QE", CGRect(x: 0, y: 0, width: 2560, height: 1440), false),
                              ("DELL-2", "DELL U2723QE", CGRect(x: 2560, y: 0, width: 2560, height: 1440), false),
                              ("BUILTIN", "内置视网膜显示器", CGRect(x: 1800, y: 1440, width: 1512, height: 982), true)])
        let home = screens([("LG-1", "LG UltraFine", CGRect(x: -400, y: 0, width: 2560, height: 1440), false),
                            ("BUILTIN", "内置视网膜显示器", CGRect(x: 2160, y: 458, width: 1512, height: 982), true)])
        let laptop = screens([("BUILTIN", "内置视网膜显示器", CGRect(x: 0, y: 0, width: 1512, height: 982), true)])

        let xcode = "com.apple.dt.Xcode", safari = "com.apple.Safari", slack = "com.tinyspeck.slackmacgap"
        let mail = "com.apple.mail", terminal = "com.apple.Terminal", notion = "notion.id"
        let keynote = "com.apple.iWork.Keynote", music = "com.apple.Music", messages = "com.apple.MobileSMS"
        let notes = "com.apple.Notes", finder = "com.apple.finder", pages = "com.apple.iWork.Pages"
        typealias Desk = (display: String, index: Int, fullscreen: String?, apps: [(String, Int, Int)])
        func add(_ name: String, on topology: ObservedTopology, _ desks: [Desk]) throws -> Preset {
            let snapshot = Snapshot(
                capturedAt: clock.value,
                topology: topology.displays.map {
                    TopologyDisplay(uuid: $0.uuid, localizedName: $0.name, frame: $0.frame, orientation: $0.rotation)
                },
                spaces: desks.map { SnapshotSpace(displayUUID: $0.display, index: $0.index,
                                                  kind: $0.fullscreen == nil ? .user : .fullscreen,
                                                  fullscreenAppBundleID: $0.fullscreen) },
                windows: desks.flatMap { desk in
                    desk.apps.flatMap { bundleID, count, minimized in
                        (0..<count).map { i in
                            SnapshotWindow(bundleID: bundleID, title: "w\(i)", siblingIndex: i, displayUUID: desk.display,
                                           spaceIndex: desk.index, x: 0, y: 0, w: 0.5, h: 0.5, minimized: i < minimized)
                        }
                    }
                })
            defer { clock.value = clock.value.addingTimeInterval(3600) }
            return try store.addPreset(name: name, snapshot: snapshot, topology: topology)
        }

        try add("出差", on: laptop, [("BUILTIN", 1, nil, [(safari, 1, 0)]), ("BUILTIN", 2, nil, [(slack, 1, 0)])])
        try add("写代码", on: home, [("LG-1", 1, nil, [(xcode, 1, 0), (terminal, 2, 0)]),
                                    ("BUILTIN", 1, nil, [(safari, 1, 0)])])
        try add("晚间", on: home, [("LG-1", 1, nil, [(safari, 2, 0), (music, 1, 0)]),
                                  ("BUILTIN", 1, nil, [(messages, 1, 0)])])
        let work = try add(longLabels ? "工作 — A very long saved preset name for development and design" : "工作", on: office, [
            ("DELL-1", 1, nil, [(xcode, 2, 0), (safari, 3, 1)]), ("DELL-1", 2, nil, [(slack, 1, 0), (mail, 1, 0)]),
            ("DELL-2", 1, nil, [(terminal, 4, 0), (notion, 1, 0)]), ("DELL-2", 2, keynote, []),
            ("BUILTIN", 1, nil, [(music, 1, 0), (messages, 1, 0)]),
        ])
        try add("演示", on: office, [
            ("DELL-1", 1, nil, [(finder, 1, 0)]), ("DELL-1", 2, nil, [(safari, 1, 0)]), ("DELL-1", 3, nil, []),
            ("DELL-1", 4, keynote, []), ("DELL-2", 1, nil, []), ("BUILTIN", 1, nil, [(notes, 2, 0)]),
        ])
        try add("写作", on: office, [
            ("DELL-1", 1, nil, [(pages, 1, 0)]), ("DELL-2", 1, nil, [(safari, 2, 0), (notes, 1, 0)]),
            ("BUILTIN", 1, nil, [(music, 1, 0)]),
        ])
        // Auto Presets: office Work and Home Evening; office last restored Work.
        try store.setAuto(true, presetID: work.id, topologyKey: office.identity.key)
        if let evening = store.topology(key: home.identity.key)?.presets.first(where: { $0.name == "晚间" }) {
            try store.setAuto(true, presetID: evening.id, topologyKey: home.identity.key)
        }
        try store.recordRestored(presetID: work.id, topologyKey: office.identity.key)
        try store.setAlias("家里", topologyKey: home.identity.key)
        try store.setAlias("内置 + DELL U2723QE ×2", topologyKey: office.identity.key)

        let names = [xcode: "Xcode", safari: "Safari", slack: "Slack", mail: "邮件", terminal: "终端", notion: "Notion",
                     keynote: "Keynote", music: "音乐", messages: "信息", notes: "备忘录", finder: "访达", pages: "Pages 文稿"]
        // Live DELL #1 has two user Desktops; the three-Desktop Demo shows a shortage.
        let live = [SpaceEntry(spaceID: 1, displayUUID: "DELL-1", index: 1, kind: SpaceKind.user),
                    SpaceEntry(spaceID: 2, displayUUID: "DELL-1", index: 2, kind: SpaceKind.user),
                    SpaceEntry(spaceID: 3, displayUUID: "DELL-2", index: 1, kind: SpaceKind.user),
                    SpaceEntry(spaceID: 4, displayUUID: "DELL-2", index: 2, kind: SpaceKind.user),
                    SpaceEntry(spaceID: 5, displayUUID: "BUILTIN", index: 1, kind: SpaceKind.user)]
        let dialogs = NoDialogs()
        let overwrite = OverwritePresetFlow(
            store: store,
            capture: { LayoutCapture(snapshot: Snapshot(capturedAt: clock.value, topology: [], spaces: [], windows: []),
                                     topology: office) },
            availability: { .available }, confirm: dialogs,
            localization: localization, captureExecutor: { $0() }, mainExecutor: { $0() })
        let presets = PresetManagerModel(store: store, topologyProvider: { office }, overwrite: overwrite,
                                         restore: { _, _ in }, dialogs: dialogs,
                                         currentSpaces: { live }, appName: { names[$0] }, localization: localization)
        let ready = PermissionMonitor.Status(accessibilityGranted: true, screenCaptureGranted: true,
                                             screenCaptureNeedsReconfirm: false)
        let undo = LastRestoreUndo(performer: TestUndoPerformer(), readiness: { true }, enqueue: { $0() },
                                   notifier: TestNotificationRecorder(), refresh: {}, localization: localization)
        let model = MainWindowModel(presets: presets, permissionStatus: ready, undo: undo, loginItem: TestLoginItem(),
                                    openPermissionGuide: {},
                                    presetsFolder: PresetStore.defaultDirectory,
                                    logsFolder: SnapshotStore.defaultLogDirectory,
                                    refreshPresentations: {}, localization: localization, languageSettings: languageSettings())
        return TopologyFixture(model: model, workID: work.id, homeKey: home.identity.key)
    }

    private func screens(_ list: [(String, String, CGRect, Bool)]) -> ObservedTopology {
        ObservedTopology(screens: list.map { uuid, name, frame, builtin in
            TopologyScreen(uuid: uuid, name: name, frame: frame,
                           pixelWidth: Int(frame.width), pixelHeight: Int(frame.height), rotation: 0,
                           isMirrored: false, isBuiltin: builtin)
        })
    }

    private func topology(_ screens: [(String, String, CGFloat)]) -> ObservedTopology {
        ObservedTopology(screens: screens.map { uuid, name, x in
            TopologyScreen(uuid: uuid, name: name, frame: CGRect(x: x, y: 0, width: x == 0 ? 1512 : 2560, height: 1440),
                           pixelWidth: 3024, pixelHeight: 1964, rotation: 0, isMirrored: false)
        })
    }

    func testRenderLocalizationMatrix() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("Render output directory is not set")
        }
        let fixture = try makeTopologyFixture(portrait: true, longLabels: true)
        for (name, page) in [("arrangement", fixture.model.state.selection), ("general", .general), ("about", .about)] {
            fixture.model.select(page)
            for (sizeName, size) in [("minimum", MainWindowController.minimumSize), ("default", MainWindowController.defaultSize)] {
                for dark in [false, true] {
                    let data = try png(MainWindowView(model: fixture.model), dark: dark, inactive: false, size: size)
                    try data.write(to: URL(fileURLWithPath: dir).appendingPathComponent("matrix-\(name)-\(sizeName)-\(dark ? "dark" : "light").png"))
                }
            }
        }
    }

    // MARK: Rendering

    /// AppKit/SwiftUI compatibility follows the main executable SDK; match the product host.
    private func linkedSDK(_ executable: URL) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/otool")
        process.arguments = ["-l", executable.path]
        process.standardOutput = output
        try process.run()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0)
        for line in text.split(separator: "\n") {
            let fields = line.split(whereSeparator: { $0.isWhitespace })
            if fields.count == 2 && fields[0] == "sdk" { return String(fields[1]) }
        }
        XCTFail("Main executable has no SDK marker: \(executable.path)")
        throw XCTSkip("Cannot verify linked SDK")
    }

    /// - Parameter scrollBy: Content scroll offset in points (zero is the top).
    private func png<V: View>(_ view: V, dark: Bool, inactive: Bool, scrollBy: CGFloat = 0,
                              size: NSSize = MainWindowController.defaultSize,
                              inspect: ((NSView, NSWindow) throws -> Void)? = nil) throws -> Data {
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        let host = NSHostingView(rootView: view.environment(\.controlActiveState, inactive ? .inactive : .key))
        let scaleSetting = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_SCALE"]
        let wants1x = scaleSetting == "1"
        let wants2x = scaleSetting == "2"
        let screen = wants1x
            ? NSScreen.screens.filter { $0.backingScaleFactor == 1 }.max { $0.frame.maxY < $1.frame.maxY }
            : wants2x ? NSScreen.screens.filter { $0.backingScaleFactor == 2 }.min { $0.frame.minY < $1.frame.minY } : NSScreen.main
        if (wants1x || wants2x) && screen == nil { throw XCTSkip("No real display at requested scale; resized images are not acceptance evidence") }
        let window = KeyWindow(contentRect: NSRect(x: -8000, y: -8000, width: size.width, height: size.height),
                               styleMask: MainWindowController.styleMask, backing: .buffered, defer: false, screen: screen)
        window.appearance = appearance
        window.animationBehavior = .none
        let trafficLights = MainWindowController.install(host, in: window)
        if inspect != nil, let screen {
            window.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.midY - size.height / 2))
        } else if wants1x, let screen {
            // Keep one point on the requested display; fully offscreen windows fall back to Retina backing.
            window.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - 1))
        } else if wants2x, let screen {
            window.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.minY - size.height + 1))
        } else {
            window.setFrameOrigin(NSPoint(x: -8000, y: -8000))
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        defer { window.orderOut(nil); withExtendedLifetime(trafficLights) {} }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        print("[render-environment] backingScale=\(window.backingScaleFactor) requestedScale=\(scaleSetting ?? "0") dark=\(dark) width=\(size.width) height=\(size.height)")
        if wants1x { XCTAssertEqual(window.backingScaleFactor, 1) }
        if wants2x { XCTAssertEqual(window.backingScaleFactor, 2) }
        if scrollBy > 0, let scrollView = Self.scrollViews(in: host).max(by: { $0.frame.width < $1.frame.width }) {
            let clip = scrollView.contentView
            clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + scrollBy))
            scrollView.reflectScrolledClipView(clip)
            RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        }
        try inspect?(host, window)
        let image = try Self.settledComposited(window)
        print("[render-pixels] frame=\(window.frame.size) pixels=\(image.width)x\(image.height) backing=\(window.backingScaleFactor)")
        XCTAssertEqual(CGFloat(image.width), window.frame.width * window.backingScaleFactor, accuracy: 1)
        XCTAssertEqual(CGFloat(image.height), window.frame.height * window.backingScaleFactor, accuracy: 1)
        return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
    }

    /// A WindowServer transform may outlive opening animation. Require two exact-size captures
    /// at unchanged geometry; a bounded failure preserves the invalid dimensions as evidence.
    private static func settledComposited(_ window: NSWindow) throws -> CGImage {
        let deadline = Date().addingTimeInterval(2)
        var previousFrame: NSRect?
        var previousScale: CGFloat?
        var ready = false
        var lastSize = "unavailable"
        repeat {
            window.layoutIfNeeded()
            let frame = window.frame, scale = window.backingScaleFactor
            if let image = composited(window) {
                lastSize = "\(image.width)x\(image.height)"
                let exact = image.width == Int((frame.width * scale).rounded())
                    && image.height == Int((frame.height * scale).rounded())
                if exact, ready, previousFrame == frame, previousScale == scale { return image }
                if !exact {
                    print("[render-settle] rejectedPixels=\(lastSize) frame=\(frame.size) backing=\(scale)")
                }
                ready = exact
            } else { ready = false }
            previousFrame = frame
            previousScale = scale
            RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        } while Date() < deadline
        XCTFail("Window capture did not settle: frame=\(window.frame) backing=\(window.backingScaleFactor) pixels=\(lastSize)")
        throw NSError(domain: "RenderCapture", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unsettled window capture"])
    }

    /// Window-server image without shadows. dlsym retains the own-process capture path
    /// unavailable in SDK 15 declarations; unlike ScreenCaptureKit it needs no permission.
    private static func composited(_ window: NSWindow) -> CGImage? {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") else { return nil }
        let createImage = unsafeBitCast(symbol, to: CreateImage.self)
        let includingWindow: UInt32 = 1 << 3  // kCGWindowListOptionIncludingWindow
        let resolution: UInt32 = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_SCALE"] == "1" ? 1 << 4 : 1 << 3
        let options: UInt32 = 1 << 0 | resolution  // boundsIgnoreFraming + nominal/best resolution
        return createImage(.null, includingWindow, UInt32(window.windowNumber), options)?.takeRetainedValue()
    }

    /// Find scroll views; content is wider than sidebar groups.
    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }
}
