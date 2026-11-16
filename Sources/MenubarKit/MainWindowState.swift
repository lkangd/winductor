import Localization
import Foundation
import Core

// Pure main-window presentation state (ui-refactor §5.2/§5.5/§5.6). Group current/other arrangements and App
// pages, omitting empty topology groups. Use a single-display or multi-display symbol, and a status dot on
// General when not ready. Retain a valid requested page; otherwise choose current topology, first topology,
// then General. PresetManagerModel owns the matching content selection. About statistics use the same
// entries. GeneralPageState derives permissions, login-item status, shared undo availability and data paths.

/// A main-window page.
public enum MainWindowPage: Hashable {
    /// Display arrangement identified by topology key.
    case topology(String)
    case general
    case about
}

/// One sidebar row.
public struct SidebarRow: Equatable, Identifiable {
    public var id: MainWindowPage { page }
    public let page: MainWindowPage
    /// Row title; truncate long text and show its full value on hover.
    public let title: String
    /// Monochrome SF Symbol in a 16×16 frame.
    public let symbolName: String
    /// Yellow trailing status dot on General when not ready.
    public let showsStatusDot: Bool
}

/// A sidebar section.
public struct SidebarSection: Equatable, Identifiable {
    public enum Kind: Hashable {
        case current
        case others
        case app
    }

    public var id: Kind { kind }
    public let kind: Kind
    /// Section title in secondary 11pt semibold text.
    public let title: String
    public let rows: [SidebarRow]
}

public struct MainWindowState: Equatable {
    public let sections: [SidebarSection]
    public let selection: MainWindowPage
    /// About-page arrangement and preset statistics.
    public let aboutStatsText: String

    public static let empty = make(entries: [], requested: nil, isReady: true)

    /// - Parameters:
    /// - entries: PresetManagerState entries; at most one current topology, placed first.
    /// - requested: Last selected page; nil prefers the current topology.
    /// - isReady: Permission readiness; General displays a status dot when false.
    public static func make(entries: [TopologyListEntry], requested: MainWindowPage?, isReady: Bool, localization: Localization = L10n.current) -> MainWindowState {
        func row(_ entry: TopologyListEntry) -> SidebarRow {
            SidebarRow(page: .topology(entry.key), title: entry.title,
                       symbolName: entry.displayCount == 1 ? "macbook" : "rectangle.on.rectangle",
                       showsStatusDot: false)
        }
        let current = entries.filter(\.isCurrent).map(row)
        let others = entries.filter { !$0.isCurrent }.map(row)
        var sections: [SidebarSection] = []
        if !current.isEmpty { sections.append(SidebarSection(kind: .current, title: localization.text("arrangement.current", table: "Presets"), rows: current)) }
        if !others.isEmpty { sections.append(SidebarSection(kind: .others, title: localization.text("arrangement.others", table: "Presets"), rows: others)) }
        sections.append(SidebarSection(kind: .app, title: localization.text("app", table: "Presets"), rows: [
            SidebarRow(page: .general, title: localization.text("general", table: "Presets"), symbolName: "gearshape", showsStatusDot: !isReady),
            SidebarRow(page: .about, title: localization.text("about", table: "Presets"), symbolName: "info.circle", showsStatusDot: false),
        ]))

        let selection: MainWindowPage
        switch requested {
        case .general?, .about?:
            selection = requested!
        case .topology(let key)? where entries.contains(where: { $0.key == key }):
            selection = .topology(key)
        default:
            let fallback = entries.first(where: \.isCurrent) ?? entries.first
            selection = fallback.map { .topology($0.key) } ?? .general
        }

        let presetCount = entries.reduce(0) { $0 + $1.presetCount }
        return MainWindowState(sections: sections, selection: selection,
                               aboutStatsText: localization.format("about.stats", table: "Presets", PresetText.count(entries.count, kind: "arrangement", localization: localization), PresetText.count(presetCount, kind: "preset", localization: localization)))
    }
}

/// State for General's System, Restore and Data sections (spec §5.5).
public struct GeneralPageState: Equatable {
    /// Accessibility status dot: green when granted, yellow otherwise.
    public let accessibilityGranted: Bool
    /// Screen Recording status; pending reconfirmation is not granted.
    public let screenCaptureGranted: Bool
    /// System-version-specific names shared with permission guidance; macOS 27 renamed the Accessibility pane.
    public let accessibilityName: String
    public let screenCaptureName: String
    /// Permission explanation selected by readiness.
    public let permissionCaption: String
    /// Launch-at-login selection from the login-item adapter.
    public let loginLaunchChecked: Bool
    /// Live shared undo availability; disable the action when unavailable.
    public let canUndo: Bool
    /// Data directory explanation, abbreviating the home directory as ~.
    public let dataCaption: String

    static let readyCaption = L10n.current.text("permission.ready", table: "Presets")
    static let notReadyCaption = L10n.current.text("permission.missing", table: "Presets")

    /// Permission status tooltip, consistent with the permission guide and glossary.
    static func permissionDotHelp(granted: Bool, localization: Localization = L10n.current) -> String {
        granted ? localization.text("permission.granted", table: "Presets") : localization.text("permission.pending", table: "Presets")
    }

    public static func make(status: PermissionMonitor.Status, loginLaunchChecked: Bool, canUndo: Bool,
                            presetsFolder: URL, logsFolder: URL,
                            paneNames: SystemSettingsPaneNames = .current, localization: Localization = L10n.current) -> GeneralPageState {
        GeneralPageState(accessibilityGranted: status.accessibilityGranted,
                         screenCaptureGranted: status.screenCaptureEffectivelyGranted,
                         accessibilityName: paneNames.name(of: .accessibility),
                         screenCaptureName: paneNames.name(of: .screenCapture),
                         permissionCaption: localization.text(status.isReady ? "permission.ready" : "permission.missing", table: "Presets"),
                         loginLaunchChecked: loginLaunchChecked,
                         canUndo: canUndo,
                         dataCaption: dataCaption(presetsFolder: presetsFolder, logsFolder: logsFolder, localization: localization))
    }

    private static func dataCaption(presetsFolder: URL, logsFolder: URL, localization: Localization) -> String {
        func display(_ url: URL) -> String { (url.standardizedFileURL.path as NSString).abbreviatingWithTildeInPath }
        let presetsParent = presetsFolder.standardizedFileURL.deletingLastPathComponent()
        if presetsParent == logsFolder.standardizedFileURL.deletingLastPathComponent() {
            return localization.format("data.shared", table: "Presets", display(presetsParent))
        }
        return localization.format("data.separate", table: "Presets", display(presetsFolder), display(logsFolder))
    }
}
