import Core
import Foundation

// Read-only Preset library listing. Core.PresetListing marks the current arrangement, Auto Preset and
// last-restored Preset.

enum ListPresets {
    static var usage: String { DebugPresentation.usage("list-presets", arguments: "") }

    static func run(_ args: [String]) -> Int32 {
        guard args.isEmpty else { print(usage); return 2 }
        let store = PresetStore(directory: PresetStore.defaultDirectory)
        print(debugText("store", store.directory.path))
        print(PresetListing.render(store.topologies(), current: ObservedTopology.current()))
        return 0
    }
}
