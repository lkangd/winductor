import Localization

/// Permission presentation separates application prose from system navigation labels.
public struct PermissionGuideState: Equatable {
    public struct Row: Equatable {
        public let kind: PermissionMonitor.Kind
        public let name: String
        public let detail: String
        public let symbolName: String
        public let isGranted: Bool
        let fullSettingsPath: String
        public let settingsButtonTitle: String
        public let grantedText: String

        public var settingsPath: String? { isGranted ? nil : fullSettingsPath }
        public var showsOpenSettingsButton: Bool { !isGranted }
        public static var openSettingsButtonTitle: String { L10n.tr("permission.openSettings", table: "Shell") }
    }

    public enum Footer: Equatable {
        case waiting
        /// Permissions became ready during this process and require a restart.
        case restartRequired
        /// Permissions were ready at startup and have never been revoked during this process.
        case alreadyReady

        public var title: String? { title(localization: L10n.current) }
        public func title(localization: Localization) -> String? {
            self == .waiting ? nil : localization.text("permission.ready", table: "Shell")
        }

        public var caption: String { caption(localization: L10n.current) }
        public func caption(localization: Localization) -> String {
            let key = switch self {
            case .waiting: "permission.waiting"
            case .restartRequired: "permission.restartCaption"
            case .alreadyReady: "permission.alreadyReady"
            }
            return localization.text(key, table: "Shell")
        }

        public var isReady: Bool { self != .waiting }
        public var showsRestartButton: Bool { self == .restartRequired }
        public var restartButtonTitle: String { L10n.tr("permission.restart", table: "Shell") }
    }

    public let title: String
    public let subtitle: String
    /// Rows remain in Accessibility, Screen Recording order.
    public let rows: [Row]
    public let footer: Footer
    public let footerTitle: String?
    public let footerCaption: String
    public let restartButtonTitle: String
    public let settingsButtonTitle: String

    public init(status: PermissionMonitor.Status, hasBeenNotReady: Bool,
                paneNames: SystemSettingsPaneNames = .current, localization: Localization = L10n.current) {
        title = localization.text("permission.title", table: "Shell")
        subtitle = localization.text("permission.subtitle", table: "Shell")
        let openSettings = localization.text("permission.openSettings", table: "Shell")
        settingsButtonTitle = openSettings
        rows = PermissionMonitor.Kind.allCases.map { kind in
            // A successful preflight still counts as ungranted while reconfirmation is required.
            Row(kind: kind, name: paneNames.name(of: kind),
                detail: localization.text(kind == .accessibility ? "permission.accessibilityDetail" : "permission.screenCaptureDetail", table: "Shell"),
                symbolName: kind == .accessibility ? "accessibility" : "record.circle",
                isGranted: kind == .accessibility ? status.accessibilityGranted : status.screenCaptureEffectivelyGranted,
                fullSettingsPath: paneNames.settingsPath(of: kind), settingsButtonTitle: openSettings,
                grantedText: localization.text("permission.granted", table: "Shell"))
        }
        footer = !status.isReady ? .waiting : hasBeenNotReady ? .restartRequired : .alreadyReady
        footerTitle = footer.title(localization: localization)
        footerCaption = footer.caption(localization: localization)
        restartButtonTitle = localization.text("permission.restart", table: "Shell")
    }

    /// Text in reading order, excluding button titles.
    public var visibleTexts: [String] {
        var texts = [title, subtitle]
        for row in rows {
            texts += [row.name, row.detail]
            texts.append(row.settingsPath ?? row.grantedText)
        }
        return texts + footerTexts
    }

    public var footerTexts: [String] { [footerTitle, footerCaption].compactMap { $0 } }
}
