import Localization
import Core
import Foundation
import SnapshotEngine

// Shared save/overwrite capture support: availability, one-shot snapshot assembly excluding this app's
// windows, result classification, two executors and an in-flight guard (display-presets 03/07).

/// Capture availability shared by save and overwrite (spec §4.3).
public enum LayoutCaptureAvailability: Equatable {
    case available
    /// Both required permissions are not yet ready.
    case notReady
    /// At least one display belongs to a mirrored set (spec §3.3).
    case mirrored
    /// Restore or undo is in progress.
    case restoring
}

/// Capture result: a writable layout or a terminal decision.
enum LayoutCaptureCheck {
    case captured(LayoutCapture)
    /// Restore/mirroring discovered after the initial gate; defend even if UI actions should already be disabled.
    case unavailable(LayoutCaptureAvailability)
    /// Capture failure with a localized explanation.
    case failed(String)

    /// - action: Stable diagnostic action field: save or overwrite.
    static func check(_ result: Result<LayoutCapture, Error>, action: String, log: LogWriting?, localization: Localization = L10n.current) -> LayoutCaptureCheck {
        switch result {
        case .failure(SnapshotCaptureError.restoreInProgress):
            log?.write("[preset] action=\(action) result=skip detail=unavailable=restoring")
            return .unavailable(.restoring)
        case .failure(let error):
            log?.write("[preset] action=\(action) result=fail detail=capture-failed error=\(String(describing: error))")
            return .failed(localization.format("error.capture", table: "Presets", describe(error, localization: localization)))
        case .success(let captured) where captured.topology.isMirrored:
            log?.write("[preset] action=\(action) result=skip detail=unavailable=mirrored")
            return .unavailable(.mirrored)
        case .success(let captured):
            return .captured(captured)
        }
    }

    static func describe(_ error: Error, localization: Localization = L10n.current) -> String {
        switch error as? SnapshotCaptureError {
        case .noActiveDisplay?: return localization.text("capture.noDisplay", table: "Presets")
        case .topologyChangedWhileComposing?: return localization.text("capture.changed", table: "Presets")
        case .restoreInProgress?: return localization.text("capture.restoring", table: "Presets")
        case nil: return (error as? PresetStoreError)?.message(localization: localization) ?? String(describing: error)
        }
    }
}

/// Run capture off the main thread: SLS/AX reads may take seconds for unresponsive apps. Process dialogs,
/// writes and completion on mainExecutor. Call this coordinator only on the main thread.
final class CaptureRound {
    private let captureExecutor: (@escaping () -> Void) -> Void
    private let mainExecutor: (@escaping () -> Void) -> Void
    /// One accepted capture/process round; read and write only on the main thread.
    private var isRunning = false

    init(captureExecutor: @escaping (@escaping () -> Void) -> Void,
         mainExecutor: @escaping (@escaping () -> Void) -> Void) {
        self.captureExecutor = captureExecutor
        self.mainExecutor = mainExecutor
    }

    /// Begin a round; reject an unfinished round without calling completion. The caller records an
    /// in-flight diagnostic.
    func begin() -> Bool {
        guard !isRunning else { return false }
        isRunning = true
        return true
    }

    /// End a round before capture, after a gate refusal or cancelled confirmation.
    func end() {
        isRunning = false
    }

    /// Capture off the main thread, process on mainExecutor while retaining the in-flight guard, then
    /// end the round before completion.
    func capture<Outcome>(_ capture: @escaping () -> Result<LayoutCapture, Error>,
                          process: @escaping (Result<LayoutCapture, Error>) -> Outcome,
                          completion: @escaping (Outcome) -> Void) {
        captureExecutor { [self] in
            let captured = capture()
            mainExecutor { [self] in
                let outcome = process(captured)
                isRunning = false
                completion(outcome)
            }
        }
    }
}

extension RuntimeAssembly {
    /// Shared SnapshotEngine assembly uses the same Space provider, exclusive session and deferred
    /// geometry as restore. Exclude this app's windows, including its open main window.
    static func makeLayoutCapture(spaces: SpaceProviding?,
                                  session: SkyLightSession,
                                  deferredGeometry: DeferredGeometryPort?,
                                  log: LogWriting?) -> () throws -> LayoutCapture {
        let engine = SnapshotEngine(spaces: spaces, log: log, deferredGeometry: deferredGeometry, session: session)
        return layoutCapture(excludingWindowsOf: Bundle.main.bundleIdentifier) { try engine.capture() }
    }

    /// Remove windows owned by ownBundleID; nil disables filtering. Preserve topology data.
    static func layoutCapture(excludingWindowsOf ownBundleID: String?,
                              _ capture: @escaping () throws -> LayoutCapture) -> () throws -> LayoutCapture {
        guard let ownBundleID else { return capture }
        return {
            let captured = try capture()
            var snapshot = captured.snapshot
            snapshot.windows.removeAll { $0.bundleID == ownBundleID }
            return LayoutCapture(snapshot: snapshot, topology: captured.topology)
        }
    }
}
