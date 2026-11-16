import Localization
import AppKit
import Core
import SwiftUI

// Topology page (ui-refactor §5.4), following Prototypes/UIRefactor layout. Render model state and dispatch
// model actions; state owns text/availability, DisplayArrangementLayout owns geometry and PresetDetailView
// owns details. The heading shows alias/default name and rename action. A 150pt diagram shows display
// names/resolutions with smaller fonts for small tiles; disconnected tiles use 60% opacity. Preset blocks
// follow, with a current-topology save action and Auto Restore explanation.

struct TopologyPage: View {
    @ObservedObject var model: PresetManagerModel

    var body: some View {
        if let selected = model.state.selected {
            PageScroll {
                TopologyTitle(selected: selected, onEditAlias: model.editAlias,
                              canDelete: model.selectedTopologyRecord != nil, onDelete: model.deleteTopology)
                ArrangementDiagram(state: model.state, displays: selected.displays, isDimmed: !selected.isCurrent,
                                   onSelect: model.selectDisplay)
                    .padding(.top, 16)
                SectionDivider()
                SectionHeader(title: model.localization.text("presets", table: "Presets")) {
                    if selected.showsSavePreset {
                        Button(model.localization.text("save.action", table: "Presets"), action: model.savePreset)
                            .contentButtonStyle()
                            .disabled(!selected.canSavePreset)
                    }
                }
                if let emptyText = selected.emptyPresetsText {
                    Caption(text: emptyText).padding(.vertical, 14)
                }
                ForEach(Array(selected.rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Divider() }
                    PresetBlock(model: model, row: row)
                }
                Divider()
                Caption(text: SelectedTopologyState.autoRestoreNote(localization: model.localization)).padding(.top, 12)
            }
        } else {
            Caption(text: PresetManagerState.noTopologyText(localization: model.localization))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .safeAreaInset(edge: .top, spacing: 0) { MainWindowHeader() }
        }
    }
}

// MARK: Title

private struct TopologyTitle: View {
    let selected: SelectedTopologyState
    let onEditAlias: () -> Void
    let canDelete: Bool
    let onDelete: () -> Void
    @State private var isDeleteHovered = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center, spacing: 6) {
                SectionTitle(text: selected.title)
                Button(action: onEditAlias) {
                    Image(systemName: "pencil").font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
                }
                .buttonStyle(.borderless)
                .disabled(!selected.canEditAlias)
                .help(selected.editAliasHelp)
                Spacer(minLength: 8)
                if canDelete {
                    Button(action: onDelete) {
                        Image(systemName: "trash")
                            .foregroundStyle(isDeleteHovered ? Color.red : Color.secondary)
                    }
                    .buttonStyle(.borderless)
                    .onHover { isDeleteHovered = $0 }
                    .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: isDeleteHovered)
                    .help(selected.localization.text("deleteArrangement.help", table: "Presets"))
                    .accessibilityLabel(selected.localization.text("deleteArrangement", table: "Presets"))
                }
            }
            Caption(text: selected.subtitle)
        }
    }
}

// MARK: Arrangement diagram

struct ArrangementDiagram: View {
    /// Selected display and hover explanations from PresetManagerState.
    let state: PresetManagerState
    let displays: [TopologyDisplayInfo]
    let isDimmed: Bool
    let onSelect: (String?) -> Void

    /// Gap between adjacent displays; inset each tile by half.
    private let gap: CGFloat = 6

    var body: some View {
        GeometryReader { proxy in
            let arranged = DisplayArrangementLayout.layout(displays, in: proxy.size, padding: 16, localization: state.localization)
            ZStack(alignment: .topLeading) {
                ForEach(arranged) { display in
                    let rect = display.rect.insetBy(dx: gap / 2, dy: gap / 2)
                    let isSelected = display.uuid == state.selectedDisplayUUID
                    Button { onSelect(display.uuid) } label: {
                        ScreenTile(display: display, isCompact: rect.height < 70, isSelected: isSelected,
                                   isDimmed: isDimmed)
                            .frame(width: rect.width, height: rect.height)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(state.localization.format("display.accessibility", table: "Presets", display.name, display.resolutionText))
                    .accessibilityIdentifier(display.uuid)
                    .help(state.displayTileHelp(uuid: display.uuid))
                    // position expands the outer layout frame to the canvas; constrain hit testing to the tile first.
                    .position(x: rect.midX, y: rect.midY)
                }
            }
        }
        .frame(height: 150)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.03)))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.06)))
    }
}

/// Display tile: control background, secondary 1pt border (2pt accent when selected), 6pt menu strip,
/// centered built-in notch, no gradients.
private struct ScreenTile: View {
    let display: ArrangedDisplay
    let isCompact: Bool
    let isSelected: Bool
    let isDimmed: Bool

    private let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)

    var body: some View {
        ZStack(alignment: .top) {
            shape.fill(Color(nsColor: .controlBackgroundColor))
            Rectangle().fill(Color.primary.opacity(0.06)).frame(height: 6)
            if display.isBuiltin {
                UnevenRoundedRectangle(bottomLeadingRadius: 2.5, bottomTrailingRadius: 2.5)
                    .fill(Color.primary.opacity(0.55)).frame(width: 18, height: 4)
            }
            VStack(spacing: 2) {
                Text(display.name).font(.system(size: isCompact ? 10 : 11, weight: .medium))
                    .lineLimit(2).minimumScaleFactor(0.8).multilineTextAlignment(.center)
                Text(display.resolutionText).font(.system(size: isCompact ? 9 : 10))
                    // Portrait tiles wrap grouped dimensions instead of clipping or shrinking below readable size.
                    .monospacedDigit().foregroundStyle(.secondary).lineLimit(2)
                    .multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 6).padding(.top, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .clipShape(shape)
        .overlay(shape.strokeBorder(isSelected ? Color.accentColor : Color.primary.opacity(0.2),
                                    lineWidth: isSelected ? 2 : 1))
        .shadow(color: .black.opacity(0.07), radius: 3, y: 1)
        .opacity(isDimmed ? 0.6 : 1)
    }
}

// MARK: Preset block

private struct PresetBlock: View {
    @ObservedObject var model: PresetManagerModel
    let row: PresetRowState

    private var isExpanded: Bool { model.state.isDetailExpanded(presetID: row.id) }
    private var menuItems: [PresetRowMenuItem] {
        row.menuItems.map { item in
            if case let .action(.overwrite, title, enabled) = item {
                return .action(.overwrite, title: title, isEnabled: enabled && !model.hasChanges(presetID: row.id))
            }
            return item
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 16) {
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        FieldLabel(text: row.name)
                        if row.isLastRestored { CapsuleTag(text: model.localization.text("restored", table: "Presets")) }
                    }
                    Caption(text: row.summaryText)
                }
                Spacer(minLength: 16)
                HStack(spacing: 6) {
                    Text(model.localization.text("auto", table: "Presets")).font(.system(size: 12))
                    Toggle(model.localization.text("auto", table: "Presets"), isOn: Binding(get: { row.isAuto },
                                                 set: { model.setAuto($0, presetID: row.id) }))
                        .toggleStyle(.checkbox)
                        .labelsHidden()
                }
                .help(model.localization.text("auto.help", table: "Presets"))
                HStack(spacing: 8) {
                    if model.hasChanges(presetID: row.id) {
                        Button(model.localization.text("discard", table: "Presets")) { model.discardChanges(presetID: row.id) }
                            .contentButtonStyle()
                        Button(model.localization.text("saveChanges", table: "Presets")) { model.saveChanges(presetID: row.id) }
                            .contentButtonStyle()
                    } else {
                        Button(model.localization.text("restore", table: "Presets")) { model.restore(presetID: row.id) }
                            .contentButtonStyle()
                            .disabled(!row.canRestore)
                    }
                    MoreMenuButton(items: menuItems, localization: model.localization) { model.perform($0, presetID: row.id) }
                }
            }
            ForEach(row.spaceShortageTexts, id: \.self) { text in
                Label(text, systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 11)).foregroundStyle(.orange)
            }
            Button { model.toggleExpanded(presetID: row.id) } label: {
                HStack(spacing: 3) {
                    Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    Text(model.state.detailToggleTitle(presetID: row.id))
                }
                .font(.system(size: 12)).foregroundStyle(Color.accentColor)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if isExpanded, let detail = model.detail(presetID: row.id) {
                PresetDetailView(detail: detail, model: model, presetID: row.id).padding(.top, 4)
            }
        }
        .padding(.vertical, 14)
    }
}

/// Last Restored tag: secondary 10pt semibold text with a 12% matching background.
private struct CapsuleTag: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 10, weight: .semibold))
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(Color.secondary.opacity(0.12)))
            .foregroundStyle(.secondary)
    }
}

/// More button matches the adjacent Restore button height/style. Open a native NSMenu at the pointer, using
/// row-derived items and availability.
private struct MoreMenuButton: View {
    let items: [PresetRowMenuItem]
    var localization: Localization = L10n.current
    let onSelect: (PresetRowAction) -> Void

    var body: some View {
        Button(action: popUp) {
            // The symbol's optical frame needs half a point less descent than the shared text baseline.
            Image(systemName: "ellipsis").frame(width: 16, height: 16).offset(y: -0.5)
        }
        .contentButtonStyle()
        .help(localization.text("more", table: "Presets"))
    }

    private func popUp() {
        let menu = NSMenu()
        menu.autoenablesItems = false
        for item in items {
            switch item {
            case .separator:
                menu.addItem(.separator())
            case let .action(action, title, isEnabled):
                let carrier = ActionCarrier { onSelect(action) }
                let menuItem = NSMenuItem(title: title, action: #selector(ActionCarrier.fire), keyEquivalent: "")
                menuItem.target = carrier
                menuItem.representedObject = carrier  // NSMenuItem.target is weak; retain the carrier through representedObject.
                menuItem.isEnabled = isEnabled
                menu.addItem(menuItem)
            }
        }
        guard let event = NSApp.currentEvent, let view = event.window?.contentView else { return }
        menu.popUp(positioning: nil, at: view.convert(event.locationInWindow, from: nil), in: view)
    }
}
