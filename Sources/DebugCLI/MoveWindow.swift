import AXFacade
import Core
import Foundation
import SpaceAdapter

// Bridge move command: move-window <wid> <displayUUID|dispIdx> <spaceIdx>. Indices match list-spaces.
// Before/after state and RESULT markers remain stable for diagnostic scripts.

enum MoveWindow {
    static var usage: String { DebugPresentation.usage("move-window", arguments: " <wid> <displayUUID|dispIdx> <spaceIdx>") }

    static func run(_ args: [String]) -> Int32 {
        guard args.count == 3, let wid = UInt32(args[0]), let targetSpaceIndex = Int(args[2]) else {
            print(usage)
            return 2
        }
        // Numeric display arguments are zero-based indices; Space indices are one-based.
        let displayArg = args[1]
        let adapter = SpaceAdapter(log: ConsoleLogSink.shared)
        do {
            let entries = try adapter.managedSpaces()
            var displayOrder: [String] = []
            for e in entries where !displayOrder.contains(e.displayUUID) { displayOrder.append(e.displayUUID) }
            let targetDisplay: String
            if let dispIdx = Int(displayArg) {
                guard displayOrder.indices.contains(dispIdx) else {
                    print("FAIL: " + debugText("displayIndex", String(dispIdx), String(displayOrder.count)))
                    return 1
                }
                targetDisplay = displayOrder[dispIdx]
            } else {
                guard displayOrder.contains(displayArg) else {
                    print("FAIL: " + debugText("displayUnknown", displayArg))
                    return 1
                }
                targetDisplay = displayArg
            }
            guard let target = entries.first(where: { $0.displayUUID == targetDisplay && $0.index == targetSpaceIndex }) else {
                print("FAIL: " + debugText("spaceMissing", targetDisplay, String(targetSpaceIndex)))
                return 1
            }
            let kindDescription = DebugPresentation.spaceKind(target.kind)
            print("target: display uuid=\(targetDisplay) space #\(target.index) id64=\(target.spaceID) kind=\(kindDescription)")
            print("before: wid=\(wid) spaces=\(try adapter.spaceIDs(windowID: wid)) disp=\(try adapter.displayUUID(windowID: wid) ?? "?") \(axFrameLine(wid))")
            guard adapter.isLayerAvailable(.bridge) else {
                print("RESULT: refused — " + debugText("bridgeUnavailable", adapter.probeLayer(.bridge).detail))
                return 1
            }
            let moved = try adapter.moveWindowsToSpace(windowIDs: [wid], spaceID: target.spaceID)
            print("after:  wid=\(wid) spaces=\(try adapter.spaceIDs(windowID: wid)) disp=\(try adapter.displayUUID(windowID: wid) ?? "?") \(axFrameLine(wid))")
            print(DebugPresentation.moveResult(moved: moved))
            return moved ? 0 : 1
        } catch let error as SpaceAdapterError {
            print("FAIL: " + DebugPresentation.error(error))
            return 1
        } catch {
            print("FAIL: " + DebugPresentation.error(error))
            return 1
        }
    }

    /// Read-only AX geometry/state snapshot; absent elements report the stable ax=unseen marker.
    private static func axFrameLine(_ wid: UInt32) -> String {
        guard let el = AXFacade.findWindow(withWindowID: wid) else { return "ax=unseen" }
        let pos = (try? AXFacade.position(of: el)).map { "(\(Int($0.x)),\(Int($0.y)))" } ?? "?"
        let size = (try? AXFacade.size(of: el)).map { "\(Int($0.width))×\(Int($0.height))" } ?? "?"
        let min = (try? AXFacade.isMinimized(of: el)) ?? false
        let fs = (try? AXFacade.isFullScreen(of: el)) ?? false
        return "ax=pos=\(pos) size=\(size) min=\(min ? "Y" : "n") fs=\(fs ? "Y" : "n")"
    }
}
