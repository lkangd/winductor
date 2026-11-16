import Core
import Foundation
import RestoreEngine

// Simulate restoring a named Preset against a display/Space/live-window fixture. The pipeline writes
// its Undo Snapshot to a temporary directory and never moves real windows or updates the last-restored
// record. Presets are looked up under the fixture topology unless --topology overrides it. Exit codes:
// 0 no failed entries; 1 pipeline failure; 2 invalid usage, fixture or Preset.

enum SimulateRestore {
    static var usage: String { DebugPresentation.usage("simulate-restore", arguments: " <preset-name> <fixture.json> [--topology <topology-key>]") }

    static func run(_ args: [String]) -> Int32 {
        var positional: [String] = []
        var topologyKey: String?
        var i = args.startIndex
        while i < args.endIndex {
            if args[i] == "--topology" {
                guard args.indices.contains(i + 1) else { print(usage); return 2 }
                topologyKey = args[i + 1]
                i += 2
            } else {
                positional.append(args[i])
                i += 1
            }
        }
        guard positional.count == 2 else {
            print(usage)
            return 2
        }
        let presetName = positional[0]
        let fixtureURL = URL(fileURLWithPath: positional[1])
        guard FileManager.default.fileExists(atPath: fixtureURL.path) else {
            print("FAIL: " + debugText("fixtureMissing", fixtureURL.path))
            return 2
        }

        let fixture: SimulatedTopologyFixture
        do {
            fixture = try JSONDecoder().decode(SimulatedTopologyFixture.self, from: Data(contentsOf: fixtureURL))
        } catch {
            print("FAIL: " + debugText("fixtureParse", DebugPresentation.error(error)))
            return 2
        }

        let key = topologyKey ?? fixture.topologyIdentity.key
        guard let preset = lookupPreset(named: presetName,
                                        topologyKey: key,
                                        store: PresetStore(directory: PresetStore.defaultDirectory)) else {
            return 2
        }
        let snapshot = preset.snapshot

        let log = ConsoleLogSink.shared
        let storeDir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("simulate-restore-\(UUID().uuidString)")
        print("simulate-restore: " + debugText("simulation", storeDir.path))
        print(debugText("restorePreset", preset.name) + " id=\(preset.id) topology=\(key)"
            + (topologyKey == nil ? " " + debugText("fixtureTopology") : ""))
        print("fixture: displays=\(fixture.displays.count) spaces=\(fixture.spaces.count) windows=\(fixture.windows.count)")

        do {
            let (report, actions) = try SimulatedRestore.run(
                snapshot: snapshot, fixture: fixture, log: log, storeDirectory: storeDir)
            print(DebugPresentation.completion("simulate-restore", ok: report.okCount, skip: report.skipCount,
                                               fail: report.failCount, matched: report.matchedCount,
                                               untouched: report.untouchedLiveCount))
            print(debugText("actions") + ": bridge=\(actions.bridgeMoves.count) directMinimized=\(actions.minimizedDirectMoves.count) "
                + "geometry=\(actions.geometryWrites.count) fullscreen=\(actions.fullscreenSets.count) "
                + "minimize=\(actions.minimizeSets.count)")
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
