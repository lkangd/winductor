import Core
import Foundation
import SnapshotEngine
import SpaceAdapter

// Capture once and save a Preset under the captured Display Arrangement. --name selects its name; the
// default uses the same regional date format as SavePresetFlow. --out atomically writes an additional
// snapshot file for VerifyCLI. Exit codes: 0 saved; 1 capture/write failure; 2 invalid usage, duplicate
// or empty name.

enum SnapshotNow {
    static var usage: String { DebugPresentation.usage("snapshot-now", arguments: " [--name <name>] [--out <file>]") }

    static func run(_ args: [String]) -> Int32 {
        var name: String?
        var outPath: String?
        var i = args.startIndex
        while i < args.endIndex {
            guard args.indices.contains(i + 1) else { print(usage); return 2 }
            switch args[i] {
            case "--name": name = args[i + 1]
            case "--out": outPath = args[i + 1]
            default: print(usage); return 2
            }
            i += 2
        }

        let log = FileLogSink(directory: SnapshotStore.defaultLogDirectory, fileName: "debug-snapshot.log")
        let engine = SnapshotEngine(spaces: SpaceAdapter(log: log), log: log)

        _ = CGWindowListEnumerator().sample()  // Warm up the window-server connection before timing capture.
        let t0 = DispatchTime.now()
        let capture: LayoutCapture
        do {
            capture = try engine.capture()
        } catch {
            print("snapshot=<" + debugText("captureAbsent") + "> " + DebugPresentation.error(error))
            return 1
        }
        let ms = Double(DispatchTime.now().uptimeNanoseconds - t0.uptimeNanoseconds) / 1_000_000
        let snapshot = capture.snapshot
        print("capture=\(String(format: "%.2f", ms)) ms topology-key=\(capture.topology.identity.key) "
            + "mirrored=\(capture.topology.isMirrored)")
        print("snapshot version=\(snapshot.version) displays=\(snapshot.topology.count) "
            + "spaces=\(snapshot.spaces.count) windows=\(snapshot.windows.count)")

        if let outPath {
            let url = URL(fileURLWithPath: outPath)
            do {
                try SnapshotStore.atomicWrite(try snapshot.encoded(), to: url)
                // Validate through the same decoder used by VerifyCLI.
                _ = try Snapshot.decode(from: Data(contentsOf: url))
                print("out=\(url.path) parse=ok")
            } catch {
                print("out=FAIL " + DebugPresentation.error(error))
                return 1
            }
        }

        let store = PresetStore(directory: PresetStore.defaultDirectory, log: log)
        do {
            let preset = try store.addPreset(name: name ?? defaultName(), snapshot: snapshot,
                                             topology: capture.topology)
            print(DebugPresentation.presetSaved(name: preset.name, id: preset.id, isAuto: preset.isAuto,
                                                topology: capture.topology.identity.key))
            return 0
        } catch let error as PresetStoreError {
            print("FAIL: " + DebugPresentation.error(error))
            switch error {
            case .duplicateName:
                print(debugText("changeName"))
                return 2
            case .emptyName: return 2
            default: return 1
            }
        } catch {
            print("FAIL: " + debugText("saveFailed", DebugPresentation.error(error)))
            return 1
        }
    }

    /// Use the same regional default-name formatter as the Save Preset dialog.
    private static func defaultName() -> String {
        PresetDateFormat.defaultName.formatter().string(from: Date())
    }
}
