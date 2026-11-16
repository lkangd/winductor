import Localization
import Core
import SwiftUI

// Expanded preset details (display-presets 08; ui-refactor §5.4), following Prototypes/UIRefactor's
// equal-height display cards. Render model-derived details and drag placeholders; the model owns preview
// computation and draft commits. Each display card contains a built-in/external icon, display name, Space
// headings and app rows with real 16pt icons, names and counts. Empty user desktops show a placeholder.
// Missing-Space warnings remain on the preset row.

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
        .fixedSize(horizontal: false, vertical: true)  // Equalize card heights to the tallest card.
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
            // HeaderBackdrop also constructs a read-only copy. allowsHitTesting(false) does not
            // unregister AppKit drag targets, so omit native interaction views entirely when
            // disabled.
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
                        // Keep the native drag source alive until the session ends,
                        // including while showing a placeholder on its original
                        // desktop.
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
                    // Keep the source NSView alive until native dragging ends, animating
                    // its layout height to zero. Neighbors follow actual layout; the
                    // target placeholder uses final ordering and counts.
                    .frame(height: isLifted(app) ? 0 : 22, alignment: .top)
                    .opacity(isLifted(app) ? 0 : 1)
                    .clipped()
                    .accessibilityHidden(isLifted(app))
                    .transition(.opacity)
            }
            if isEmpty {
                Text(model.localization.text("empty.desktop", table: "Presets")).font(.system(size: 12)).foregroundStyle(.tertiary).frame(height: 22)
                    .transition(.opacity)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 6)
            .fill(Color.accentColor.opacity(isTargeted ? 0.06 : 0)))
        .contentShape(Rectangle())
        .help(space.isFullscreen ? model.localization.text("drag.fullscreen", table: "Presets") : model.localization.text("drag.help", table: "Presets"))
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
