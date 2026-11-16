import Localization
import SwiftUI

// Thin main-window root (ui-refactor §5.1/§5.2): render MainWindowModel state and invoke model actions. A
// full-height 150pt sidebar contains traffic lights, scrollable groups and a fixed Quit button. The
// content's left separator shares header styling. Pages scroll beneath a fixed glass MainWindowHeader and
// switch between Topology, General and About.

struct MainWindowView: View {
    @ObservedObject var model: MainWindowModel

    var body: some View {
        HStack(spacing: 0) {
            MainSidebar(model: model)
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(MainContentBackground())
                .overlay(alignment: .leading) { MainWindowSeparator(axis: .vertical) }
        }
        .ignoresSafeArea()  // Full-height sidebar with floating traffic lights.
        .frame(minWidth: MainWindowController.minimumSize.width, minHeight: MainWindowController.minimumSize.height)
    }

    @ViewBuilder private var content: some View {
        switch model.state.selection {
        case .topology:
            TopologyPage(model: model.presets)
        case .general:
            GeneralPage(model: model, localization: model.localization)
        case .about:
            AboutPage(model: model, localization: model.localization)
        }
    }
}

/// Sidebar: header-height traffic-light area, scrollable groups, then Quit. TrafficLightPositioner centers
/// window controls vertically.
private struct MainSidebar: View {
    @ObservedObject var model: MainWindowModel

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Color.clear.frame(height: MainWindowMetrics.headerHeight)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(model.state.sections) { section in
                        SidebarGroupLabel(text: section.title)
                        ForEach(section.rows) { row in
                            SidebarRowView(row: row, isSelected: row.page == model.state.selection) {
                                model.select(row.page)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            SidebarQuitButton(localization: model.localization)
        }
        .padding(.horizontal, MainWindowMetrics.sidebarRowInset).padding(.bottom, 12)
        .frame(width: MainWindowMetrics.sidebarWidth)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(SidebarBackground())
    }
}
