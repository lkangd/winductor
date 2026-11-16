import Localization
import AppKit

// AppKit layout and click forwarding for Restore prompts/notices. RestorePopoverState owns behavior. Do not activate the app or steal focus; buttons accept the first click while inactive.

/// NSPopover presenter anchored to the menu bar status item on its current display.
public final class StatusItemPopoverPresenter: NSObject, RestorePopoverRendering, NSPopoverDelegate {
    public var onEvent: ((RestorePopoverEvent) -> Void)?
    private let localization: Localization
    private let anchor: () -> NSView?
    private var popover: NSPopover?
    private var promptView: RestorePromptView?

    /// The anchor is the status item button in production.
    public init(localization: Localization = L10n.current, anchor: @escaping () -> NSView?) {
        self.localization = localization
        self.anchor = anchor
    }

    public func render(_ presentation: RestorePopoverPresentation) {
        switch presentation {
        case .hidden:
            close()
        case .prompt(let content):
            // Update selection in place without reopening the same prompt.
            if let promptView, popover?.isShown == true, promptView.content.topologyKey == content.topologyKey,
               promptView.content.options == content.options {
                promptView.update(content)
                return
            }
            let view = RestorePromptView(content: content, localization: localization) { [weak self] in self?.onEvent?($0) }
            show(view)
            promptView = view
        case .notice(let content, _):
            show(AutoRestoreNoticeView(content: content, localization: localization) { [weak self] in self?.onEvent?($0) })
        }
    }

    /// Reanchor new content because the status item may move between displays after topology changes.
    private func show(_ view: NSView) {
        close()
        guard let anchor = anchor(), anchor.window != nil else { return }
        let controller = NSViewController()
        controller.view = view
        let popover = NSPopover()
        popover.behavior = .applicationDefined  // Prompts persist; notice expiry is scheduled separately.
        popover.animates = true
        popover.contentViewController = controller
        popover.delegate = self
        self.popover = popover
        popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    }

    private func close() {
        let current = popover
        popover = nil
        promptView = nil
        current?.close()
    }

    /// When the system closes the popover, synchronize the state machine to hidden.
    public func popoverDidClose(_ notification: Notification) {
        guard let closed = notification.object as? NSPopover, closed === popover else { return }
        popover = nil
        promptView = nil
        onEvent?(.dismiss)
    }
}

/// Accept the first click while inactive without requiring app activation first.
private final class FirstMouseButton: NSButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Shared native popover layout: consistent leading edge/insets, fixed content width, text hierarchy, and equal-width trailing buttons.
private enum PopoverLayout {
    /// Fixed content width shared by all text rows.
    static let contentWidth: CGFloat = 288
    static let insets = NSEdgeInsets(top: 14, left: 16, bottom: 14, right: 16)
    /// Minimum equal button width within a row.
    static let minButtonWidth: CGFloat = 72

    enum TextStyle {
        /// Title: 13-point semibold primary text.
        case title
        /// Body: 13-point primary text for a single preset name.
        case body
        /// Secondary: 12-point counts, summaries, and picker guidance.
        case secondary
        /// Note: 11-point secondary degradation text.
        case note
        /// Warning: 12-point orange desktop-shortage guidance.
        case warning
    }

    static func label(_ text: String, _ style: TextStyle) -> NSTextField {
        let label = NSTextField(wrappingLabelWithString: text)
        switch style {
        case .title: label.font = .systemFont(ofSize: 13, weight: .semibold); label.textColor = .labelColor
        case .body: label.font = .systemFont(ofSize: 13); label.textColor = .labelColor
        case .secondary: label.font = .systemFont(ofSize: 12); label.textColor = .secondaryLabelColor
        case .note: label.font = .systemFont(ofSize: 11); label.textColor = .secondaryLabelColor
        case .warning: label.font = .systemFont(ofSize: 12); label.textColor = .systemOrange
        }
        label.preferredMaxLayoutWidth = contentWidth
        label.translatesAutoresizingMaskIntoConstraints = false
        label.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        return label
    }

    static func button(_ title: String, _ action: ActionCarrier) -> NSButton {
        let button = FirstMouseButton(title: title, target: action, action: #selector(ActionCarrier.fire))
        button.bezelStyle = .push
        button.controlSize = .regular
        return button
    }

    static func radio(_ title: String, _ action: ActionCarrier) -> NSButton {
        let button = FirstMouseButton(radioButtonWithTitle: title, target: action, action: #selector(ActionCarrier.fire))
        button.font = .systemFont(ofSize: 13)
        return button
    }

    static func stack(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    /// Trailing equal-width action buttons; stack vertically when localized labels exceed the content width.
    static func buttonRow(_ buttons: [NSButton]) -> NSStackView {
        let row = NSStackView(views: buttons)
        let widest = buttons.map { max(minButtonWidth, $0.intrinsicContentSize.width) }.max() ?? 0
        let vertical = widest * CGFloat(buttons.count) + CGFloat(max(0, buttons.count - 1)) * 8 > contentWidth
        row.orientation = vertical ? .vertical : .horizontal
        row.alignment = vertical ? .trailing : .centerY
        row.spacing = 8
        row.translatesAutoresizingMaskIntoConstraints = false
        // Flexible leading space pushes horizontal buttons to the trailing edge while preserving their content widths.
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        if !vertical { row.insertView(spacer, at: 0, in: .leading) }
        var constraints = [row.widthAnchor.constraint(equalToConstant: contentWidth)]
        for button in buttons {
            button.setContentHuggingPriority(.defaultHigh, for: .horizontal)
            constraints.append(button.widthAnchor.constraint(greaterThanOrEqualToConstant: minButtonWidth))
            if let first = buttons.first, first !== button {
                constraints.append(button.widthAnchor.constraint(equalTo: first.widthAnchor))
            }
        }
        NSLayoutConstraint.activate(constraints)
        return row
    }

    /// Fill the host with the root stack; total width includes horizontal insets.
    static func install(_ root: NSStackView, in host: NSView) {
        root.edgeInsets = insets
        root.translatesAutoresizingMaskIntoConstraints = false
        host.addSubview(root)
        NSLayoutConstraint.activate([
            root.leadingAnchor.constraint(equalTo: host.leadingAnchor),
            root.trailingAnchor.constraint(equalTo: host.trailingAnchor),
            root.topAnchor.constraint(equalTo: host.topAnchor),
            root.bottomAnchor.constraint(equalTo: host.bottomAnchor),
            root.widthAnchor.constraint(equalToConstant: contentWidth + insets.left + insets.right),
        ])
    }
}

/// Restore Prompt: topology name, preset selection/name, summary, shortages, Ignore, and Restore.
final class RestorePromptView: NSView {
    private(set) var content: RestorePromptContent
    private let onEvent: (RestorePopoverEvent) -> Void
    private var actions: [ActionCarrier] = []
    private var radios: [(presetID: String, button: NSButton)] = []
    private let detail = PopoverLayout.stack([], spacing: 3)

    init(content: RestorePromptContent, localization: Localization = L10n.current, onEvent: @escaping (RestorePopoverEvent) -> Void) {
        self.content = content
        self.onEvent = onEvent
        super.init(frame: .zero)

        let title = PopoverLayout.label(content.title, .title)
        var rows: [NSView] = [title]
        var pickerTail: NSView = title
        if content.showsPicker {
            let caption = PopoverLayout.label(localization.text("prompt.choose", table: "Restore"), .secondary)
            rows.append(caption)
            let radioStack = PopoverLayout.stack([], spacing: 6)
            for option in content.options {
                let action = ActionCarrier { [weak self] in self?.onEvent(.select(presetID: option.presetID)) }
                let radio = PopoverLayout.radio(option.name, action)
                actions.append(action)
                radios.append((option.presetID, radio))
                radioStack.addArrangedSubview(radio)
            }
            rows.append(radioStack)
            pickerTail = radioStack
        } else if let only = content.selected {
            let name = PopoverLayout.label(localization.format("prompt.preset", table: "Restore", only.name), .body)
            rows.append(name)
            pickerTail = name
        }
        rows.append(detail)

        let ignore = ActionCarrier { [weak self] in self?.onEvent(.ignoreTapped) }
        let restore = ActionCarrier { [weak self] in self?.onEvent(.restoreTapped) }
        actions += [ignore, restore]
        let restoreButton = PopoverLayout.button(localization.text("action.restore", table: "Restore"), restore)
        restoreButton.keyEquivalent = "\r"
        let buttonRow = PopoverLayout.buttonRow([PopoverLayout.button(localization.text("action.ignore", table: "Restore"), ignore), restoreButton])
        rows.append(buttonRow)

        let root = PopoverLayout.stack(rows, spacing: 8)
        root.setCustomSpacing(10, after: title)
        root.setCustomSpacing(10, after: pickerTail)
        root.setCustomSpacing(14, after: detail)
        PopoverLayout.install(root, in: self)
        update(content)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }

    /// Refresh selection, summary, and shortage guidance in place.
    func update(_ content: RestorePromptContent) {
        self.content = content
        for (presetID, radio) in radios {
            radio.state = presetID == content.selectedPresetID ? .on : .off
        }
        detail.arrangedSubviews.forEach { $0.removeFromSuperview() }
        guard let selected = content.selected else { return }
        selected.summaryLines.forEach { detail.addArrangedSubview(PopoverLayout.label($0, .secondary)) }
        if let lastSummary = detail.arrangedSubviews.last, !selected.shortageLines.isEmpty {
            detail.setCustomSpacing(6, after: lastSummary)
        }
        selected.shortageLines.forEach { detail.addArrangedSubview(PopoverLayout.label($0, .warning)) }
    }
}

/// Auto Restore notice: localized headline, counts, separate degradation note, alternate-preset action, and Undo.
final class AutoRestoreNoticeView: NSView {
    private var actions: [ActionCarrier] = []

    init(content: AutoRestoreNoticeContent, localization: Localization = L10n.current, onEvent: @escaping (RestorePopoverEvent) -> Void) {
        super.init(frame: .zero)
        let headline = PopoverLayout.label(content.headline, .title)
        let detail = PopoverLayout.label(content.detail, .secondary)
        var rows: [NSView] = [headline, detail]
        if let note = content.degradeNote {
            rows.append(PopoverLayout.label(note, .note))
        }

        var buttons: [NSButton] = []
        if content.showsSwitchPreset {
            let switchPreset = ActionCarrier { onEvent(.switchPresetTapped) }
            actions.append(switchPreset)
            buttons.append(PopoverLayout.button(localization.text("action.switch", table: "Restore"), switchPreset))
        }
        if content.showsUndo {
            let undo = ActionCarrier { onEvent(.undoTapped) }
            actions.append(undo)
            buttons.append(PopoverLayout.button(localization.text("action.undo", table: "Restore"), undo))
        }
        let textTail = rows.last!
        if !buttons.isEmpty { rows.append(PopoverLayout.buttonRow(buttons)) }

        let root = PopoverLayout.stack(rows, spacing: 3)
        root.setCustomSpacing(4, after: headline)
        root.setCustomSpacing(14, after: textTail)
        PopoverLayout.install(root, in: self)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) unavailable") }
}
