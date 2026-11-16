import Localization
import AppKit
import Core
import SnapshotEngine

// Save Current Layout as Preset (display-presets §4.3): gate readiness, mirroring and restore activity;
// capture the click-time layout before opening the prompt so prompt/window changes are excluded; suggest a
// regional date name; save under the captured topology. The first preset is Auto. Retry empty/duplicate
// names, and never write after cancellation. UI calls runAsync: capture on captureExecutor, then modal
// prompt/write/completion on mainExecutor. Shared support lives in LayoutCaptureSupport.

/// Name-prompt seam: native alert in production, scripted responses in tests.
public protocol PresetNamePrompting: AnyObject {
    /// Prefill defaultName; message reports previous invalid input, initially nil. Nil response cancels.
    func promptPresetName(defaultName: String, message: String?) -> String?
}

/// Result of one save flow.
public enum SavePresetOutcome: Equatable {
    case saved(name: String, topologyKey: String)
    /// The user cancelled the prompt.
    case cancelled
    /// Unavailable at entry or discovered during capture.
    case unavailable(LayoutCaptureAvailability)
    /// Capture or write failed; the user has been notified.
    case failed(String)
}

public final class SavePresetFlow {
    private let localization: Localization
    private let store: PresetStore
    private let capture: () throws -> LayoutCapture
    private let prompt: PresetNamePrompting
    private let isReady: () -> Bool
    private let isMirrored: () -> Bool
    private let isRestoring: () -> Bool
    private let notifier: SystemNotifying?
    private let log: LogWriting?
    private let now: () -> Date
    private let nameFormatter: DateFormatter
    /// Two executors and an in-flight guard for capture → prompt → write.
    private let round: CaptureRound

    /// - Parameters:
    /// - capture: One-shot SnapshotEngine capture.
    /// - isReady: Permission gate.
    /// - isMirrored: Live mirroring detection.
    /// - isRestoring: SkyLightSession exclusive restore/undo ownership or queued request.
    /// - notifier: Failure notifications; nil records diagnostics only.
    /// - captureExecutor / mainExecutor: Background/main queues in production; tests advance explicitly.
    public init(store: PresetStore,
                capture: @escaping () throws -> LayoutCapture,
                prompt: PresetNamePrompting,
                isReady: @escaping () -> Bool,
                isMirrored: @escaping () -> Bool,
                isRestoring: @escaping () -> Bool,
                notifier: SystemNotifying? = nil,
                log: LogWriting? = nil,
                now: @escaping () -> Date = Date.init,
                timeZone: TimeZone = .current,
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
        self.prompt = prompt
        self.isReady = isReady
        self.isMirrored = isMirrored
        self.isRestoring = isRestoring
        self.notifier = notifier
        self.log = log
        self.now = now
        self.nameFormatter = PresetDateFormat.defaultName.formatter(timeZone: timeZone, locale: localization.region)
        self.round = CaptureRound(captureExecutor: captureExecutor, mainExecutor: mainExecutor)
    }

    /// Current save availability, checked in order: not ready, mirrored, restoring.
    public func availability() -> LayoutCaptureAvailability {
        if !isReady() { return .notReady }
        if isMirrored() { return .mirrored }
        if isRestoring() { return .restoring }
        return .available
    }

    /// Synchronous capture, prompt and write on the calling thread; menu actions use runAsync.
    @discardableResult
    public func run() -> SavePresetOutcome {
        if let refused = gate() { return refused }
        return promptAndSave(Result { try capture() })
    }

    /// Call on main: gate locally, capture off-main, then prompt/write/complete on mainExecutor. Reject
    /// unfinished rounds, including an open prompt, without invoking completion.
    @discardableResult
    public func runAsync(completion: @escaping (SavePresetOutcome) -> Void) -> Bool {
        guard round.begin() else {
            log?.write("[preset] action=save result=skip detail=in-flight")
            return false
        }
        if let refused = gate() {
            round.end()
            completion(refused)
            return true
        }
        round.capture({ [capture] in Result { try capture() } },
                      process: { [self] in promptAndSave($0) },
                      completion: completion)
        return true
    }

    /// Defensive availability gate; UI actions should already be disabled.
    private func gate() -> SavePresetOutcome? {
        let state = availability()
        guard state == .available else {
            log?.write("[preset] action=save result=skip detail=unavailable=\(state)")
            return .unavailable(state)
        }
        return nil
    }

    /// Classify capture, then prompt and write on main. Restore/mirroring discovered after the gate is
    /// unavailable; capture errors notify.
    private func promptAndSave(_ result: Result<LayoutCapture, Error>) -> SavePresetOutcome {
        let captured: LayoutCapture
        switch LayoutCaptureCheck.check(result, action: "save", log: log, localization: localization) {
        case .captured(let value): captured = value
        case .unavailable(let state): return .unavailable(state)
        case .failed(let reason): return fail(reason)
        }
        var defaultName = nameFormatter.string(from: now())
        var message: String?
        // Retry duplicate/empty names using the entered value until saved or cancelled (spec §4.1).
        while let name = prompt.promptPresetName(defaultName: defaultName, message: message) {
            do {
                let preset = try store.addPreset(name: name, snapshot: captured.snapshot, topology: captured.topology)
                return .saved(name: preset.name, topologyKey: captured.topology.identity.key)
            } catch PresetStoreError.duplicateName(let existing) {
                message = localization.format("error.duplicate", table: "Presets", existing)
            } catch PresetStoreError.emptyName {
                message = localization.text("error.empty", table: "Presets")
            } catch PresetStoreError.mirrored {
                return .unavailable(.mirrored)
            } catch {
                log?.write("[preset] action=save result=fail detail=write-failed error=\(String(describing: error))")
                return fail(localization.format("error.write", table: "Presets", LayoutCaptureCheck.describe(error, localization: localization)))
            }
            defaultName = name
        }
        log?.write("[preset] action=save result=cancelled")
        return .cancelled
    }

    private func fail(_ reason: String) -> SavePresetOutcome {
        log?.write("[preset] action=save result=fail detail=operation-failed")
        notifier?.deliver(title: localization.text("error.save", table: "Presets"), body: reason)
        return .failed(reason)
    }

}

extension RuntimeAssembly {
    /// Assemble with the shared store, Space adapter, exclusive session and deferred geometry. Capture
    /// excludes this app's windows; readiness comes from the monitor, restore activity from the
    /// session, mirroring from live topology.
    public static func makeSavePresetFlow(gatedBy monitor: PermissionMonitor,
                                          store: PresetStore,
                                          spaces: SpaceProviding?,
                                          session: SkyLightSession,
                                          deferredGeometry: DeferredGeometryPort? = nil,
                                          prompt: PresetNamePrompting = AlertPresetNamePrompt(),
                                          notifier: SystemNotifying? = nil,
                                          log: LogWriting? = nil,
                                          isMirrored: @escaping () -> Bool = { ObservedTopology.current().isMirrored })
        -> SavePresetFlow {
        SavePresetFlow(store: store,
                       capture: makeLayoutCapture(spaces: spaces, session: session,
                                                  deferredGeometry: deferredGeometry, log: log),
                       prompt: prompt,
                       isReady: { [monitor] in monitor.status.isReady },
                       isMirrored: isMirrored,
                       isRestoring: { session.shouldYield },
                       notifier: notifier,
                       log: log)
    }
}

/// Production NSAlert with a text field; activate the menu-bar agent first so the prompt appears in front.
public final class AlertPresetNamePrompt: PresetNamePrompting {
    private let localization: Localization
    public init(localization: Localization = L10n.current) { self.localization = localization }

    public func promptPresetName(defaultName: String, message: String?) -> String? {
        let alert = NSAlert()
        alert.messageText = localization.text("save.title", table: "Presets")
        alert.informativeText = message ?? localization.text("save.note", table: "Presets")
        alert.alertStyle = message == nil ? .informational : .warning
        alert.addButton(withTitle: localization.text("save", table: "Presets"))
        alert.addButton(withTitle: localization.text("cancel", table: "Presets"))
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 240, height: 24))
        field.stringValue = defaultName
        alert.accessoryView = field
        alert.window.initialFirstResponder = field
        NSApp.activate(ignoringOtherApps: true)
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue
    }
}
