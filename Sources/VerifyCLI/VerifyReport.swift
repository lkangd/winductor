import Core
import Foundation
import Localization

/// Pure production rendering, shared by the executable and deterministic fixtures.
struct VerifyReport {
    let localization: Localization
    private func text(_ key: String) -> String { localization.text(key, table: "VerifyCLI") }

    func lines(snapshot: Snapshot, baselineLabel: String, topologyKey: String, displayCount: Int,
               cgWindowCount: Int, axWindowCount: Int, slsAvailable: Bool,
               results: [VerifyEntryResult], liveWindows: [LiveWindow],
               displayUUIDByWindowID: [UInt32: String], spaceEntryByWindowID: [UInt32: SpaceEntry]) -> [String] {
        var output: [String] = []
        func emit(_ line: String) { output.append(line) }
        let liveByWindowID = Dictionary(liveWindows.map { ($0.cgWindowID, $0) }, uniquingKeysWith: { a, _ in a })

        // Render the existing verdicts without changing their order or meaning.
        let dateFormatter = ISO8601DateFormatter()
        emit("== VerifyCLI \(text("reportTitle")) ==")
        emit("\(text("baseline")): \(baselineLabel)")
        emit("  version=\(snapshot.version) capturedAt=\(dateFormatter.string(from: snapshot.capturedAt)) "
            + "displays=\(snapshot.topology.count) spaces=\(snapshot.spaces.count) windows=\(snapshot.windows.count)")
        emit("\(text("live")): \(text("arrangement")) key=\(topologyKey) \(text("display"))=\(displayCount) "
            + "CG \(text("windows"))(layer0)=\(cgWindowCount) AX \(text("pairs"))=\(axWindowCount) \(text("matchedCandidates"))=\(liveWindows.count)")
        emit("\(text("permissions")): \(text("accessibility"))=✓ \(text("screenRecording"))=✓  Space \(text("ownership"))=\(slsAvailable ? "\(spaceEntryByWindowID.count) \(text("queryableWindows"))" : text("noSLS"))")
        emit(String(repeating: "-", count: 72))

        var pass = 0, fail = 0, skip = 0
        for result in results {
            let s = result.snapshotIndex
            let snapshotWindow = snapshot.windows[s]
            let live = result.liveWindowID.flatMap { liveByWindowID[$0] }
            let widText = live.map { "  wid=\($0.cgWindowID)" } ?? "      "
            let head = "#\(s)\(widText)  app=\(pad(snapshotWindow.bundleID, 24)) \(text("title"))=「\(snapshotWindow.title)」"
            switch result.verdict {
            case .skip(let reason):
                skip += 1
                let note = live.map { titleNote(result, snapshotWindow, $0) } ?? ""
                emit("SKIP  \(head)\(note)  \(text("reason"))=\(skipReasonText(reason))")
            case .pass:
                pass += 1
                guard let live else { continue }
                let screenName = snapshot.topology.first(where: { $0.uuid == snapshotWindow.displayUUID })?.localizedName
                var extra = ""
                if let screenName { extra += "  \(text("display"))=\(screenName)\(result.displayMatched == nil ? text("unverifiable") : " ✓")" }
                if result.spaceMatched != nil {
                    extra += "  Space=#\(result.expectedSpaceIndex ?? snapshotWindow.spaceIndex)\(spaceMappingNote(result, snapshotWindow)) ✓"
                } else {
                    extra += "  Space=\(text("noSLS"))"
                }
                emit("PASS  \(head)\(titleNote(result, snapshotWindow, live))  geoΔ=\(String(format: "%.6f", result.geometryDelta ?? 0))\(extra)")
            case .fail(let reasons):
                fail += 1
                guard let live else { continue }
                let screenName = snapshot.topology.first(where: { $0.uuid == snapshotWindow.displayUUID })?.localizedName
                emit("FAIL  \(head)\(titleNote(result, snapshotWindow, live))  \(text("reason"))=\(reasons.joined(separator: ","))（\(reasons.map { text("failure." + $0) }.joined(separator: "; "))）")
                emit("      \(text("expected"))=\(geoString(snapshotWindow)) \(text("actual"))=(\(String(format: "%.4f", live.x)),\(String(format: "%.4f", live.y)),\(String(format: "%.4f", live.w)),\(String(format: "%.4f", live.h)))")
                if result.displayMatched == false, let screenName {
                    emit("      \(text("displayOwnership")): \(text("expected"))=\(screenName)(\(snapshotWindow.displayUUID)) \(text("actual"))=\(displayUUIDByWindowID[live.cgWindowID] ?? "?")")
                }
                if result.spaceMatched == false {
                    let expectedText = result.expectedSpaceIndex.map { "#\($0)\(spaceMappingNote(result, snapshotWindow))" }
                        ?? text("noTargetDesktop")
                    emit("      Space \(text("ownership")): \(text("expected"))=\(expectedText) \(text("actual"))=#\(spaceEntryByWindowID[live.cgWindowID]?.index ?? -1)")
                }
            }
        }

        emit(String(repeating: "-", count: 72))
        let matchedLive = Set(results.compactMap(\.liveWindowID))
        let unmatchedLive = liveWindows.filter { !matchedLive.contains($0.cgWindowID) }
        emit("\(text("outsideSnapshot")): \(localization.number(Double(unmatchedLive.count)))")
        for live in unmatchedLive.prefix(5) {
            emit("  · wid=\(live.cgWindowID) app=\(live.bundleID) \(text("title"))=「\(live.title)」")
        }
        if unmatchedLive.count > 5 {
            emit("  … \(text("remaining")) \(localization.number(Double(unmatchedLive.count - 5))) \(text("omitted"))")
        }
        emit("\(text("summary")) \(text("snapshotEntries")) \(snapshot.windows.count) = PASS \(pass) + FAIL \(fail) + SKIP \(skip)")
        return output
    }
    /// Preserve stable SKIP codes while translating their explanations.
    private func skipReasonText(_ reason: String) -> String {
        switch reason {
        case "unmatched": return "unmatched（\(text("unmatched"))）"
        case "app-not-running": return "app-not-running（\(text("app-not-running"))）"
        case "minimized-entry-L4": return "minimized-entry-L4（\(text("minimized-entry-L4"))）"
        case "live-minimized": return "live-minimized（\(text("live-minimized"))）"
        default: return reason
        }
    }

    private func titleNote(_ result: VerifyEntryResult, _ snapshotWindow: SnapshotWindow, _ live: LiveWindow) -> String {
        result.viaGeometryFallback ? "（\(text("fallback"))「\(snapshotWindow.title)」→「\(live.title)」）" : ""
    }

    /// Show the original snapshot index when desktop mapping changes the target.
    private func spaceMappingNote(_ result: VerifyEntryResult, _ snapshotWindow: SnapshotWindow) -> String {
        guard let expected = result.expectedSpaceIndex, expected != snapshotWindow.spaceIndex else { return "" }
        return "(\(text("snapshot"))#\(snapshotWindow.spaceIndex))"
    }

    private func pad(_ s: String, _ n: Int) -> String {
        s.count >= n ? s : s + String(repeating: " ", count: n - s.count)
    }
    private func geoString(_ s: SnapshotWindow) -> String {
        "(\(String(format: "%.4f", s.x)),\(String(format: "%.4f", s.y)),\(String(format: "%.4f", s.w)),\(String(format: "%.4f", s.h)))"
    }

}
