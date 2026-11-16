import Core
import Foundation
import SpaceAdapter

// Read-only capability probes for bridge (L2), fullscreen (L3) and minimized windows (L4). Stable
// diagnostic fields remain English; human explanations follow the selected language.

enum Probe {
    static var usage: String { DebugPresentation.usage("probe", arguments: "") }

    static func run(_ args: [String]) -> Int32 {
        guard args.isEmpty else { print(usage); return 2 }
        let adapter = SpaceAdapter(log: ConsoleLogSink.shared)
        for p in adapter.probeLayers() {
            print(DebugPresentation.probe(p))
        }
        return 0
    }
}
