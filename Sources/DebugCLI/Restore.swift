import Core
import Foundation
import RestoreEngine
import SnapshotEngine
import SpaceAdapter

// Restore a named Preset from the current Display Arrangement. Save an Undo Snapshot, run one
// best-effort restore, then record the last-restored Preset even if individual entries failed.
// Structured logs go to stdout. Exit codes: 0 complete without failures; 1 aborted, failed or mirrored;
// 2 invalid usage or missing Preset.

enum Restore {
    static var usage: String { DebugPresentation.usage("restore", arguments: " <preset-name>") }

    static func run(_ args: [String]) -> Int32 {
        guard args.count == 1 else {
            print(usage)
            return 2
        }
        let topology = ObservedTopology.current()
        guard !topology.isMirrored else {
            print("FAIL: " + debugText("restoreMirrored"))
            return 1
        }
        let log = ConsoleLogSink.shared
        let store = PresetStore(directory: PresetStore.defaultDirectory, log: log)
        let key = topology.identity.key
        guard let preset = lookupPreset(named: args[0], topologyKey: key, store: store) else { return 2 }
        print("restore: " + debugText("restorePreset", preset.name) + " id=\(preset.id) topology=\(key)")
        let engine = RestoreEngine(
            store: store,
            spaces: SpaceAdapterBridge(SpaceAdapter(log: log)),
            log: log)
        do {
            let report = try engine.restore(snapshot: preset.snapshot)
            do {
                try store.recordRestored(presetID: preset.id, topologyKey: key)
            } catch {
                print("WARN: " + debugText("recordFailed", DebugPresentation.error(error)))
            }
            print(DebugPresentation.completion("restore", ok: report.okCount, skip: report.skipCount,
                                               fail: report.failCount, matched: report.matchedCount,
                                               untouched: report.untouchedLiveCount))
            if let undo = report.undoSnapshotURL {
                print("undo=\(undo.path)")
            }
            return report.failCount == 0 ? 0 : 1
        } catch let error as RestoreEngineError {
            print("FAIL: " + DebugPresentation.error(error))
            return 1
        } catch {
            print("FAIL: " + DebugPresentation.error(error))
            return 1
        }
    }
}
