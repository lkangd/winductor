import Localization
import AppKit
import Core
import SwiftUI

// Main Window host (ui-refactor 03, spec §5.1), replacing the older display-presets §6.4 host.
// Single instance: first show creates the window; later shows bring it forward. Closing hides without releasing.
// Full-size transparent title bar with hidden title and sidebar traffic lights; minimum resizable size 720×520.
// TrafficLightPositioner aligns controls with the content header vertically and sidebar rows horizontally.
// Reload storage, current topology, and menu state on open/focus, display changes (immediate and after 2s),
// and external restore/save/undo completion through reloadIfVisible, alongside menu refreshes.
// AlertPresetManagerDialogs supplies NSAlert dialogs; the menu bar agent activates itself first.

public final class MainWindowController: NSObject, NSWindowDelegate {
    /// Minimum content size (spec §5.1).
    static let minimumSize = NSSize(width: 720, height: 520)
    /// Initial window size, matching the prototype.
    static let defaultSize = NSSize(width: 860, height: 640)

    public let model: MainWindowModel
    private(set) var window: NSWindow?
    /// Traffic-light positioner retained for the window lifetime.
    private var trafficLights: TrafficLightPositioner?
    private var screenObserver: NSObjectProtocol?
    /// Reload again after topology settles; display-change notifications can precede the final arrangement.
    private let settleDelay: TimeInterval
    /// Production activates and brings the window forward; tests inject offscreen presentation.
    private let present: (NSWindow) -> Void
    private let setDockVisible: (Bool) -> Void
    /// show() already reloads: suppress the next become-key reload, since activation can be asynchronous.
    /// Clear on the next become-key event rather than presentation return; do not set when already key.
    private var skipsNextBecomeKeyReload = false

    public convenience init(model: MainWindowModel) {
        self.init(model: model, settleDelay: 2, setDockVisible: { visible in
            NSApplication.shared.setActivationPolicy(visible ? .regular : .accessory)
        }) { window in
            NSApplication.shared.activate(ignoringOtherApps: true)
            if window.isMiniaturized { window.deminiaturize(nil) }
            window.makeKeyAndOrderFront(nil)
        }
    }

    init(model: MainWindowModel, settleDelay: TimeInterval,
         setDockVisible: @escaping (Bool) -> Void = { _ in }, present: @escaping (NSWindow) -> Void) {
        self.model = model
        self.settleDelay = settleDelay
        self.present = present
        self.setDockVisible = setDockVisible
        super.init()
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    /// Open or bring forward on the last selected page, on the main thread.
    public func show() {
        model.reload()
        let window = self.window ?? makeWindow()
        self.window = window
        skipsNextBecomeKeyReload = !window.isKeyWindow
        setDockVisible(true)
        present(window)
        trafficLights?.apply()  // Reapply positioning when shown; frame notifications also restore it after changes.
    }

    /// Open the current topology from Manage Presets, including when it contains no presets.
    public func showCurrentTopology() {
        model.selectCurrentTopology()
        show()
    }

    /// Settings always selects General in the existing Main Window.
    public func showGeneral() {
        model.select(.general)
        show()
    }

    /// Reload a visible window after external events, on the main thread.
    public func reloadIfVisible() {
        guard window?.isVisible == true else { return }
        model.reload()
    }

    /// Transparent full-size title bar; content fills the window.
    static let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]

    /// Configure appearance, host, and traffic lights; the render harness shares this geometry. The caller retains the positioner.
    static func install(_ host: NSView, in window: NSWindow) -> TrafficLightPositioner {
        window.title = "Winductor"  // Hidden visually, but used by window menus, Mission Control, and accessibility.
        window.titleVisibility = .hidden
        window.titlebarAppearsTransparent = true
        window.isMovableByWindowBackground = true
        window.isReleasedWhenClosed = false
        window.contentMinSize = minimumSize
        window.contentView = host
        return TrafficLightPositioner(window: window, leading: MainWindowMetrics.sidebarRowInset,
                                      barHeight: MainWindowMetrics.headerHeight)
    }

    private func makeWindow() -> NSWindow {
        let window = MainAppWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                              styleMask: Self.styleMask, backing: .buffered, defer: false)
        trafficLights = Self.install(NSHostingView(rootView: MainWindowView(model: model)), in: window)
        window.setFrameAutosaveName("WinductorMainWindow")
        if window.frame.width < Self.minimumSize.width || window.frame.height < Self.minimumSize.height {
            window.setContentSize(Self.defaultSize)
        }
        window.center()
        window.delegate = self
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
                guard let self else { return }
                reloadIfVisible()
                DispatchQueue.main.asyncAfter(deadline: .now() + settleDelay) { [weak self] in self?.reloadIfVisible() }
            }
        return window
    }

    /// Reload on focus except for the event already covered by show().
    public func windowDidBecomeKey(_ notification: Notification) {
        guard !skipsNextBecomeKeyReload else {
            skipsNextBecomeKeyReload = false
            return
        }
        model.reload()
    }

    /// Closing hides the window; do not carry a pending become-key suppression into the next show.
    public func windowWillClose(_ notification: Notification) {
        skipsNextBecomeKeyReload = false
        model.presets.discardAllChanges()
        setDockVisible(false)
    }
}

/// The menu bar agent has no default File > Close menu; handle the standard shortcut in this window.
/// Avoid a global event monitor that could consume keys from other windows or text fields.
private final class MainAppWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if event.type == .keyDown, modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "w" {
            performClose(nil)
            return true
        }
        return super.performKeyEquivalent(with: event)
    }
}

/// Production NSAlert dialogs, with a text field for preset names and topology aliases.
public final class AlertPresetManagerDialogs: PresetManagerDialogs {
    private let localization: Localization
    private let present: (NSAlert) -> NSApplication.ModalResponse

    public init(localization: Localization = L10n.current,
                present: @escaping (NSAlert) -> NSApplication.ModalResponse = { alert in
                    NSApp.activate(ignoringOtherApps: true)
                    return alert.runModal()
                }) {
        self.localization = localization
        self.present = present
    }

    public func promptRename(currentName: String, message: String?) -> String? {
        promptText(title: localization.text("dialog.renameTitle", table: "Shell"), message: message ?? localization.text("dialog.renameDetail", table: "Shell"),
                   isWarning: message != nil, value: currentName, placeholder: nil, confirm: localization.text("dialog.rename", table: "Shell"))
    }

    public func promptAlias(currentAlias: String?, placeholder: String) -> String? {
        promptText(title: localization.text("dialog.aliasTitle", table: "Shell"), message: localization.format("dialog.aliasDetail", table: "Shell", placeholder),
                   isWarning: false, value: currentAlias ?? "", placeholder: placeholder, confirm: localization.text("dialog.save", table: "Shell"))
    }

    public func confirmDelete(presetName: String) -> Bool {
        confirmDeletion(title: localization.format("dialog.deletePreset", table: "Shell", presetName),
                        message: localization.text("dialog.deletePresetDetail", table: "Shell"))
    }

    public func confirmDeleteTopology(name: String, presetCount: Int) -> Bool {
        confirmDeletion(title: localization.format("dialog.deleteArrangement", table: "Shell", name),
                        message: localization.format("dialog.deleteArrangementDetail", table: "Shell", localization.number(Double(presetCount))))
    }

    private func confirmDeletion(title: String, message: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: localization.text("dialog.delete", table: "Shell"))
        alert.addButton(withTitle: localization.text("dialog.cancel", table: "Shell"))
        alert.buttons.first?.hasDestructiveAction = true
        return present(alert) == .alertFirstButtonReturn
    }

    public func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: localization.text("dialog.ok", table: "Shell"))
        _ = present(alert)
    }

    private func promptText(title: String, message: String, isWarning: Bool, value: String,
                            placeholder: String?, confirm: String) -> String? {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = isWarning ? .warning : .informational
        alert.addButton(withTitle: confirm)
        alert.addButton(withTitle: localization.text("dialog.cancel", table: "Shell"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = value
        field.placeholderString = placeholder
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        guard present(alert) == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
}
