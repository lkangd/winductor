import Localization
import AppKit
import SwiftUI

// Shared Main Window layout constants and components (ui-refactor 03, spec §5.2/§5.3).
// Values follow Prototypes/UIRefactor Style.swift and are shared by topology and permission pages.
// A fixed 50pt glass header overlays scrolling content; content starts 24pt below it with 32pt horizontal insets.
// Section titles use 22pt bold, fields 13pt semibold, captions 12pt secondary, and dividers 20pt vertical insets.
// Settings controls share a row with 24pt spacing; captions follow below. Content buttons share bordered styling and control size.

enum MainWindowMetrics {
    static let contentInset: CGFloat = 32
    /// First section's gap below the header; previously 40pt below the window top without a header.
    static let contentTop: CGFloat = 24
    /// Fixed header height; traffic-light and title centers align at half this value.
    static let headerHeight: CGFloat = 50
    static let sidebarWidth: CGFloat = 150
    /// Sidebar row inset also sets the leading edge of the close button.
    static let sidebarRowInset: CGFloat = 10
    static let sidebarRowHeight: CGFloat = 36
}

// MARK: - Environment

extension EnvironmentValues {
    /// Whether this window is key; inactive sidebar icons and labels use secondary color.
    var isMainWindowKey: Bool { Self.isMainWindowKey(controlActiveState) }

    /// Only .key counts as foreground (spec §5.2); .active while a permission window or alert is key
    /// still renders this window as inactive.
    static func isMainWindowKey(_ state: ControlActiveState) -> Bool { state == .key }
}

// MARK: - Content layout

/// Shared header/content background: white in light appearance, system window background in dark.
struct MainContentBackground: View {
    static let color = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? .windowBackgroundColor : .white
    }

    var body: some View { Color(nsColor: Self.color) }
}

/// Shared 1pt border at 8% primary opacity; overlays without occupying layout space.
struct MainWindowSeparator: View {
    static let thickness: CGFloat = 1
    let axis: Axis

    var body: some View {
        Rectangle().fill(Color.primary.opacity(0.08))
            .frame(width: axis == .vertical ? Self.thickness : nil,
                   height: axis == .horizontal ? Self.thickness : nil)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Fixed content header (ui-refactor 10): 50pt high with a vertically centered, leading-aligned 15pt bold app name.
/// PageScroll installs it with safeAreaInset; subtle glass has no extra background and borders match the left edge.
/// A read-only blurred page copy tracks scrolling beneath the header.
struct MainWindowHeader: View {
    var body: some View {
        Text("Winductor").font(.system(size: 15, weight: .bold))
            .padding(.horizontal, MainWindowMetrics.contentInset)
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: MainWindowMetrics.headerHeight)
            .overlay(alignment: .bottom) {
                // The root draws the full-height left border; inset the horizontal line 1pt to avoid double opacity at the corner.
                MainWindowSeparator(axis: .horizontal).padding(.leading, MainWindowSeparator.thickness)
            }
    }
}

/// Gaussian backdrop without automatic edge highlights; the prior 10%–90% transition measured 43.5pt (sigma≈17pt).
/// Blur a read-only page copy at half that radius; avoid private backdrop APIs or reducing the entire layer's alpha.
struct HeaderBackdrop<Content: View>: View {
    static var gaussianRadius: CGFloat { 8.5 }
    @ViewBuilder var content: () -> Content
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    var body: some View {
        Group {
            if reduceTransparency {
                MainContentBackground()
            } else {
                content()
                    .clipped()
                    .compositingGroup()
                    .blur(radius: Self.gaussianRadius, opaque: true)
                    .clipped()
            }
        }
        .allowsHitTesting(false)
        .disabled(true)
        .accessibilityHidden(true)
    }
}

/// Scrollable page: 32pt horizontal/bottom inset and 24pt below the header, leading aligned.
struct PageScroll<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @State private var scrollOffset: CGFloat = -MainWindowMetrics.headerHeight

    private var page: some View {
        VStack(alignment: .leading, spacing: 0) { content() }
            .padding(.horizontal, MainWindowMetrics.contentInset)
            .padding(.top, MainWindowMetrics.contentTop)
            .padding(.bottom, 32)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        ScrollView { page }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { _, offset in
                scrollOffset = offset
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                MainWindowHeader()
                    .background {
                        GeometryReader { proxy in
                            HeaderBackdrop {
                                ZStack(alignment: .topLeading) {
                                    MainContentBackground()
                                    // Read-only page copy matches ScrollView width and offset; excluded from hit testing and accessibility.
                                    // Preserve ideal vertical size so the 50pt clip does not compress page layout.
                                    page.fixedSize(horizontal: false, vertical: true)
                                        .offset(y: -scrollOffset)
                                }
                                .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
                            }
                        }
                    }
            }
    }
}

/// 22pt bold section title.
struct SectionTitle: View {
    let text: String

    var body: some View { Text(text).font(.system(size: 22, weight: .bold)) }
}

/// Section heading with an optional vertically centered trailing control.
struct SectionHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    var body: some View {
        HStack(alignment: .center) {
            SectionTitle(text: title)
            Spacer()
            trailing()
        }
        .padding(.bottom, 8)
    }
}

extension SectionHeader where Trailing == EmptyView {
    init(title: String) { self.init(title: title) { EmptyView() } }
}

/// Divider with 20pt spacing above and below.
struct SectionDivider: View {
    var body: some View { Divider().padding(.vertical, 20) }
}

/// 13pt semibold field label.
struct FieldLabel: View {
    let text: String

    var body: some View { Text(text).font(.system(size: 13, weight: .semibold)) }
}

/// Wrapping 12pt secondary caption.
struct Caption: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 12)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

/// Swish-style settings row: controls 24pt apart, caption below.
struct SettingRow<Controls: View>: View {
    let caption: String
    @ViewBuilder var controls: () -> Controls

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            // Long system-language permission labels need a vertical fallback at the minimum window width.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 24) { controls() }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: 12) { controls() }
            }
            .frame(minHeight: 22, alignment: .leading)
            Caption(text: caption)
        }
        .padding(.vertical, 8)
    }
}

/// 7pt status dot.
struct StatusDot: View {
    let color: Color

    var body: some View { Circle().fill(color).frame(width: 7, height: 7) }
}

/// Legacy native button bezels and label frames differ by 1pt; adjust only label drawing, preserving native interaction.
private struct ContentButtonStyle: PrimitiveButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role, action: configuration.trigger) {
            configuration.label.offset(y: 1)
        }
        .buttonStyle(.bordered)
    }
}

/// Consistent bordered content buttons with one control size.
extension View {
    func contentButtonStyle() -> some View {
        buttonStyle(ContentButtonStyle()).controlSize(.regular).font(.system(size: 13))
    }
}

// MARK: - Sidebar

/// Opaque sidebar background: #ecedee light, #2b2b2e dark.
struct SidebarBackground: View {
    static let color = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            ? NSColor(srgbRed: 0x2B / 255.0, green: 0x2B / 255.0, blue: 0x2E / 255.0, alpha: 1)
            : NSColor(srgbRed: 0xEC / 255.0, green: 0xED / 255.0, blue: 0xEE / 255.0, alpha: 1)
    }

    var body: some View { Color(nsColor: Self.color) }
}

/// 11pt semibold secondary sidebar group label.
struct SidebarGroupLabel: View {
    let text: String

    var body: some View {
        Text(text).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, 10).padding(.top, 12).padding(.bottom, 2)
    }
}

/// Sidebar row: 16×16 monochrome icon, 13pt text, 36pt height, 10pt horizontal inset, 8pt corner radius.
/// Key selection uses accent fill and white semibold text; inactive rows use secondary color and 7% primary selection fill.
struct SidebarRowView: View {
    let row: SidebarRow
    let isSelected: Bool
    let action: () -> Void
    @Environment(\.isMainWindowKey) private var isKey

    var body: some View {
        let onAccent = isSelected && isKey
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: row.symbolName).resizable().scaledToFit()
                    .frame(width: 16, height: 16)
                    .foregroundStyle(onAccent ? Color.white : isKey ? Color.accentColor : Color.secondary)
                Text(row.title).font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                    .lineLimit(1).truncationMode(.tail)
                    .foregroundStyle(onAccent ? Color.white : isKey ? Color.primary : Color.secondary)
                Spacer(minLength: 2)
                if row.showsStatusDot { StatusDot(color: .yellow) }
            }
            .padding(.horizontal, 10)
            .frame(height: MainWindowMetrics.sidebarRowHeight)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(!isSelected ? Color.clear : isKey ? Color.accentColor : Color.primary.opacity(0.07)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(row.title)
    }
}

/// Sidebar Quit action: secondary normally, red icon and text on hover.
struct SidebarQuitButton: View {
    var localization: Localization = L10n.current
    @State private var isHovering = false

    var body: some View {
        Button { NSApplication.shared.terminate(nil) } label: {
            HStack(spacing: 8) {
                Image(systemName: "power").resizable().scaledToFit().frame(width: 14, height: 14)
                Text(localization.text("sidebar.quit", table: "Shell")).font(.system(size: 13))
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 11)
            .frame(height: 30)
            .foregroundStyle(isHovering ? Color.red : Color.secondary)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovering = $0 }
        .help(localization.text("menu.quit", table: "Shell"))
    }
}
