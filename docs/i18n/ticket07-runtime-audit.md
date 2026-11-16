# Ticket 07 runtime English audit

## Scope and coverage

Started at `336642a`, then merged integration `287bbaa`. The worker worktree had no `.codegraph/`; no indexing was performed. Shell, Swift, and Python access were verified. The exact residual inventory below was claimed in the root issue before edits. Every other tracked Swift source/test belongs to an explicit feature owner in `.scratch/i18n/ownership.md`; an all-file comparison found no unassigned Swift files. Localization infrastructure belongs to 01; Presets to 02; Restore to 03; Menubar/application shell to 04; DebugCLI to 05; VerifyCLI/Core Verify to 06; render harnesses to 13.

All 658 original Han-containing lines were reviewed. Comments, documentation comments, and fixed test explanations were translated semantically, including historical ticket references, operating bounds, no-op behavior, and warning details. Existing English diagnostics, machine keys, serialized values, API names, and external details remain unchanged. Production code is comment-only except the approved display-name fallback below. Test assertions/fixtures remain unchanged except the added localization behavior test and translated diagnostic strings. `git diff --check` passed. Source comparison with comments removed found only the approved fallback change; test comparison found only diagnostic string changes outside its new test.

## Approved localized fallback and routed findings

Coordinator approved adding `Runtime.strings` in en, zh-Hans, and zh-Hant for `display.fallback`: `Display %@`, `屏幕 %@`, `螢幕 %@`. The coordinator independently reviewed Traditional Chinese against the glossary and accepted `螢幕 %@`.

`Displays.localizedName(for:localization:nameProvider:)` defaults to `L10n.current` and native external-name lookup. An injected provider replaces native lookup for deterministic callers/tests. External names pass through verbatim; only a missing name uses the translated fallback. The CG display ID is a technical identifier interpolated with `String(id)`, independent of regional number formatting. Existing stored display names remain data; topology identity is unaffected. Ticket 13 must include the Runtime table in its coverage audit.

Existing `SpaceAdapter.LayerProbe.detail` contains English technical diagnostic explanations, and `SpaceAdapterError` carries technical associated detail. This was routed to the coordinator for 04/05 presentation auditing. `SpaceKind.name` retains stable `user`, `fullscreen`, and `?kind=<n>` values. No diagnostic identifiers were localized or renamed here.

## Preserved exclusions

- ConservativeMatchTests: Chinese window titles represent user/application data, including old/new/renamed/mismatched titles.
- SchemaTests: original spec JSON title `邮件`, its expected round trip, and mixed-language `Neovim — 抽象` remain intact.
- TopologyIdentityTests: external built-in display names and legacy JSON names remain intact. New multilingual fallback expectations and `外接螢幕 — Studio` are intentional localization/data-preservation fixtures.
- Generated build/cache output, frozen evidence, and original third-party material were excluded. No such files were part of the claimed 32-file inventory.

## Verification

Prose-only changes used existing tests, per the TDD skill; no artificial English-content assertions were added. The approved presentation change used red → green: new public-boundary test first failed compilation because localization/nameProvider arguments were absent, then passed with implementation/resources.

Command (worktree-local build/cache paths):

```sh
CLANG_MODULE_CACHE_PATH="$PWD/build/ticket07/clang-cache" \
SWIFTPM_MODULECACHE_OVERRIDE="$PWD/build/ticket07/module-cache" \
swift test --disable-sandbox --scratch-path build/ticket07/swift \
  --filter 'CoreTests|SnapshotEngineTests|SpaceAdapterBoundedMoveTests|AXWindowIndexTests'
```

Result: 137 tests passed, 0 failed, 0 skipped (Core 112, SnapshotEngine 18, selected adapter/AX tests 7). Unselected test bundles reporting zero selected cases are not counted as evidence. The new name test covers three explicit languages, an ar_EG region, stable numeric ID, and preserved external names. Initial default-cache execution failed sandbox access; rerunning with local module caches produced the meaningful red and green results. Logs: `build/ticket07/red.log`, `red-local-cache.log`, `focused.log`; preserved copies under root `.scratch/i18n/evidence/ticket07/`.

No full GUI suite, render_1x, render_2x, or actual-device acceptance was run; those remain ticket 13/14 responsibilities, not claimed passes. Git commits/merges disable hooks only per invocation to avoid unplanned concurrent GUI suites, as required by the worker protocol.

## Exact owned inventory

- `Sources/AXFacade/AXFacade.swift`
- `Sources/Core/ConservativeMatch.swift`
- `Sources/Core/LiveWindowLocator.swift`
- `Sources/Core/LiveWindowSet.swift`
- `Sources/Core/Schema.swift`
- `Sources/Core/Seams.swift`
- `Sources/Core/SkyLightSession.swift`
- `Sources/Core/SnapshotStore.swift`
- `Sources/Core/StructuredLog.swift`
- `Sources/Core/TopologyIdentity.swift`
- `Sources/Core/TopologyScreensLive.swift`
- `Sources/Core/UserDesktopMapping.swift`
- `Sources/Core/WindowSampling.swift`
- `Sources/SnapshotEngine/MinimalAXReader.swift`
- `Sources/SnapshotEngine/SnapshotComposer.swift`
- `Sources/SnapshotEngine/SnapshotEngine.swift`
- `Sources/SpaceAdapter/MinimizedDirectMove.swift`
- `Sources/SpaceAdapter/SpaceAdapter.swift`
- `Tests/CoreTests/ConservativeMatchTests.swift`
- `Tests/CoreTests/LiveWindowLocatorTests.swift`
- `Tests/CoreTests/LiveWindowSetTests.swift`
- `Tests/CoreTests/SchemaTests.swift`
- `Tests/CoreTests/SkyLightSessionTests.swift`
- `Tests/CoreTests/SnapshotStoreTests.swift`
- `Tests/CoreTests/SpaceKindTests.swift`
- `Tests/CoreTests/StructuredLogTests.swift`
- `Tests/CoreTests/TestSupport.swift`
- `Tests/CoreTests/TopologyIdentityTests.swift`
- `Tests/CoreTests/WindowSamplingTests.swift`
- `Tests/SnapshotEngineTests/Fakes.swift`
- `Tests/SnapshotEngineTests/SnapshotComposerTests.swift`
- `Tests/SnapshotEngineTests/SnapshotEngineTests.swift`
- `Sources/Localization/Resources/en.lproj/Runtime.strings` (approved addition)
- `Sources/Localization/Resources/zh-Hans.lproj/Runtime.strings` (approved addition)
- `Sources/Localization/Resources/zh-Hant.lproj/Runtime.strings` (approved addition)
- `docs/i18n/ticket07-runtime-audit.md` (this record)
