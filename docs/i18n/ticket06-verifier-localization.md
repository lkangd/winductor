# Ticket 06: Verifier localization

Implementation baseline: `303e9b5` on `codex/i18n-06`. The worker worktree is `.worktrees/i18n-06`; the root tracker is `.scratch/i18n/issues/06-verifier-cli.md`.

## Owned inventory

- `Sources/Core/VerifyBaseline.swift`, `Sources/Core/VerifyComparer.swift`.
- `Sources/VerifyCLI/main.swift`, approved new pure production renderer `Sources/VerifyCLI/VerifyReport.swift`.
- `Sources/Localization/Resources/{en,zh-Hans,zh-Hant}.lproj/VerifyCLI.strings`.
- `Tests/CoreTests/VerifyBaselineTests.swift`, `Tests/RestoreEngineTests/VerifyComparerTests.swift`, approved `Tests/VerifyCLITests/{VerifyProcessTests,VerifyReportTests}.swift`.
- `Package.swift`: only the approved VerifyCLITests target addition; preserve the separately owned DebugCLITests target during integration.
- This audit, ticket 06 tracker and evidence artifacts.

## Behavior

Help, usage and baseline errors, snapshot-load explanations, permission guidance, per-entry explanations and summaries follow the startup language. Baseline errors carry structured English-named reasons and expose an injectable localized message. `VerifyReport` renders production results with an explicit `Localization`; comparison and matching remain language independent.

PASS/FAIL/SKIP, reason codes, options, technical fields (`version`, `capturedAt`, `displays`, `spaces`, `windows`, `key`, `id`, `savedAt`, `wid`, `app`, `geoΔ`, `Space`, `found`, `supported`), row ordering and exit semantics remain stable. Technical numeric/date fields retain their existing serialization. Names, titles, paths and external error details pass through unchanged. Permission guidance provides direct settings URLs rather than translated system-navigation paths.

Owned comments and test explanations are English. Chinese text remaining in test sources is intentional user-data or translation fixtures. Independent Traditional Chinese review by the coordinator accepted the Taiwanese terminology; Chinese help labels were localized following review. The too-new-version explanation was checked against the actual `found > supported` schema guard.

## Scoped evidence

`build/ticket06/final-scoped.log`: 19 tests passed, zero failures or skips: VerifyBaselineTests 7, VerifyComparerTests 9, VerifyReportTests 2, VerifyProcessTests 1. Command:

```sh
CLANG_MODULE_CACHE_PATH="$PWD/.build/module-cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/module-cache" \
swift test --disable-sandbox \
  --filter 'VerifyBaselineTests|VerifyComparerTests|VerifyReportTests|VerifyProcessTests'
```

The subprocess test persists only a UUID-named preference domain, removes it afterward, and runs only help, malformed arguments and the read-only localization probe. It checks all three explicit preferences and deterministic ordered Follow System languages via process argument defaults. The final scoped run used sandbox escalation because sandboxed child processes could not read the isolated persisted domain; this was an environment constraint, not a passing test result.

`build/ticket06/red-baseline.log`, `red-report.log`, `red-process.log` retain the failing stages before implementation. Baseline and report initially failed at the missing injectable presentation seams; process help initially remained untranslated. `green-baseline.log`, `green-report.log`, `green-scoped.log` retain intermediate checks. `resource-audit.txt` confirms 57 matching, nonempty keys and compatible placeholder signatures across all three tables. `git diff --check` passed.

No live windows, real Presets, production preferences, GUI tests or actual-device acceptance were exercised. Cross-feature packaging and final automated/manual acceptance remain tickets 13/14. Per-call Git hooks are disabled for checkpoints/merges per coordination instructions; scoped checks above ran separately. No permanent hook configuration was changed.
