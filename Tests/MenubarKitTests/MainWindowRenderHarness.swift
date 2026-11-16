import AppKit
import Core
import SnapshotEngine
import SwiftUI
import XCTest
import Vision
@testable import MenubarKit

// MainWindowRenderHarness — 统一主窗口的离屏渲染（人工与原型 PNG 对照用，ui-refactor 票 03）。
// 默认跳过；设环境变量 WINDUCTOR_MAINWINDOW_RENDER_DIR=<目录> 时把通用页、关于页 × 浅/深色 × key/失焦渲染为 PNG
// （文件名前缀取 WINDUCTOR_MAINWINDOW_RENDER_PREFIX，默认 ui-main-）；
// 拓扑页（ui-refactor 票 04）：当前拓扑展开详情 / 非当前拓扑 / 点屏筛选 × 浅/深色（另附当前拓扑失焦一张），
// 数据仿原型 MockData（前缀取 WINDUCTOR_TOPOLOGY_RENDER_PREFIX，默认 ui-topo-）。
// 固定 header（ui-refactor 票 10）：拓扑页 / 通用 / 关于 × 浅/深色，另附拓扑页上滚到 header 之下一张（看模糊），
// 文件名 ui-main-header-*.png。
// 离屏做法（票 10 改为真窗口形态，同授权窗 harness）：与真窗口同 styleMask / 配置（MainWindowController.install，含红绿灯定位）
// 的离屏标题栏窗口（不被约束回屏幕内），内容视图注入 controlActiveState；取图用窗口服务器合成结果（本进程自己的窗口，
// 不需录屏权限）——材质的背景模糊、真红绿灯与圆角都与真窗口一致（cacheDisplay 画不出背景模糊，仅作取不到时的回退）。
// 例：WINDUCTOR_MAINWINDOW_RENDER_DIR=/tmp swift test --filter MainWindowRenderHarness
final class MainWindowRenderHarness: XCTestCase {
    private final class KeyWindow: NSWindow {
        override var canBecomeKey: Bool { true }
        override var canBecomeMain: Bool { true }
        /// 留在屏幕外（标题栏窗口默认会被约束回可见屏幕，测试期会闪到用户屏幕上）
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

    override func tearDownWithError() throws {
        if let directory { try? FileManager.default.removeItem(at: directory) }
    }

    func testRenderMainWindowPages() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("未设 WINDUCTOR_MAINWINDOW_RENDER_DIR：跳过离屏渲染")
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
            throw XCTSkip("未设 WINDUCTOR_MAINWINDOW_RENDER_DIR：跳过离屏渲染")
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

        // 当前拓扑全部收起（可见「演示」的 Space 不足提示）；再展开「工作」详情（原型 main-current.png 同态）
        model.selectCurrentTopology()
        let presetIDs = model.presets.state.selected?.rows.map(\.id) ?? []
        presetIDs.forEach { model.presets.toggleExpanded(presetID: $0) }
        try render("current-collapsed", darkVariants: [false])
        presetIDs.forEach { model.presets.toggleExpanded(presetID: $0) }  // 详情默认展开（票 10）
        try render("current")
        try render("current", inactive: true, darkVariants: [false])
        // 点屏筛选：只看 DELL #1
        model.presets.selectDisplay("DELL-1")
        try render("filter")
        // 非当前拓扑「家里」（详情默认展开）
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
        // 切页和刷新不是关闭：不能提前丢弃草稿。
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
        for targetIndex in [2, 1, 2, 1] {
            let sources = descendants(host).compactMap { $0 as? PresetAppDragSource.DragSourceView }
                .filter { $0.item?.bundleID == "com.apple.dt.Xcode" && $0.item?.presetID == fixture.workID }
            XCTAssertEqual(sources.count, 1, "只读副本不能创建拖动源")
            let source = try XCTUnwrap(sources.first)
            let item = try XCTUnwrap(source.item)
            source.onBegin?()
            settle()
            let targets = descendants(host).compactMap { $0 as? PresetDisplayDropTarget.DropTargetView }
                .filter { $0.regions.first?.target.displayUUID == "DELL-1" }
            XCTAssertEqual(targets.count, 1, "模糊背景的只读副本不能注册原生落点")
            let target = try XCTUnwrap(targets.first)
            XCTAssertEqual(target.session?.item, item, "实际窗口的接收端不能持有空的旧会话")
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
        XCTAssertFalse(model.hasChanges(presetID: fixture.workID), "回到原布局后清除草稿")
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
        XCTAssertTrue(host.hitTest(sourcePoint) === source, "空闲时落点覆盖层必须允许抓取应用")
        source.onBegin?()
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertGreaterThan(safari.convert(.zero, to: nil).y - safariBefore, 18,
                             "抓起后源桌面的其他应用必须上移填补空位")
        let targetBefore = target.convert(.zero, to: nil).y
        let info = TestDraggingInfo(window: window, source: source,
                                    location: target.convert(NSPoint(x: 20, y: target.bounds.midY), to: nil),
                                    payload: try JSONEncoder().encode(XCTUnwrap(source.item)))
        var candidate: NSView? = host.hitTest(host.superview!.convert(info.draggingLocation, from: nil))
        while let view = candidate, view.registeredDraggedTypes.isEmpty {
            candidate = view.superview
        }
        let destination = try XCTUnwrap(candidate, "目标桌面必须注册原生拖放接收")
        let operation = destination.draggingEntered(info)
        XCTAssertEqual(operation, .move)
        _ = destination.draggingUpdated(info)
        XCTAssertEqual(session.target, .init(displayUUID: "DELL-1", spaceIndex: 2), "悬停必须进入目标桌面")
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertGreaterThan(targetBefore - target.convert(.zero, to: nil).y, 18,
                             "占位必须挤开目标桌面的现有应用")
        XCTAssertFalse(model.hasChanges(presetID: fixture.workID), "预览期间不能写入草稿")
        let previewPosition = target.convert(.zero, to: nil).y
        XCTAssertTrue(destination.prepareForDragOperation(info))
        XCTAssertTrue(destination.performDragOperation(info), "松手必须接受移动")
        XCTAssertTrue(model.hasChanges(presetID: fixture.workID), "松手后必须生成草稿")
        let display = try XCTUnwrap(model.detail(presetID: fixture.workID)?.displays.first { $0.uuid == "DELL-1" })
        XCTAssertFalse(display.spaces[0].apps.contains { $0.bundleID == "com.apple.dt.Xcode" })
        XCTAssertTrue(display.spaces[1].apps.contains { $0.bundleID == "com.apple.dt.Xcode" })
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertEqual(target.convert(.zero, to: nil).y, previewPosition, accuracy: 1,
                       "落点顺序必须与预览一致，松手后不能跳回原位")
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
            XCTAssertEqual(receiver.draggingUpdated(info), .move, "同一次拖动返回源桌面也必须接受悬停")
            settle()
            XCTAssertEqual(session.target, .init(displayUUID: "DELL-1", spaceIndex: index))
            XCTAssertNotNil(session.preview)
            XCTAssertTrue(descendants(host).contains { $0 === source }, "源原生视图必须存活到拖动结束")
            if index == 1 {
                XCTAssertEqual(neighbor.convert(.zero, to: nil).y, originalY, accuracy: 1,
                               "返回源桌面的占位应重新挤开邻居，恢复原来的行高")
                XCTAssertGreaterThan(source.bounds.height, 20, "源行应作为占位恢复高度")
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
        XCTAssertFalse(model.hasChanges(presetID: fixture.workID), "放回源桌面不应产生变更")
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
        source.onEnd?() // 与 Escape / 拖出窗口 / 无效落点的原生结束回调一致。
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
            let route = "桌面 \(sourceIndex) → \(targetIndex)"
            let source = try XCTUnwrap(descendants(host).compactMap { $0 as? PresetAppDragSource.DragSourceView }
                .first { $0.item?.bundleID == "com.apple.finder" && $0.item?.spaceIndex == sourceIndex }, route)
            let item = try XCTUnwrap(source.item)
            let grab = source.convert(NSPoint(x: source.bounds.midX, y: source.bounds.midY), to: host.superview)
            XCTAssertTrue(host.hitTest(grab) === source, "\(route)：必须还能抓取刚刚落地的应用")
            source.onBegin?()
            settle()
            let target = try XCTUnwrap(descendants(host).compactMap { $0 as? PresetDisplayDropTarget.DropTargetView }
                .first { $0.regions.first?.target.displayUUID == "DELL-1" })
            let region = try XCTUnwrap(target.regions.first { $0.target.spaceIndex == targetIndex })
            XCTAssertGreaterThanOrEqual(region.frame.height, 64, "空桌面也要有足够的放置区域")
            // 卡片两侧留白、桌面顶部/底部都由同一个稳定接收面处理。
            for x in [CGFloat(2), target.bounds.midX, target.bounds.maxX - 2] {
                for y in [region.frame.minY + 2, region.frame.midY, region.frame.maxY - 2] {
                    let probe = target.convert(NSPoint(x: x, y: y), to: host.superview)
                    XCTAssertTrue(host.hitTest(probe) === target, "\(route)：整块桌面都须可接收")
                }
            }
            let point = NSPoint(x: target.bounds.midX, y: region.frame.midY)
            var info = TestDraggingInfo(window: window, source: source, location: target.convert(point, to: nil),
                                        payload: try JSONEncoder().encode(item))
            var hit = host.hitTest(host.superview!.convert(info.draggingLocation, from: nil))
            while let candidate = hit, candidate.registeredDraggedTypes.isEmpty { hit = candidate.superview }
            let destination = try XCTUnwrap(hit, "\(route)：原桌面仍须能接收落点")
            XCTAssertTrue(destination === target, "\(route)：命中的必须是目标屏幕")
            if let receiver { XCTAssertTrue(destination === receiver, "往返后仍使用同一个原生接收面") }
            receiver = destination
            XCTAssertEqual(destination.draggingEntered(info), .move, route)
            settle()
            XCTAssertEqual(session.target, .init(displayUUID: "DELL-1", spaceIndex: targetIndex), route)
            XCTAssertEqual(destination.draggingUpdated(info), .move, "列表让位后静止鼠标不能丢失目标")
            XCTAssertEqual(session.target, .init(displayUUID: "DELL-1", spaceIndex: targetIndex), route)
            // 一次拖动里跨过另一个桌面再返回，AppKit 只发送 updated，不会再次 entered。
            let alternateIndex = try XCTUnwrap([1, 2, 3].first { $0 != sourceIndex && $0 != targetIndex })
            for hoveredIndex in [alternateIndex, targetIndex] {
                let hoveredRegion = try XCTUnwrap(target.regions.first { $0.target.spaceIndex == hoveredIndex })
                info = TestDraggingInfo(window: window, source: source,
                    location: target.convert(NSPoint(x: target.bounds.maxX - 2, y: hoveredRegion.frame.midY), to: nil),
                    payload: try JSONEncoder().encode(item))
                XCTAssertEqual(destination.draggingUpdated(info), .move, "再次经过桌面 \(hoveredIndex) 必须出现预览")
                settle()
                XCTAssertEqual(session.target, .init(displayUUID: "DELL-1", spaceIndex: hoveredIndex))
            }
            XCTAssertTrue(destination.prepareForDragOperation(info), route)
            XCTAssertTrue(destination.performDragOperation(info), route)
            source.onEnd?()
            settle()
            let display = try XCTUnwrap(model.detail(presetID: presetID)?.displays.first { $0.uuid == "DELL-1" })
            XCTAssertEqual(display.spaces.filter { $0.apps.contains { $0.bundleID == "com.apple.finder" } }.map(\.index),
                           [targetIndex], "\(route)：应用必须只留在目标桌面")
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

    /// 可选的真实鼠标验收窗口；只使用临时预设，不连接产品恢复管线。
    func testInteractivePresetDrag() throws {
        guard ProcessInfo.processInfo.environment["WINDUCTOR_INTERACTIVE_DRAG_TEST"] == "1" else {
            throw XCTSkip("未启用交互拖动验收")
        }
        let fixture = try makeTopologyFixture()
        let session = PresetDragSession()
        let host = NSHostingView(rootView: DragInteractionPreview(model: fixture.model.presets,
                                                                 presetID: fixture.workID, session: session))
        let window = KeyWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 440),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Winductor Drag Preview — 临时数据"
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
        XCTAssertTrue(fixture.model.presets.hasChanges(presetID: fixture.workID), "须完成一次真实拖放")
        XCTAssertNil(session.item, "拖动结束后清除源状态")
        XCTAssertNil(session.target, "拖动结束后清除落点预览")
    }

    private struct DragInteractionPreview: View {
        @ObservedObject var model: PresetManagerModel
        let presetID: String
        @ObservedObject var session: PresetDragSession

        var body: some View {
            VStack(alignment: .leading, spacing: 18) {
                Text(model.hasChanges(presetID: presetID) ? "已产生预设变更" : "请拖动 Xcode 到同一屏幕的桌面 2")
                if let detail = model.detail(presetID: presetID) {
                    PresetDetailView(detail: detail, model: model, presetID: presetID, dragSession: session)
                }
                Text(session.target == nil ? "无落点预览" : "正在预览目标桌面")
                Spacer()
            }.padding(24)
        }
    }

    func testRenderDragPreview() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("未指定渲染目录")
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
            throw XCTSkip("未指定渲染目录")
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
            XCTAssertTrue(text.contains("撤销变更"), text)
            XCTAssertTrue(text.contains("保存变更"), text)
            if action == "undo" { presets.discardChanges(presetID: fixture.workID) }
            else { presets.saveChanges(presetID: fixture.workID) }
            XCTAssertFalse(presets.hasChanges(presetID: fixture.workID))
        }
        try png(MainWindowView(model: model), dark: true, inactive: false)
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("ui-preset-saved-dark.png"))
    }

    /// 固定 header（票 10）：三页 × 浅/深色 + 拓扑页上滚到 header 之下（排列图从 header 下穿过）
    func testRenderHeaderPages() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("未设 WINDUCTOR_MAINWINDOW_RENDER_DIR：跳过离屏渲染")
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

    /// 黑白阶跃背景：量化 header 的 10%→90% 亮度过渡宽度，避免把透明度误当模糊半径。
    func testRenderHeaderBlurProfile() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("未指定渲染目录")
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
        XCTAssertEqual(transition, 43.5 * 0.5, accuracy: 1.5, "原玻璃实测 43.5pt；新高斯过渡宽度应减半")
    }

    /// header 左侧/底部与内容区左线同色同宽；左下角不允许两条半透明线重复叠色。
    func testRenderHeaderBordersMatchContentSeparator() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("未指定渲染目录")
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
                    XCTAssertEqual(component, 1, accuracy: 0.01, "浅色 header 与内容空白区均为纯白")
                }
            }
            XCTAssertGreaterThan(zip(base, line).map { abs($0 - $1) }.max() ?? 0, 0.03, "不能省掉边框")
            let samples = [(left, Int(80 * scale)), (left + Int(200 * scale), bottom - 1), (left, bottom - 1)]
            for (x, y) in samples {
                for (actual, expected) in zip(try rgb(x, y), line) {
                    XCTAssertEqual(actual, expected, accuracy: 0.01, "浅深色下，竖线/横线/交点同色")
                }
            }
            // 1pt = scale 个物理像素；内侧紧邻像素应回到页面底色。
            for (actual, expected) in zip(try rgb(left + Int(scale), Int(25 * scale)), base) {
                XCTAssertEqual(actual, expected, accuracy: 0.01, "左框只宽 1pt")
            }
            for (actual, expected) in zip(try rgb(left + Int(200 * scale), bottom - Int(scale) - 1), base) {
                XCTAssertEqual(actual, expected, accuracy: 0.01, "底框只高 1pt")
            }
        }
    }

    /// 测实际通用/关于页，不复制按钮实现；比较可见字形与按钮底框的上下中心。
    func testContentButtonLabelsAreVerticallyCentered() throws {
        guard let dir = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_DIR"] else {
            throw XCTSkip("未指定渲染目录")
        }
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let app = ProcessInfo.processInfo.environment["WINDUCTOR_APP_BUNDLE_PATH"].map(URL.init(fileURLWithPath:))
            ?? repo.appendingPathComponent("build/Winductor.app")
        let productSDK = try linkedSDK(app.appendingPathComponent("Contents/MacOS/Winductor"))
        let hostSDK = try linkedSDK(XCTUnwrap(Bundle.main.executableURL))
        print("[render-sdk] product=\(productSDK) host=\(hostSDK)")
        guard hostSDK == productSDK else {
            throw XCTSkip("宿主 SDK \(hostSDK) ≠ 产品 SDK \(productSDK)，不能代替真机验收；请用 Scripts/test-mainwindow-render.sh")
        }
        let legacy = Int(productSDK.split(separator: ".")[0])! < 26
        let model = try makeModel()
        let cases: [(MainWindowPage, [(String, CGRect)])] = [
            (model.state.selection, [("保存当前布局", CGRect(x: 710, y: 323, width: 125, height: 33)),
                                     ("恢复", CGRect(x: 725, y: 376, width: 60, height: 32)),
                                     ("更多图标", CGRect(x: 785, y: 376, width: 50, height: 32))]),
            (.general, [("授权引导", CGRect(x: 458, y: 112, width: 97, height: 32)),
                        ("撤销", CGRect(x: 265, y: 304, width: 55, height: legacy ? 25 : 32)),
                        ("预设文件夹", CGRect(x: 250, y: legacy ? 434 : 438, width: 110, height: legacy ? 28 : 32)),
                        ("日志文件夹", CGRect(x: legacy ? 400 : 410, y: legacy ? 434 : 438, width: 110, height: legacy ? 28 : 32))]),
            (.about, [("发行说明", CGRect(x: 250, y: 221, width: 95, height: 33))]),
        ]
        for (page, buttons) in cases {
            model.select(page)
            for dark in [false, true] {
                let data = try png(MainWindowView(model: model), dark: dark, inactive: false)
                try data.write(to: URL(fileURLWithPath: dir)
                    .appendingPathComponent("ui-button-centers-\(page)-\(dark ? "dark" : "light").png"))
                let disabled = try png(MainWindowView(model: model).disabled(true), dark: dark, inactive: false)
                try disabled.write(to: URL(fileURLWithPath: dir)
                    .appendingPathComponent("ui-button-centers-\(page)-\(dark ? "dark" : "light")-disabled.png"))
                let rep = try XCTUnwrap(NSBitmapImageRep(data: data))
                let scale = CGFloat(rep.pixelsHigh) / MainWindowController.defaultSize.height
                for (name, rect) in buttons {
                    func brightness(_ x: Int, _ y: Int) throws -> CGFloat {
                        let c = try XCTUnwrap(rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB))
                        return (c.redComponent + c.greenComponent + c.blueComponent) / 3
                    }
                    let x0 = Int(rect.minX * scale), x1 = Int(rect.maxX * scale)
                    let y0 = Int(rect.minY * scale), y1 = Int(rect.maxY * scale)
                    let base = try brightness(x0, y0)
                    var faceRows: [Int] = [], inkRows: [Int] = []
                    for y in y0..<y1 {
                        for x in x0..<x1 {
                            let value = try brightness(x, y)
                            // 深色按钮比页面亮；反向的黑色投影不属于可见底框。
                            if (dark ? value - base : base - value) > 0.025 { faceRows.append(y) }
                            if dark ? value > 0.55 : value < 0.55 { inkRows.append(y) }
                        }
                    }
                    let faceTop = try XCTUnwrap(faceRows.min()), faceBottom = try XCTUnwrap(faceRows.max())
                    // Retina 深色原生按钮的外缘高光也可能很亮；只在底框内部找字形，不能把高光当成文字。
                    let chromeInset = Int(2 * scale)
                    inkRows.removeAll { $0 <= faceTop + chromeInset || $0 >= faceBottom - chromeInset }
                    let inkTop = try XCTUnwrap(inkRows.min()), inkBottom = try XCTUnwrap(inkRows.max())
                    let delta = CGFloat(inkTop + inkBottom - faceTop - faceBottom) / (2 * scale)
                    print("[button-centering] \(name) dark=\(dark) inkMinusFaceCenter=\(delta)pt")
                    XCTAssertEqual(delta, 0, accuracy: 0.5 / scale, "\(name)：可见文字应在按钮上下中心（允许半个物理像素的栅格化差异）")
                    if page == .about {
                        // 同一个真实发行说明按钮中，文字和小箭头分别对底框居中。
                        let parts = legacy ? [("文字", 260..<315), ("箭头", 316..<329)] : [("文字", 260..<318), ("箭头", 319..<332)]
                        for (part, range) in parts {
                            var rows: [Int] = []
                            for y in (faceTop + chromeInset + 1)..<(faceBottom - chromeInset) {
                                for x in Int(CGFloat(range.lowerBound) * scale)..<Int(CGFloat(range.upperBound) * scale) {
                                    let value = try brightness(x, y)
                                    if dark ? value > 0.55 : value < 0.55 { rows.append(y) }
                                }
                            }
                            let top = try XCTUnwrap(rows.min()), bottom = try XCTUnwrap(rows.max())
                            let partDelta = CGFloat(top + bottom - faceTop - faceBottom) / (2 * scale)
                            print("[button-centering] 发行说明\(part) dark=\(dark) inkMinusFaceCenter=\(partDelta)pt")
                            XCTAssertEqual(partDelta, 0, accuracy: 0.5 / scale, "发行说明\(part)应对按钮底框上下居中")
                        }
                    }
                }
            }
        }
    }

    func testContentButtonStyleKeepsActionsAndDisabledState() throws {
        // 覆盖此接缝的真实两类调用：普通文字按钮与纯图标按钮。删除确认仍走 NSAlert。
        for hasText in [true, false] {
            for enabled in [true, false] {
                var calls = 0
                let control = hasText
                    ? AnyView(Button("恢复") { calls += 1 }.contentButtonStyle())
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
                XCTAssertEqual(calls, enabled ? 1 : 0, "hasText=\(hasText) enabled=\(enabled)：保留单次点击和禁用态")
            }
        }
    }

    func testEveryDisplayTileReceivesClicks() throws {
        try assertEveryTileReceivesClicks(portrait: false, width: 645)
        try assertEveryTileReceivesClicks(portrait: true, width: 505)
    }

    /// 真事件走 SwiftUI 命中测试：三屏上下排列 / 横竖混排，逐块点击中心并再次点击取消筛选。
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
                XCTAssertEqual(model.presets.state.selectedDisplayUUID, expected, "点击 \(display.uuid)")
            }
        }
    }

    // MARK: 数据：当前「内置 + DELL ×2」2 个预设 / 其他「家里」3 个 / 「内置视网膜显示器」1 个（原型同款）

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
            captureExecutor: { $0() }, mainExecutor: { $0() })
        let presets = PresetManagerModel(store: store, topologyProvider: { office }, overwrite: overwrite,
                                         restore: { _, _ in }, dialogs: dialogs)
        let undo = LastRestoreUndo(performer: TestUndoPerformer(canUndo: true), readiness: { true },
                                   enqueue: { $0() }, notifier: TestNotificationRecorder(), refresh: {})
        let login = TestLoginItem()
        login.enabled = true
        // 通用页按「缺屏幕录制」渲染（与原型 main-general.png 同态：侧栏通用项带黄点）
        let notReady = PermissionMonitor.Status(accessibilityGranted: true, screenCaptureGranted: false,
                                                screenCaptureNeedsReconfirm: false)
        return MainWindowModel(presets: presets, permissionStatus: notReady, undo: undo, loginItem: login,
                               openPermissionGuide: {},
                               presetsFolder: PresetStore.defaultDirectory,
                               logsFolder: SnapshotStore.defaultLogDirectory,
                               refreshPresentations: {})
    }

    // MARK: 拓扑页数据：仿原型 MockData（办公室 DELL ×2 + 内置在下 / 家里 LG + 内置 / 单内置）

    private struct TopologyFixture {
        let model: MainWindowModel
        let workID: String
        let homeKey: String
    }

    private func makeTopologyFixture(portrait: Bool = false) throws -> TopologyFixture {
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
        let work = try add("工作", on: office, [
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
        // 自动：办公室「工作」、家里「晚间」；办公室最近恢复「工作」
        try store.setAuto(true, presetID: work.id, topologyKey: office.identity.key)
        if let evening = store.topology(key: home.identity.key)?.presets.first(where: { $0.name == "晚间" }) {
            try store.setAuto(true, presetID: evening.id, topologyKey: home.identity.key)
        }
        try store.recordRestored(presetID: work.id, topologyKey: office.identity.key)
        try store.setAlias("家里", topologyKey: home.identity.key)
        try store.setAlias("内置 + DELL U2723QE ×2", topologyKey: office.identity.key)

        let names = [xcode: "Xcode", safari: "Safari", slack: "Slack", mail: "邮件", terminal: "终端", notion: "Notion",
                     keynote: "Keynote", music: "音乐", messages: "信息", notes: "备忘录", finder: "访达", pages: "Pages 文稿"]
        // 实时 Space：DELL #1 只有 2 个用户桌面 →「演示」（3 个）提示 Space 不足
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
            captureExecutor: { $0() }, mainExecutor: { $0() })
        let presets = PresetManagerModel(store: store, topologyProvider: { office }, overwrite: overwrite,
                                         restore: { _, _ in }, dialogs: dialogs,
                                         currentSpaces: { live }, appName: { names[$0] })
        let ready = PermissionMonitor.Status(accessibilityGranted: true, screenCaptureGranted: true,
                                             screenCaptureNeedsReconfirm: false)
        let undo = LastRestoreUndo(performer: TestUndoPerformer(), readiness: { true }, enqueue: { $0() },
                                   notifier: TestNotificationRecorder(), refresh: {})
        let model = MainWindowModel(presets: presets, permissionStatus: ready, undo: undo, loginItem: TestLoginItem(),
                                    openPermissionGuide: {},
                                    presetsFolder: PresetStore.defaultDirectory,
                                    logsFolder: SnapshotStore.defaultLogDirectory,
                                    refreshPresentations: {})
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

    // MARK: 渲染

    /// AppKit/SwiftUI 的外观兼容路径由主可执行 SDK 标记决定，不能用新版 XCTest 外观代验旧 SDK 产品。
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
        XCTFail("主可执行缺少 SDK 标记：\(executable.path)")
        throw XCTSkip("无法核对 linked-SDK")
    }

    /// - Parameter scrollBy: 页面滚动视图下滚的点数（0 = 顶部）
    private func png<V: View>(_ view: V, dark: Bool, inactive: Bool, scrollBy: CGFloat = 0,
                              size: NSSize = MainWindowController.defaultSize) throws -> Data {
        let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
        let host = NSHostingView(rootView: view.environment(\.controlActiveState, inactive ? .inactive : .key))
        let scaleSetting = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_SCALE"]
        let wants1x = scaleSetting == "1"
        let wants2x = scaleSetting == "2"
        let screen = wants1x
            ? NSScreen.screens.filter { $0.backingScaleFactor == 1 }.max { $0.frame.maxY < $1.frame.maxY }
            : wants2x ? NSScreen.screens.filter { $0.backingScaleFactor == 2 }.min { $0.frame.minY < $1.frame.minY } : NSScreen.main
        if (wants1x || wants2x) && screen == nil { throw XCTSkip("没有请求倍率的真实屏幕，不能用缩图代替") }
        let window = KeyWindow(contentRect: NSRect(x: -8000, y: -8000, width: size.width, height: size.height),
                               styleMask: MainWindowController.styleMask, backing: .buffered, defer: false, screen: screen)
        window.appearance = appearance
        let trafficLights = MainWindowController.install(host, in: window)
        if wants1x, let screen {
            // 保留 1pt 在指定屏顶部（菜单栏下，窗口本身在屏外），否则全离屏会回落到 Retina backing。
            window.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.maxY - 1))
        } else if wants2x, let screen {
            window.setFrameOrigin(NSPoint(x: screen.frame.midX - size.width / 2, y: screen.frame.minY - size.height + 1))
        } else {
            window.setFrameOrigin(NSPoint(x: -8000, y: -8000))
        }
        NSApplication.shared.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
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
        defer { window.orderOut(nil) }
        withExtendedLifetime(trafficLights) {}
        if let image = Self.composited(window) {
            return try XCTUnwrap(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
        }
        let frameView = try XCTUnwrap(host.superview)  // 回退：整窗 frame view（无背景模糊）
        frameView.layoutSubtreeIfNeeded()

        let scale: CGFloat = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_SCALE"] == "1" ? 1 : 2
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale),
                                                 pixelsHigh: Int(size.height * scale), bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = size
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        return try XCTUnwrap(rep.representation(using: .png, properties: [:]))
    }

    /// 窗口服务器合成的窗口图（2x、不含阴影）。CGWindowListCreateImage 在 macOS 15 SDK 标为不可用（建议 ScreenCaptureKit，
    /// 但那要录屏权限）；取本进程自己的窗口仍可用且无需权限，故经 dlsym 调用。取不到返回 nil
    private static func composited(_ window: NSWindow) -> CGImage? {
        typealias CreateImage = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage") else { return nil }
        let createImage = unsafeBitCast(symbol, to: CreateImage.self)
        let includingWindow: UInt32 = 1 << 3  // kCGWindowListOptionIncludingWindow
        let resolution: UInt32 = ProcessInfo.processInfo.environment["WINDUCTOR_MAINWINDOW_RENDER_SCALE"] == "1" ? 1 << 4 : 1 << 3
        let options: UInt32 = 1 << 0 | resolution  // boundsIgnoreFraming + nominal/best resolution
        return createImage(.null, includingWindow, UInt32(window.windowNumber), options)?.takeRetainedValue()
    }

    /// 视图树里的滚动视图（最宽的是内容区页面，侧栏分组的较窄）
    private static func scrollViews(in view: NSView) -> [NSScrollView] {
        (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap { scrollViews(in: $0) }
    }
}
