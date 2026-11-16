import Core
import Foundation

// Shared DebugCLI support. ConsoleLogSink preserves English structured diagnostic lines on stdout (spec
// §§10.2, 10.4). Preset lookup preserves names and lists alternatives on failure.

final class ConsoleLogSink: LogWriting {
    static let shared = ConsoleLogSink()
    private init() {}
    func write(_ line: String) { print(line) }
}

func lookupPreset(named name: String, topologyKey: String, store: PresetStore) -> Preset? {
    let topology = store.topology(key: topologyKey)
    if let preset = topology?.preset(named: name) { return preset }
    let available = topology?.presets.map { "「\($0.name)」" }.joined(separator: " ") ?? ""
    print("FAIL: " + debugText("presetMissing", topologyKey, name, available.isEmpty ? debugText("none") : available))
    return nil
}
