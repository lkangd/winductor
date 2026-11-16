import AppKit
import Combine
import Core
import Foundation
import Localization

// Coordinate main-window state, General settings, and shared application actions.
// Preset changes refresh the sidebar; external events reload storage and permissions.

public final class MainWindowModel: ObservableObject {
    @Published public private(set) var languageSelection: LanguagePreference = .system
    @Published public private(set) var languageRestartRequired = false
    private let localization: Localization
    private let languageSettings: LanguageSettings
    /// State source for preset-management pages.
    public let presets: PresetManagerModel
    @Published public private(set) var state: MainWindowState = .empty
    @Published public private(set) var general: GeneralPageState
    /// Version displayed on the About page.
    public let version: String

    private var requested: MainWindowPage?
    private var permissionStatus: PermissionMonitor.Status
    private let undo: LastRestoreUndo
    private let loginItem: LoginItemServicing
    private let openFolder: (URL) -> Void
    private let refreshPresentations: () -> Void
    private let log: LogWriting?
    private let openPermissionGuideAction: () -> Void
    private let presetsFolder: URL
    private let logsFolder: URL
    private var presetsObservation: AnyCancellable?

    /// - Parameters:
    ///   - permissionStatus: Initial permissions; later updates arrive through updatePermissionStatus.
    ///   - undo: Undo module shared by menus, General settings, and restore notices.
    ///   - refreshPresentations: Refresh menus and the visible main window after login-item changes.
    ///   - openPermissionGuide: Open the permission guide.
    ///   - presetsFolder / logsFolder: Directories shown in General settings and opened in Finder.
    public init(presets: PresetManagerModel,
                permissionStatus: PermissionMonitor.Status,
                undo: LastRestoreUndo,
                loginItem: LoginItemServicing,
                openPermissionGuide: @escaping () -> Void,
                presetsFolder: URL,
                logsFolder: URL,
                openFolder: @escaping (URL) -> Void = { FinderFolderOpener.open($0) },
                refreshPresentations: @escaping () -> Void,
                log: LogWriting? = nil,
                version: String = AppVersion.current(),
                localization: Localization = L10n.current,
                languageSettings: LanguageSettings = LanguageSettings(store: .shared, startupPreference: L10n.startupPreference)) {
        self.localization = localization
        self.languageSettings = languageSettings
        self.languageSelection = languageSettings.selection
        self.languageRestartRequired = languageSettings.restartRequired
        self.presets = presets
        self.permissionStatus = permissionStatus
        self.undo = undo
        self.loginItem = loginItem
        self.openFolder = openFolder
        self.refreshPresentations = refreshPresentations
        self.log = log
        self.openPermissionGuideAction = openPermissionGuide
        self.presetsFolder = presetsFolder
        self.logsFolder = logsFolder
        self.version = version
        self.general = GeneralPageState.make(status: permissionStatus, loginLaunchChecked: false, canUndo: false,
                                             presetsFolder: presetsFolder, logsFolder: logsFolder, localization: localization)
        // Preset reloads update the sidebar; @Published emits before assignment.
        presetsObservation = presets.$state.sink { [weak self] fresh in self?.recomputeSidebar(entries: fresh.entries) }
        refreshGeneral()
    }

    // MARK: Refresh and selection

    /// Reload storage, topology, and General settings on the main thread.
    public func reload() {
        presets.reload()
        refreshGeneral()
    }

    /// Select a sidebar page.
    public func select(_ page: MainWindowPage) {
        requested = page
        if case .topology(let key) = page {
            presets.selectTopology(key)  // The state subscription recomputes the sidebar.
        } else {
            recomputeSidebar(entries: presets.state.entries)
        }
    }

    /// Select the current topology, even when it has no saved presets.
    public func selectCurrentTopology() {
        requested = nil
        presets.selectCurrentTopology()
    }

    /// Receive permission changes on the main thread.
    public func updatePermissionStatus(_ status: PermissionMonitor.Status) {
        guard status != permissionStatus else { return }
        permissionStatus = status
        // Refresh action availability without changing page or topology selection.
        presets.reload()
        refreshGeneral()
        recomputeSidebar(entries: presets.state.entries)
    }

    // MARK: General settings actions

    public func selectLanguage(_ preference: LanguagePreference) {
        languageSettings.selection = preference
        refreshLanguage()
    }

    private func refreshLanguage() {
        languageSelection = languageSettings.selection
        languageRestartRequired = languageSettings.restartRequired
    }

    public func openPermissionGuide() {
        openPermissionGuideAction()
    }

    public func toggleLoginLaunch() {
        do {
            if loginItem.isEnabled { try loginItem.disable() } else { try loginItem.enable() }
        } catch {
            log?.write("[login-item] toggle failed error=\(String(describing: error))")
        }
        refreshPresentations()
        refreshGeneral()
    }

    /// Request undo when available; completion refreshes through external events.
    public func undoLastRestore() {
        undo.requestIfAvailable()
    }

    public func openPresetsFolder() {
        openFolder(presetsFolder)
    }

    public func openLogsFolder() {
        openFolder(logsFolder)
    }

    // MARK: Internal state

    private func recomputeSidebar(entries: [TopologyListEntry]) {
        let fresh = MainWindowState.make(entries: entries, requested: requested, isReady: permissionStatus.isReady, localization: localization)
        if fresh != state { state = fresh }
    }

    private func refreshGeneral() {
        refreshLanguage()
        let fresh = GeneralPageState.make(status: permissionStatus,
                                          loginLaunchChecked: loginItem.isEnabled,
                                          canUndo: undo.isAvailable(),
                                          presetsFolder: presetsFolder, logsFolder: logsFolder, localization: localization)
        if fresh != general { general = fresh }
    }
}

/// Read the app version from its packaged Info.plist, populated from VERSION.
/// SwiftPM execution reads the source VERSION file; unavailable versions display an em dash.
public enum AppVersion {
    /// Repository VERSION file.
    static let sourceTreeFile = RuntimeBundle.sourceTreeRoot.appendingPathComponent("VERSION")

    public static func current(bundle: Bundle = .main) -> String {
        // Only use app metadata; an XCTest host version belongs to Xcode.
        if RuntimeBundle.isApp(bundle) {
            let short = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
            return short.flatMap { $0.isEmpty ? nil : $0 } ?? "—"
        }
        let raw = (try? String(contentsOf: sourceTreeFile, encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return raw.flatMap { $0.isEmpty ? nil : $0 } ?? "—"
    }
}
