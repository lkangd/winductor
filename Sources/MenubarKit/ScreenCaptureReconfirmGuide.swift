import Localization
import AppKit

// Passive screen-recording reconfirmation guidance in the menu (ticket 18, spec §8.4).
// Revocation returns to Not Ready: clickable status opens System Settings alongside a disabled explanation; no popup.
// Translated guidance preserves the behavior described by spec §8.4.

public enum ScreenCaptureReconfirmGuide {
    /// Clickable status line opens the Screen & System Audio Recording pane.
    public static var statusLineTitle: String { statusLineTitle(localization: L10n.current) }
    public static func statusLineTitle(localization: Localization) -> String {
        localization.text("permission.reconfirmTitle", table: "Shell")
    }
    /// Passive menu explanation from spec §8.4.
    public static var noticeText: String { noticeText(localization: L10n.current) }
    public static func noticeText(localization: Localization) -> String {
        localization.text("permission.reconfirmNotice", table: "Shell")
    }

    /// Build a clickable status line followed by a disabled explanatory line.
    public static func menuItems(statusLineTarget: AnyObject?, action: Selector, localization: Localization = L10n.current) -> [NSMenuItem] {
        let statusLine = NSMenuItem(title: statusLineTitle(localization: localization), action: action, keyEquivalent: "")
        statusLine.target = statusLineTarget
        statusLine.isEnabled = true

        let notice = NSMenuItem(title: noticeText(localization: localization), action: nil, keyEquivalent: "")
        notice.isEnabled = false
        return [statusLine, notice]
    }

    /// Replace the first placeholder status with the guidance block, preserving the rest of the menu.
    public static func install(into menu: NSMenu, statusLineTarget: AnyObject?, action: Selector, localization: Localization = L10n.current) {
        let items = menuItems(statusLineTarget: statusLineTarget, action: action, localization: localization)
        if let placeholderStatus = menu.items.first, placeholderStatus.title == localization.text("menu.notReady", table: "Shell") {
            menu.removeItem(placeholderStatus)
        }
        for (offset, item) in items.enumerated() {
            menu.insertItem(item, at: offset)
        }
    }
}
