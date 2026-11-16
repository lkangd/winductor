# Ticket 05: DebugCLI localization

All eight commands use the startup language established by ticket 01. The new DebugCLI table contains 45 equivalent keys in English, Simplified Chinese and Taiwanese Traditional Chinese. The coordinator independently reviewed the Traditional wording, including storage-location terminology and the action-specific mirrored-Restore message.

## Behavior and output contracts

Help lists every existing command and option with a localized explanation. Missing/unknown commands, argument usage, missing/malformed fixtures, Preset lookup, saved-Preset messages, restore/undo/simulation completion, action summaries, capture errors, and move/capability explanations follow the selected language. Preset listing and two-stage Undo continue to use their domain-owned localized presentation. PresetStoreError and RestoreEngineError use `message(localization:)`; the CLI locally presents SnapshotCaptureError, SnapshotSchemaError and SpaceAdapterError without changing their diagnostic descriptions.

Mixed output keeps these portions stable:

- Command/option names and usage invocation syntax, including `--localization-check` and its existing bootstrap behavior.
- `FAIL`, `WARN`, `RESULT: moved`, `RESULT: no-op`, `RESULT: refused`, `CURRENT`, `available`/`UNAVAILABLE`, `parse=ok`, and `out=FAIL` markers.
- Field names and values: `uuid`, `current`, `id64`, `kind`, `wid`, `spaces`, `disp`, `ax`, `pos`, `size`, `min`, `fs`, `reason`, `detail`, `id`, `auto`, `topology`, `topology-key`, `capture`, `mirrored`, `version`, `displays`, `windows`, `out`, `undo`, `ok`, `skip`, `fail`, `matched`, `untouched`, `bridge`, `directMinimized`, `geometry`, `fullscreen`, and `minimize`.
- Space kind identifiers `user`, `fullscreen`, and `?kind=<n>`; capability layer identifiers; technical probe details; English structured log lines. Localized descriptions are appended beside these diagnostics.
- ASCII numeric machine values, Boolean encodings, serialized schemas, stdout/stderr destinations, and exit codes. All existing command output remains on stdout.
- User Preset names, paths, display IDs and other externally supplied values; underlying external error descriptions remain verbatim.

Localized prose surrounds the stable fields. CLI command identifiers such as `restore`, diagnostic labels such as `before:`/`after:`, and units such as `ms` remain technical syntax. Placeholder names in usage are explanatory tokens, not new command arguments. The `snapshot=<…>` capture-failure explanation is localized while the `snapshot` key remains stable. Human-only version explanations use regional number formatting; machine counts intentionally do not.

## Verification

Approved seams: compiled CLI help/invalid-argument invocations, plus production pure presentation methods fed safe result/error/diagnostic fixtures. No fixture-only production command was added. The test target imports the executable module through one coordinator-approved Package.swift target addition.

Six DebugCLITests pass, including:

1. Three-language help with command/option preservation and empty stderr.
2. Three-language invalid arguments for all commands, unknown command, and missing fixture, with exit code 2 and preserved paths.
3. Completion/saved-Preset fixtures preserving numeric machine fields and Unicode/percent-containing user names.
4. Domain error presentation and verbatim external details.
5. Capability, Space kind, and move-result fixtures preserving status/identifier/technical details beside localized explanations.
6. Ordered system language matching with explicit script precedence, an explicit shared preference taking effect on the next invocation, and returning to Follow System in the same isolated preferences domain.

The tests write only UUID-named temporary preference domains through `WINDUCTOR_LANGUAGE_PREFERENCES_DOMAIN`, remove them afterward, and never mutate the production preference singleton. `-AppleLanguages` supplies process-local system-language fixtures. No test performs real window movement, snapshot capture, Preset writes, or live Undo. Tests that would otherwise require those operations use pure presentation fixtures instead.

Logs are under `.worktrees/i18n-05/build/ticket05/` and copied to root `.scratch/i18n/evidence/ticket05/`. `help-red.log` captures missing descriptions; `validation-red.log` captures untranslated validation; `results-red.log` and `diagnostics-red.log` capture the missing presentation API before implementation. `validation-green.log`, `results-green.log`, `diagnostics-green.log`, and `final-scoped.log` record passing slices (2, 4, 5, and 6 tests). The first `help-green.log` attempt failed because sandboxed preferences were not visible to subprocesses; it is not a pass. Subsequent process tests use approved escalation with isolated domains. The initial executable path lookup was also corrected to use the test bundle; it is not behavioral red evidence.

`resource-audit.txt` records 45 unique nonempty keys per language, identical key sets/interpolation signatures, and no Chinese source prose in owned CLI files. `git diff --check` passes. Scoped runs build all test targets but execute only DebugCLITests; zero-test reports from unrelated targets are not coverage. No full GUI suite or native rendering was run. CLI acceptance does not require a visual render; integrated app rendering/manual device evidence remains tickets 13/14.

Per-call Git hooks are disabled as instructed by coordination, avoiding unintended concurrent full GUI suites. Builds use worktree-local module caches.

## Owned inventory

- `Sources/DebugCLI/{ListPresets,ListSpaces,MoveWindow,Probe,Restore,SimulateRestore,SnapshotNow,Support,Undo,main}.swift`
- New `Sources/DebugCLI/Presentation.swift`
- New `Sources/Localization/Resources/{en,zh-Hans,zh-Hant}.lproj/DebugCLI.strings`
- New `Tests/DebugCLITests/DebugCLITests.swift`
- `Package.swift`: the DebugCLITests target only
- This audit, root issue completion record, and ticket-specific evidence artifacts
