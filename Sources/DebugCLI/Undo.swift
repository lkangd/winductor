import Core
import Foundation
import RestoreEngine
import SpaceAdapter

// Undo the last restore using the current arrangement’s undo.json (spec §§6.3, 7.4, 8.6). Fullscreen
// entries require two stages: skip and prompt, then finish geometry after the user exits fullscreen.
// Missing/corrupt Undo Snapshots disable the command safely; the engine quarantines corrupt files. Undo
// retains the snapshot for idempotent repetition until the next Restore. Exit codes: 0 no failed
// entries; 1 pipeline failure; 2 unavailable Undo Snapshot or invalid usage.

enum Undo {
    static var usage: String { DebugPresentation.usage("undo", arguments: "") }

    static func run(_ args: [String]) -> Int32 {
        guard args.isEmpty else {
            print(usage)
            return 2
        }
        let log = ConsoleLogSink.shared
        let store = PresetStore(directory: PresetStore.defaultDirectory, log: log)
        let engine = RestoreEngine(
            store: store,
            spaces: SpaceAdapterBridge(SpaceAdapter(log: log)),
            log: log)
        do {
            let report = try engine.undo()
            print(DebugPresentation.completion("undo", ok: report.okCount, skip: report.skipCount,
                                               fail: report.failCount, matched: report.matchedCount,
                                               untouched: report.untouchedLiveCount))
            if let text = report.twoStageNotificationText {
                print(text)
            }
            return report.failCount == 0 ? 0 : 1
        } catch let error as RestoreEngineError {
            print("FAIL: " + DebugPresentation.error(error))
            switch error {
            case .undoSnapshotMissing, .undoSnapshotCorrupt: return 2
            default: return 1
            }
        } catch {
            print("FAIL: " + DebugPresentation.error(error))
            return 1
        }
    }
}
