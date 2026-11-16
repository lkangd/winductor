import Core
import SwiftUI

// PresetDetailView.swift — 预设块展开详情（display-presets 票 08；ui-refactor 票 04 按 spec §5.4 改为等高卡片，数值取原型
// Prototypes/UIRefactor MainWindow.swift PresetBlock.detail）。渲染 PresetManagerModel 的详情与拖动占位，
// 持有临时拖动会话并安装原生拖放视图；预览推导和草稿提交由模型负责
// （推导与行内短文案见 Core/PresetDetail：屏 → Space → 应用，随排列图点屏筛选）。
//   每块屏一张卡片横排、等高；卡片头 = 屏图标（内置屏笔记本、其余显示器）+ 屏名；
//   内部按 Space 分组（「桌面 N」/「全屏」小标题），每个应用一行：真实应用图标 16pt + 名称 +「×N」（N>1）+「N 个最小化」；
//   无应用的用户桌面显示「空桌面」。Space 不足提示挂在预设块上（PresetRowState.spaceShortageTexts），不在此重复。

struct PresetDetailView: View {
    let detail: PresetDetail
    let model: PresetManagerModel
    let presetID: String
    @StateObject private var dragSession: PresetDragSession
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    init(detail: PresetDetail, model: PresetManagerModel, presetID: String,
         dragSession: PresetDragSession = PresetDragSession()) {
        self.detail = detail
        self.model = model
        self.presetID = presetID
        _dragSession = StateObject(wrappedValue: dragSession)
    }

    private var motion: Animation? { reduceMotion ? nil : .spring(response: 0.28, dampingFraction: 0.86) }

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            ForEach(detail.displays, id: \.uuid) { display in
                DisplayCard(display: display, model: model, presetID: presetID, dragSession: dragSession, motion: motion)
            }
        }
        .fixedSize(horizontal: false, vertical: true)  // 卡片等高：取最高一张
        .animation(motion, value: detail)
        .animation(motion, value: dragSession.target)
        .animation(motion, value: dragSession.item)
        .onDisappear { dragSession.end() }
    }
}

private struct PresetDropRegionsKey: PreferenceKey {
    static var defaultValue: [PresetDropRegion] = []
    static func reduce(value: inout [PresetDropRegion], nextValue: () -> [PresetDropRegion]) {
        value += nextValue()
    }
}

private struct DisplayCard: View {
    let display: PresetDetailDisplay
    let model: PresetManagerModel
    let presetID: String
    @ObservedObject var dragSession: PresetDragSession
    let motion: Animation?
    @State private var dropRegions: [PresetDropRegion] = []
    @Environment(\.isEnabled) private var isEnabled
    private var coordinateSpace: String { "preset-display-\(presetID)-\(display.uuid)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: display.isBuiltin ? "laptopcomputer" : "display")
                    .font(.system(size: 11)).foregroundStyle(.secondary).frame(width: 16)
                Text(display.name).font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                    .help(display.name)
            }
            ForEach(display.spaces, id: \.index) { space in
                SpaceGroup(space: space, displayUUID: display.uuid, model: model, presetID: presetID,
                           dragSession: dragSession, motion: motion)
                    .background(GeometryReader { geometry in
                        Color.clear.preference(key: PresetDropRegionsKey.self, value: [
                            PresetDropRegion(target: .init(displayUUID: display.uuid, spaceIndex: space.index),
                                             frame: geometry.frame(in: .named(coordinateSpace)),
                                             isFullscreen: space.isFullscreen),
                        ])
                    })
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.035)))
        .coordinateSpace(name: coordinateSpace)
        .onPreferenceChange(PresetDropRegionsKey.self) { dropRegions = $0 }
        .overlay {
            // HeaderBackdrop 的只读页面副本也会构造详情。allowsHitTesting(false) 无法取消
            // AppKit 的拖放注册，因此禁用环境下根本不创建原生交互视图。
            if isEnabled {
                PresetDisplayDropTarget(session: dragSession, displayUUID: display.uuid, regions: dropRegions,
                                        model: model, presetID: presetID, animation: motion)
                    .accessibilityHidden(true)
            }
        }
    }
}

private struct SpaceGroup: View {
    @Environment(\.isEnabled) private var isEnabled
    let space: PresetDetailSpace
    let displayUUID: String
    let model: PresetManagerModel
    let presetID: String
    @ObservedObject var dragSession: PresetDragSession
    let motion: Animation?

    private var target: PresetDragSession.Target { .init(displayUUID: displayUUID, spaceIndex: space.index) }
    private var isTargeted: Bool { dragSession.target == target }

    private func isSource(_ app: PresetDetailApp) -> Bool {
        dragSession.item?.displayUUID == displayUUID && dragSession.item?.spaceIndex == space.index
            && dragSession.item?.bundleID == app.bundleID
    }

    private var apps: [PresetDetailApp] {
        guard isTargeted,
              let projected = dragSession.preview?.displays.first(where: { $0.uuid == displayUUID })?
                .spaces.first(where: { $0.index == space.index }) else { return space.apps }
        return projected.apps
    }

    private func isPlaceholder(_ app: PresetDetailApp) -> Bool {
        isTargeted && dragSession.item?.bundleID == app.bundleID
    }

    private func isLifted(_ app: PresetDetailApp) -> Bool { isSource(app) && !isTargeted }

    private var isEmpty: Bool { apps.allSatisfy(isLifted) && !space.isFullscreen }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(space.title).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
                .padding(.bottom, 4)
            ForEach(apps, id: \.bundleID) { app in
                AppLine(app: app)
                    .frame(height: 22)
                    .opacity(isPlaceholder(app) ? 0.5 : 1)
                    .background(RoundedRectangle(cornerRadius: 4)
                        .fill(Color.accentColor.opacity(isPlaceholder(app) ? 0.10 : 0)))
                    .overlay {
                        if isPlaceholder(app) {
                            RoundedRectangle(cornerRadius: 4)
                                .strokeBorder(Color.accentColor.opacity(0.5),
                                              style: StrokeStyle(lineWidth: 1, dash: [3, 2]))
                        }
                    }
                    .overlay {
                        // 返回源桌面显示占位时，仍保留原生拖动源直到会话结束。
                        if isEnabled, !space.isFullscreen, !isPlaceholder(app) || isSource(app),
                           let key = model.state.selectedKey {
                            PresetAppDragSource(
                                item: PresetAppDrag(sessionID: model.dragSessionID, topologyKey: key,
                                                    presetID: presetID, displayUUID: displayUUID,
                                                    spaceIndex: space.index, bundleID: app.bundleID),
                                app: app, session: dragSession, animation: motion)
                                .accessibilityHidden(true)
                        }
                    }
                    // 保留源 NSView 直到原生会话结束，但把它占用的布局高度动画收至零。
                    // 周围行沿真实布局移动；目标占位使用最终布局的顺序和窗口数。
                    .frame(height: isLifted(app) ? 0 : 22, alignment: .top)
                    .opacity(isLifted(app) ? 0 : 1)
                    .clipped()
                    .accessibilityHidden(isLifted(app))
                    .transition(.opacity)
            }
            if isEmpty {
                Text("空桌面").font(.system(size: 12)).foregroundStyle(.tertiary).frame(height: 22)
                    .transition(.opacity)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(Color.accentColor.opacity(isTargeted ? 0.06 : 0)))
        .contentShape(Rectangle())
        .help(space.isFullscreen ? "全屏 Space 暂不支持拖放" : "拖动应用到同一屏幕的其他桌面")
    }
}

private struct AppLine: View {
    let app: PresetDetailApp

    var body: some View {
        HStack(spacing: 6) {
            Image(nsImage: ApplicationIcons.icon(bundleID: app.bundleID))
                .resizable().interpolation(.high).frame(width: 16, height: 16)
            Text(app.name).font(.system(size: 12)).lineLimit(1)
            if let countText = app.windowCountText {
                Text(countText).font(.system(size: 11)).monospacedDigit().foregroundStyle(.secondary)
            }
            if let minimizedText = app.minimizedText {
                Text(minimizedText).font(.system(size: 11)).foregroundStyle(.tertiary).lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, minHeight: 18, alignment: .leading)
        .contentShape(Rectangle())
        .help(app.text)
    }
}
