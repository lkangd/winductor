import Foundation
import ServiceManagement

// Launch at login (ticket 19, spec §8.2/09 §3).
// Production uses SMAppService.mainApp on macOS 13+ outside the sandbox.
// Checked means enabled; register/unregister errors propagate to the coordinator for logging without changing the state.

/// Login-item seam: SMAppService in production, local fakes in General page tests.
public protocol LoginItemServicing: AnyObject {
    var isEnabled: Bool { get }
    func enable() throws
    func disable() throws
}

public final class SMAppServiceLoginItem: LoginItemServicing {
    public init() {}

    /// Only enabled is checked; requiresApproval and notRegistered remain unchecked.
    public var isEnabled: Bool { SMAppService.mainApp.status == .enabled }

    public func enable() throws {
        try SMAppService.mainApp.register()
    }

    public func disable() throws {
        try SMAppService.mainApp.unregister()
    }
}
