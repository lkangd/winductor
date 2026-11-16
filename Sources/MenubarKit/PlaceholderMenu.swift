import Localization
import AppKit

// The Not Ready menu retains the full structure; only Settings and Quit are actionable.

public enum PlaceholderMenu {
    /// Status-menu title is an identifier and is not displayed.
    static let title = "Winductor"

    /// Build the safe placeholder menu from the spec §6.1 structure.
    public static func build(onOpenSettings: (() -> Void)? = nil, localization: Localization = L10n.current) -> NSMenu {
        WiredMenuBuilder.build(WiredMenuContent(
            statusLineTitle: localization.text("menu.notReady", table: "Shell"), canSavePreset: false, restorePresets: [], canUndo: false,
            capabilityTitle: localization.text("menu.permissionsRequired", table: "Shell"),
            onSavePreset: nil, onRestorePreset: nil, onUndo: {}, onManagePresets: nil,
            onOpenSettings: onOpenSettings), localization: localization)
    }
}
