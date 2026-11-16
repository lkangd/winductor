import Localization
import Foundation

L10n.initialize()

// This read-only probe also verifies resources in a relocated application bundle.
if LocalizationProbe.isInvocation(Array(CommandLine.arguments.dropFirst())) {
    print("\(L10n.current.language.rawValue): \(L10n.tr("title", table: "Language"))")
    print(Localization.resources.bundleURL.path)
    exit(0)
}

// Register and dispatch commands; each subcommand owns its implementation.

let registry: [String: (run: ([String]) -> Int32, usage: String)] = [
    "list-presets": (ListPresets.run, ListPresets.usage),
    "list-spaces": (ListSpaces.run, ListSpaces.usage),
    "move-window": (MoveWindow.run, MoveWindow.usage),
    "probe": (Probe.run, Probe.usage),
    "restore": (Restore.run, Restore.usage),
    "simulate-restore": (SimulateRestore.run, SimulateRestore.usage),
    "snapshot-now": (SnapshotNow.run, SnapshotNow.usage),
    "undo": (Undo.run, Undo.usage),
]

let args = Array(CommandLine.arguments.dropFirst())
guard let command = args.first, let entry = registry[command] else {
    // Missing or unknown commands and help list all registered command usage.
    let help = args.first.map { ["help", "--help", "-h"].contains($0) } ?? false
    print(help ? L10n.tr("debugHelp", table: "Language") : debugText("missingCommand"))
    for name in registry.keys.sorted() { print("  \(registry[name]!.usage)") }
    exit(help ? 0 : 2)
}
exit(entry.run(Array(args.dropFirst())))
