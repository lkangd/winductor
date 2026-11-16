# Ticket 03: Restore and Undo localization

Implementation complete on `codex/i18n-03`, based on integration `336642ac7cb4a33c294d96b708737ca61742864b`. The root issue remains claimed while acceptance is pending tickets 13/14. The coordinator accepted this implementation as a technical dependency for tickets 05/06/13.

## Behavior and boundaries

- Added 37 equivalent Restore resource keys in English, Simplified Chinese, and Taiwanese Traditional Chinese. Counts use the injected region's number formatter; English count labels avoid singular/plural ambiguity.
- Localized completion/failure notices, degraded-feature explanations, fullscreen guidance, Two-stage Undo, all six RestoreEngineError cases, all five manual rejection reasons, automatic Restore headlines, and prompt/notice actions. Prompt summaries and shortages use ticket 02's injected presentation APIs.
- Preserved preset/display names and external technical details. Engine error enum descriptions remain stable for diagnostics; `message(localization:)` is the user-facing API. TriggerChain logs its error independently and writes an English notification title.
- Existing property/call defaults use immutable `L10n.current`; tests explicitly inject Localization and do not mutate singleton preferences.
- Kept matching, recovery, cancellation, deadline, degraded-layer, and Undo semantics. Cancelled rounds still suppress completion notices and reevaluate topology; no new cancellation notification was introduced.
- Long action labels switch to a vertical equal-width button stack when a horizontal row would exceed the fixed popover content width. Native control titles provide accessible button names; no separate tooltip text exists in these owned views.
- Translated all 798 original comment blocks, inline comments, and fixed test diagnostics in the owned inventory. Remaining Chinese test strings are translation expectations or preserved fixture/user/external data.

## Verification

Commands used local `CLANG_MODULE_CACHE_PATH` and `SWIFTPM_MODULECACHE_OVERRIDE` at `build/module-cache`, with `swift test --disable-sandbox`. No production defaults were changed. Tests ran outside hooks; commit/merge commands disable hooks per-call to avoid unplanned concurrent GUI suites.

- Public-seam red/green cycles: completion notice, engine error explanations, LastRestoreUndo notifications, prompt/notice actions, automatic headline, TriggerChain diagnostic separation, manual rejection, and prompt summary language injection. Logs: `build/i18n03/{red,green}-*.log`.
- `focused-2.log`: RestoreEngine target 149 tests passed, zero failures; Menubar subset had 60 tests with one stale expected degradation term. Corrected the expectation to the approved Desktop terminology.
- `green-degrade-wording.log`: affected degradation notification test passed.
- After merging ticket 02, `green-summary.log`: all 61 owned Menubar tests passed, zero failures. All test targets compiled. Other targets reporting zero tests under this filter are not counted as passing test coverage.
- Static resource audit: 37 keys and compatible format signatures in each of en/zh-Hans/zh-Hant. `git diff --check` passed. Owned runtime Swift files contain no CJK prose.
- Existing Swift concurrency warnings and sandboxed user-cache warnings remain; no test failure was hidden. The initial unsandboxed-cache attempt failed before compiling tests; red evidence uses the corrected local-cache invocation.
- Traditional Chinese wording independently reviewed by the coordinator, including 還原/復原, 預設組合, 視窗, 螢幕, and two-stage instructions. Updated degradation text to user-facing features and position/size wording in all languages.

## Acceptance still pending

`unit`: scoped pass above. `render_1x`: not_verified. `render_2x`: not_verified. `manual_acceptance`: not_verified. Tickets 13/14 must review light/dark popovers, long preset/display names, vertical English/Traditional action rows, notifications, accessibility, and actual Two-stage Undo on the tested build/device. No native render harness or actual-device acceptance was run by this worker. No full repository suite was run; ticket 13 owns serial integration verification.

## Exclusive inventory

- `Sources/RestoreEngine/DeferredGeometry.swift`
- `Sources/RestoreEngine/RestoreEngine.swift`
- `Sources/RestoreEngine/RestoreNotice.swift`
- `Sources/RestoreEngine/RestoreSeams.swift`
- `Sources/RestoreEngine/Simulation.swift`
- `Sources/RestoreEngine/TriggerChain.swift`
- `Tests/RestoreEngineTests/AXWindowIndexTests.swift`
- `Tests/RestoreEngineTests/DeferredGeometryTests.swift`
- `Tests/RestoreEngineTests/Fakes.swift`
- `Tests/RestoreEngineTests/LiveStateNoOpTests.swift`
- `Tests/RestoreEngineTests/LiveWindowSetRestoreTests.swift`
- `Tests/RestoreEngineTests/RestoreEngineTests.swift`
- `Tests/RestoreEngineTests/SimulationTests.swift`
- `Tests/RestoreEngineTests/SpaceAdapterBoundedMoveTests.swift`
- `Tests/RestoreEngineTests/SpaceTargetingTests.swift`
- `Tests/RestoreEngineTests/TriggerChainTests.swift`
- `Tests/RestoreEngineTests/UndoTests.swift`
- `Sources/MenubarKit/LastRestoreUndo.swift`
- `Tests/MenubarKitTests/LastRestoreUndoTests.swift`
- `Sources/MenubarKit/MenuRestoreCoordinator.swift`
- `Tests/MenubarKitTests/MenuRestoreCoordinatorTests.swift`
- `Sources/MenubarKit/RestorePopoverCoordinator.swift`
- `Tests/MenubarKitTests/RestorePopoverCoordinatorTests.swift`
- `Sources/MenubarKit/RestorePopoverModel.swift`
- `Tests/MenubarKitTests/RestorePopoverModelTests.swift`
- `Sources/MenubarKit/RestorePopoverView.swift`
- `Tests/MenubarKitTests/RestorePopoverViewTests.swift`
- `Sources/Localization/Resources/en.lproj/Restore.strings`
- `Sources/Localization/Resources/zh-Hans.lproj/Restore.strings`
- `Sources/Localization/Resources/zh-Hant.lproj/Restore.strings`
