import AppKit

// Shared closure-to-target/action carrier for menus, overflow menus, restore prompts,
// and the Not Ready reconfirmation status line.
// AppKit targets are weak: retain the carrier in representedObject or an owning view/coordinator property.

final class ActionCarrier: NSObject {
    private let handler: () -> Void

    init(_ handler: @escaping () -> Void) { self.handler = handler }

    @objc func fire() { handler() }
}
