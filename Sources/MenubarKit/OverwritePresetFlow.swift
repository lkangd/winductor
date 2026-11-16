import Localization
import AppKit
import Core
import SnapshotEngine

// Shared overwrite flow for preset rows and menu actions (display-presets §4.2/§4.3). Gate readiness,
// mirroring and restore activity; confirm with the saved name; capture off-main; require capture topology to
// match the preset before writing. Preserve name and Auto status while replacing snapshot/time. Notify on
// topology changes or capture/write failures. Executors and capture validation are shared with
// SavePresetFlow.

/// Confirmation seam: NSAlert in production, scripted responses in tests.
public protocol PresetOverwriteConfirming: AnyObject {
    /// True confirms overwrite.
    func confirmOverwrite(presetName: String) -> Bool
}

/// Result of one overwrite flow.
public enum OverwritePresetOutcome: Equatable {
    case overwritten(name: String, topologyKey: String)
    /// The user cancelled confirmation.
    case cancelled
    /// Unavailable at entry or discovered during capture.
    case unavailable(LayoutCaptureAvailability)
    /// Capture topology differs from the preset; the user has been notified.
    case topologyChanged
    /// Missing preset or capture/write failure; the user has been notified.
    case failed(String)
}

public final class OverwritePresetFlow {
    private let localization: Localization
    private let store: PresetStore
    private let capture: () throws -> LayoutCapture
    private let availabilityCheck: () -> LayoutCaptureAvailability
    private let confirm: PresetOverwriteConfirming
    private let notifier: SystemNotifying?
    private let log: LogWriting?
    /// Two executors and an in-flight guard for confirmation → capture → write.
    private let round: CaptureRound

    /// - Parameters:
    /// - capture: One-shot SnapshotEngine capture.
    /// - availability: Shared save/overwrite gate.
    /// - captureExecutor / mainExecutor: Production background/main queues; tests advance them explicitly.
    public init(store: PresetStore,
                capture: @escaping () throws -> LayoutCapture,
                availability: @escaping () -> LayoutCaptureAvailability,
                confirm: PresetOverwriteConfirming,
                notifier: SystemNotifying? = nil,
                log: LogWriting? = nil,
                localization: Localization = L10n.current,
                captureExecutor: @escaping (@escaping () -> Void) -> Void = { work in
                    DispatchQueue.global(qos: .userInitiated).async(execute: work)
                },
                mainExecutor: @escaping (@escaping () -> Void) -> Void = { work in
                    DispatchQueue.main.async(execute: work)
                }) {
        self.localization = localization
        self.store = store
        self.capture = capture
        self.availabilityCheck = availability
        self.confirm = confirm
        self.notifier = notifier
        self.log = log
        self.round = CaptureRound(captureExecutor: captureExecutor, mainExecutor: mainExecutor)
    }

    /// Current overwrite availability, using the same rules as save.
    public func availability() -> LayoutCaptureAvailability {
        availabilityCheck()
    }

    /// Synchronous confirmation, capture and write on the calling thread; UI uses runAsync.
    @discardableResult
    public func run(presetID: String, topologyKey: String) -> OverwritePresetOutcome {
        switch prepare(presetID: presetID, topologyKey: topologyKey) {
        case .finished(let outcome): return outcome
        case .confirmed:
            return write(Result { try capture() }, presetID: presetID, topologyKey: topologyKey)
        }
    }

    /// Call on main: gate and confirm locally, capture off-main, then write and complete on
    /// mainExecutor. Reject an unfinished round without invoking completion.
    @discardableResult
    public func runAsync(presetID: String, topologyKey: String,
                         completion: @escaping (OverwritePresetOutcome) -> Void) -> Bool {
        guard round.begin() else {
            log?.write("[preset] action=overwrite result=skip detail=in-flight")
            return false
        }
        switch prepare(presetID: presetID, topologyKey: topologyKey) {
        case .finished(let outcome):
            round.end()
            completion(outcome)
        case .confirmed:
            round.capture({ [capture] in Result { try capture() } },
                          process: { [self] in write($0, presetID: presetID, topologyKey: topologyKey) },
                          completion: completion)
        }
        return true
    }

    // MARK: Steps

    private enum Preparation {
        case confirmed
        case finished(OverwritePresetOutcome)
    }

    /// Check availability, load the saved name, then confirm.
    private func prepare(presetID: String, topologyKey: String) -> Preparation {
        let state = availability()
        guard state == .available else {
            log?.write("[preset] action=overwrite result=skip detail=unavailable=\(state)")
            return .finished(.unavailable(state))
        }
        guard let preset = store.topology(key: topologyKey)?.presets.first(where: { $0.id == presetID }) else {
            return .finished(fail(localization.text("error.missing", table: "Presets")))
        }
        guard confirm.confirmOverwrite(presetName: preset.name) else {
            log?.write("[preset] action=overwrite result=cancelled")
            return .finished(.cancelled)
        }
        return .confirmed
    }

    /// Validate capture topology before writing.
    private func write(_ captured: Result<LayoutCapture, Error>, presetID: String,
                       topologyKey: String) -> OverwritePresetOutcome {
        let layout: LayoutCapture
        switch LayoutCaptureCheck.check(captured, action: "overwrite", log: log, localization: localization) {
        case .captured(let value): layout = value
        case .unavailable(let state): return .unavailable(state)
        case .failed(let reason): return fail(reason)
        }
        guard layout.topology.identity.key == topologyKey else {
            log?.write("[preset] action=overwrite topology=\(topologyKey) result=skip "
                + "detail=topology-mismatch current=\(layout.topology.identity.key)")
            _ = fail(localization.text("error.topology", table: "Presets"))
            return .topologyChanged
        }
        do {
            let preset = try store.overwritePreset(id: presetID, snapshot: layout.snapshot, topology: layout.topology)
            return .overwritten(name: preset.name, topologyKey: topologyKey)
        } catch {
            log?.write("[preset] action=overwrite result=fail detail=write-failed error=\(String(describing: error))")
            return fail(localization.format("error.write", table: "Presets", LayoutCaptureCheck.describe(error, localization: localization)))
        }
    }

    private func fail(_ reason: String) -> OverwritePresetOutcome {
        log?.write("[preset] action=overwrite result=fail detail=operation-failed")
        notifier?.deliver(title: localization.text("error.overwrite", table: "Presets"), body: reason)
        return .failed(reason)
    }
}

extension RuntimeAssembly {
    /// Assemble overwrite with the shared exclusive session and deferred geometry, excluding this app's
    /// windows. Use the save flow's availability rules.
    public static func makeOverwritePresetFlow(availability: @escaping () -> LayoutCaptureAvailability,
                                               store: PresetStore,
                                               spaces: SpaceProviding?,
                                               session: SkyLightSession,
                                               deferredGeometry: DeferredGeometryPort? = nil,
                                               confirm: PresetOverwriteConfirming = AlertPresetOverwriteConfirm(),
                                               notifier: SystemNotifying? = nil,
                                               log: LogWriting? = nil) -> OverwritePresetFlow {
        OverwritePresetFlow(store: store,
                            capture: makeLayoutCapture(spaces: spaces, session: session,
                                                       deferredGeometry: deferredGeometry, log: log),
                            availability: availability,
                            confirm: confirm,
                            notifier: notifier,
                            log: log)
    }
}

/// Production NSAlert; activate this menu-bar agent first so confirmation appears in front.
public final class AlertPresetOverwriteConfirm: PresetOverwriteConfirming {
    private let localization: Localization
    public init(localization: Localization = L10n.current) { self.localization = localization }

    public func confirmOverwrite(presetName: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = localization.format("overwrite.title", table: "Presets", presetName)
        alert.informativeText = localization.text("overwrite.note", table: "Presets")
        alert.alertStyle = .warning
        alert.addButton(withTitle: localization.text("overwrite", table: "Presets"))
        alert.addButton(withTitle: localization.text("cancel", table: "Presets"))
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn
    }
}
