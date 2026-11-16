import Core
import Foundation
import SpaceAdapter

// Read-only per-display Space listing. Display indices follow first occurrence in
// SLSCopyManagedDisplaySpaces; Space indices start at one. Stable fields include UUID, id64, kind and
// CURRENT.

enum ListSpaces {
    static var usage: String { DebugPresentation.usage("list-spaces", arguments: "") }

    static func run(_ args: [String]) -> Int32 {
        guard args.isEmpty else { print(usage); return 2 }
        let adapter = SpaceAdapter(log: ConsoleLogSink.shared)
        do {
            let spaces = try adapter.managedSpaces()
            let current = try adapter.currentSpaceIDs()
            var order: [String] = []
            var byDisplay: [String: [SpaceEntry]] = [:]
            for entry in spaces {
                if byDisplay[entry.displayUUID] == nil {
                    order.append(entry.displayUUID)
                    byDisplay[entry.displayUUID] = []
                }
                byDisplay[entry.displayUUID]?.append(entry)
            }
            for (dispIdx, uuid) in order.enumerated() {
                let cur = current[uuid].map(String.init) ?? "?"
                print("display #\(dispIdx) uuid=\(uuid) current=\(cur)")
                for entry in byDisplay[uuid] ?? [] {
                    let kindDescription = DebugPresentation.spaceKind(entry.kind)
                    let marker = current[uuid] == entry.spaceID ? "  <== CURRENT" : ""
                    print("  space #\(entry.index) id64=\(entry.spaceID) kind=\(kindDescription)\(marker)")
                }
            }
            return 0
        } catch {
            print("FAIL list-spaces: " + DebugPresentation.error(error))
            return 1
        }
    }
}
