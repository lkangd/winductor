import Localization

/// Permission-specific convenience stays in the UI layer; the label resolver is shared with the CLI.
extension SystemSettingsPaneNames {
    public func name(of kind: PermissionMonitor.Kind) -> String {
        switch kind {
        case .accessibility: accessibility
        case .screenCapture: screenCapture
        }
    }

    public func settingsPath(of kind: PermissionMonitor.Kind) -> String {
        "\(settings) › \(privacySection) › \(name(of: kind))"
    }
}
