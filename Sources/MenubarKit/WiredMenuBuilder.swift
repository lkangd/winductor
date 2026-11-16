import AppKit
import Localization

// Render only the current display arrangement; the coordinator injects actions.
// Retain each action carrier in representedObject because NSMenuItem.target is weak.

/// One current-topology preset in the Restore Preset submenu.
public struct RestorePresetMenuEntry: Equatable {
    public let id: String
    public let name: String
    public let isAuto: Bool

    public init(id: String, name: String, isAuto: Bool) {
        self.id = id
        self.name = name
        self.isAuto = isAuto
    }
}

/// Menu content snapshot and coordinator-injected actions at construction time.
public struct WiredMenuContent {
    /// Plain status title derived by StatusLineState.
    public let statusLineTitle: String
    /// Save New Preset availability from SavePresetFlow.
    public let canSavePreset: Bool
    /// Current-topology restore entries; an empty list disables the parent.
    public let restorePresets: [RestorePresetMenuEntry]
    /// Undo Last Restore availability; disabled without an undo snapshot.
    public let canUndo: Bool
    /// Plain capability title from CapabilityStatusLine.
    public let capabilityTitle: String
    public let onSavePreset: (() -> Void)?
    /// Argument is the preset ID.
    public let onRestorePreset: ((String) -> Void)?
    public let onUndo: () -> Void
    /// Open the Main Window; nil means unwired and disabled.
    public let onManagePresets: (() -> Void)?
    public let onOpenSettings: (() -> Void)?
    /// Overwrite Preset availability uses the same gate as Save.
    public let canOverwritePreset: Bool
    /// Overwrite a current-topology preset by ID; nil means unwired and disabled.
    public let onOverwritePreset: ((String) -> Void)?

    public init(statusLineTitle: String,
                canSavePreset: Bool,
                restorePresets: [RestorePresetMenuEntry],
                canUndo: Bool,
                capabilityTitle: String,
                onSavePreset: (() -> Void)?,
                onRestorePreset: ((String) -> Void)?,
                onUndo: @escaping () -> Void,
                onManagePresets: (() -> Void)?,
                canOverwritePreset: Bool = false,
                onOverwritePreset: ((String) -> Void)? = nil,
                onOpenSettings: (() -> Void)? = nil) {
        self.statusLineTitle = statusLineTitle
        self.canSavePreset = canSavePreset
        self.restorePresets = restorePresets
        self.canUndo = canUndo
        self.capabilityTitle = capabilityTitle
        self.onSavePreset = onSavePreset
        self.onRestorePreset = onRestorePreset
        self.onUndo = onUndo
        self.onManagePresets = onManagePresets
        self.onOpenSettings = onOpenSettings
        self.canOverwritePreset = canOverwritePreset
        self.onOverwritePreset = onOverwritePreset
    }
}

public enum WiredMenuBuilder {
    /// Menu title is an identifier, not displayed by NSStatusItem.
    static let menuTitle = "Winductor"

    /// Build the menu documented in docs/handoffs/menubar-menu-refresh.md.
    public static func build(_ content: WiredMenuContent, localization: Localization = L10n.current) -> NSMenu {
        let menu = NSMenu(title: menuTitle)
        menu.autoenablesItems = false  // Declare availability explicitly, matching the placeholder policy.

        // Plain status line (spec §6.1).
        menu.addItem(disabled(content.statusLineTitle))
        menu.addItem(.separator())

        // Save is disabled while Not Ready, mirrored, or restoring; Restore is a submenu; Undo needs a snapshot.
        menu.addItem(savePresetItem(content, localization: localization))
        menu.addItem(restorePresetItem(content, localization: localization))
        menu.addItem(item(localization.text("menu.undo", table: "Shell"), content.canUndo ? content.onUndo : nil))
        menu.addItem(.separator())

        // Main Window entry points (ui-refactor 03).
        menu.addItem(item(localization.text("menu.manage", table: "Shell"), content.onManagePresets))
        menu.addItem(item(localization.text("menu.settings", table: "Shell"), content.onOpenSettings))
        menu.addItem(.separator())

        // Plain capability status line.
        menu.addItem(disabled(content.capabilityTitle))
        menu.addItem(.separator())

        // Quit through the terminate: responder chain.
        let quit = NSMenuItem(title: localization.text("menu.quit", table: "Shell"),
                              action: NSSelectorFromString("terminate:"),
                              keyEquivalent: "q")
        quit.keyEquivalentModifierMask = .command
        quit.isEnabled = true
        menu.addItem(quit)

        return menu
    }

    /// Route restore submenu entries by preset ID; no presets disables the parent without attaching a submenu.
    private static func restorePresetItem(_ content: WiredMenuContent, localization: Localization) -> NSMenuItem {
        let parent = NSMenuItem(title: localization.text("menu.restore", table: "Shell"), action: nil, keyEquivalent: "")
        guard !content.restorePresets.isEmpty, let onRestore = content.onRestorePreset else {
            parent.isEnabled = false
            return parent
        }
        let submenu = NSMenu(title: localization.text("menu.restore", table: "Shell"))
        submenu.autoenablesItems = false
        for entry in content.restorePresets {
            let title = entry.isAuto ? localization.format("menu.auto", table: "Shell", entry.name) : entry.name
            submenu.addItem(item(title, { onRestore(entry.id) }))
        }
        parent.submenu = submenu
        parent.isEnabled = true
        return parent
    }

    /// Keep Save expandable so both disabled child actions remain discoverable.
    private static func savePresetItem(_ content: WiredMenuContent, localization: Localization) -> NSMenuItem {
        let parent = NSMenuItem(title: localization.text("menu.save", table: "Shell"), action: nil, keyEquivalent: "")
        let submenu = NSMenu(title: parent.title)
        submenu.autoenablesItems = false
        submenu.addItem(item(localization.text("menu.saveNew", table: "Shell"), content.canSavePreset ? content.onSavePreset : nil))
        let overwrite = NSMenuItem(title: localization.text("menu.overwrite", table: "Shell"), action: nil, keyEquivalent: "")
        if content.canOverwritePreset, !content.restorePresets.isEmpty, let onOverwrite = content.onOverwritePreset {
            let targets = NSMenu(title: overwrite.title)
            targets.autoenablesItems = false
            for entry in content.restorePresets {
                let title = entry.isAuto ? localization.format("menu.auto", table: "Shell", entry.name) : entry.name
                targets.addItem(item(title, { onOverwrite(entry.id) }))
            }
            overwrite.submenu = targets
            overwrite.isEnabled = true
        } else {
            overwrite.isEnabled = false
        }
        submenu.addItem(overwrite)
        parent.submenu = submenu
        parent.isEnabled = true
        return parent
    }

    // MARK: Action items retain ActionCarrier through representedObject.

    /// A non-nil handler enables the action and retains its carrier; nil creates a disabled item.
    private static func item(_ title: String, _ handler: (() -> Void)?) -> NSMenuItem {
        guard let handler else { return disabled(title) }
        let carrier = ActionCarrier(handler)
        let item = NSMenuItem(title: title, action: #selector(ActionCarrier.fire), keyEquivalent: "")
        item.target = carrier
        item.representedObject = carrier
        item.isEnabled = true
        return item
    }

    /// Disabled plain-text item for status, capability, or unavailable actions.
    private static func disabled(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }
}
