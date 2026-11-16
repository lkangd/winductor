import AppKit
import SwiftUI

// SwiftUI permission guide (ui-refactor 05, spec §6), based on the PermissionWindow prototype.
// Thin view: render model state and route button actions; PermissionGuideState derives presentation.
// Header, group, and footer share a leading edge. Rows have 14pt insets and aligned 28pt icon columns.
// Separators begin at the text column: 14 + 28 + 12pt.
// Content extends into the transparent title bar; PermissionGuideWindow removes host safe-area insets.
// Equal edgeSpace above and below balances the layout and clears traffic lights (23pt from the top on macOS 27).

/// PermissionGuideWindow updates the view model; buttons route through press methods.
/// Hidden buttons are inert; tests and the view share these entry points.
final class PermissionGuideModel: ObservableObject {
    @Published var state: PermissionGuideState
    private let openSettings: (PermissionMonitor.Kind) -> Void
    private let relaunch: () -> Void

    init(state: PermissionGuideState, openSettings: @escaping (PermissionMonitor.Kind) -> Void,
         relaunch: @escaping () -> Void) {
        self.state = state
        self.openSettings = openSettings
        self.relaunch = relaunch
    }

    /// Open System Settings for the row.
    func pressOpenSettings(_ kind: PermissionMonitor.Kind) {
        guard state.rows.contains(where: { $0.kind == kind && $0.showsOpenSettingsButton }) else { return }
        openSettings(kind)
    }

    /// Restart Now footer action.
    func pressRestart() {
        guard state.footer.showsRestartButton else { return }
        relaunch()
    }
}

enum PermissionGuideMetrics {
    static let width: CGFloat = 580
    static let inset: CGFloat = 24
    static let rowInset: CGFloat = 14
    static let iconTile: CGFloat = 28
    static let iconTileRadius: CGFloat = 7
    static let columnSpacing: CGFloat = 12
    static let trailingColumn: CGFloat = 160
    static let headerIcon: CGFloat = 64
    static let groupRadius: CGFloat = 10
    /// Equal top/bottom spacing matches the macOS 27 transparent title bar, keeping the header below traffic lights.
    static let edgeSpace: CGFloat = 32
}

struct PermissionGuideView: View {
    @ObservedObject var model: PermissionGuideModel

    /// Header uses only the transparent subject, with no plate, outline, or rounded clipping; omit missing assets.
    static let headerIcon = BrandAssets.appIconSubject()
    private static let headerIconCenter = headerIcon.map {
        PermissionHeaderAlignment.iconCenter($0, side: PermissionGuideMetrics.headerIcon)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            header
            list.padding(.top, 20)
            footer.padding(.top, 16)
        }
        .padding(.horizontal, PermissionGuideMetrics.inset)
        .padding(.vertical, PermissionGuideMetrics.edgeSpace)
        .frame(width: PermissionGuideMetrics.width)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private var header: some View {
        HStack(alignment: PermissionHeaderAlignment.vertical, spacing: 14) {
            if let icon = Self.headerIcon {
                Image(nsImage: icon).resizable().interpolation(.high).scaledToFit()
                    .frame(width: PermissionGuideMetrics.headerIcon, height: PermissionGuideMetrics.headerIcon)
                    .alignmentGuide(PermissionHeaderAlignment.vertical) { dimensions in
                        Self.headerIconCenter ?? dimensions[VerticalAlignment.center]
                    }
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(model.state.title).font(.system(size: 20, weight: .bold))
                GuideCaption(text: model.state.subtitle)
            }
            .alignmentGuide(PermissionHeaderAlignment.vertical) { dimensions in
                PermissionHeaderAlignment.textCenter(
                    firstBaseline: dimensions[.firstTextBaseline], lastBaseline: dimensions[.lastTextBaseline],
                    title: model.state.title, subtitle: model.state.subtitle)
            }
        }
    }

    private var list: some View {
        let shape = RoundedRectangle(cornerRadius: PermissionGuideMetrics.groupRadius, style: .continuous)
        return VStack(spacing: 0) {
            ForEach(Array(model.state.rows.enumerated()), id: \.element.kind) { index, row in
                if index > 0 {
                    Divider().padding(.leading, PermissionGuideMetrics.rowInset + PermissionGuideMetrics.iconTile
                        + PermissionGuideMetrics.columnSpacing)
                }
                PermissionGuideRowView(row: row) { model.pressOpenSettings(row.kind) }
            }
        }
        .background(shape.fill(Color.primary.opacity(0.035)))
        .overlay(shape.strokeBorder(Color.primary.opacity(0.07)))
    }

    private var footer: some View {
        let footer = model.state.footer
        return HStack(alignment: .center, spacing: PermissionGuideMetrics.columnSpacing) {
            Group {
                if footer.isReady {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 18)).foregroundStyle(.green)
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .frame(width: PermissionGuideMetrics.iconTile)
            VStack(alignment: .leading, spacing: 2) {
                if let title = model.state.footerTitle {
                    Text(title).font(.system(size: 13, weight: .semibold))
                }
                GuideCaption(text: model.state.footerCaption)
            }
            Spacer(minLength: PermissionGuideMetrics.columnSpacing)
            if footer.showsRestartButton {
                Button(model.state.restartButtonTitle) { model.pressRestart() }
                    .buttonStyle(.borderedProminent).fixedSize()
            }
        }
        .padding(.horizontal, PermissionGuideMetrics.rowInset)
    }
}

/// Permission row: colored icon, name/detail/path, and a fixed-width trailing button or granted indicator.
private struct PermissionGuideRowView: View {
    let row: PermissionGuideState.Row
    let onOpenSettings: () -> Void

    private var tint: Color {
        switch row.kind {
        case .accessibility: .blue
        case .screenCapture: .red
        }
    }

    var body: some View {
        HStack(alignment: .center, spacing: PermissionGuideMetrics.columnSpacing) {
            RoundedRectangle(cornerRadius: PermissionGuideMetrics.iconTileRadius, style: .continuous)
                .fill(tint.gradient)
                .frame(width: PermissionGuideMetrics.iconTile, height: PermissionGuideMetrics.iconTile)
                .overlay(Image(systemName: row.symbolName).font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(.white))
            VStack(alignment: .leading, spacing: 3) {
                Text(row.name).font(.system(size: 13, weight: .semibold))
                    .fixedSize(horizontal: false, vertical: true)
                GuideCaption(text: row.detail)
                if let path = row.settingsPath {
                    Text(path).font(.system(size: 11)).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: PermissionGuideMetrics.columnSpacing)
            Group {
                if row.showsOpenSettingsButton {
                    Button(row.settingsButtonTitle, action: onOpenSettings)
                } else {
                    Label(row.grantedText, systemImage: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .medium)).foregroundStyle(.green)
                }
            }
            .frame(width: PermissionGuideMetrics.trailingColumn, alignment: .trailing)
        }
        .padding(.horizontal, PermissionGuideMetrics.rowInset)
        .padding(.vertical, 12)
    }
}

/// Wrapping 12pt secondary explanatory text.
private struct GuideCaption: View {
    let text: String
    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}
