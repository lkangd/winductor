# Ticket 02: Preset localization checkpoint

Implementation provides 101 equivalent Presets resource keys in English, Simplified Chinese and Taiwanese Traditional Chinese. User names, aliases, external app/display/window names, keys and persistence schemas remain data. Regional dates and numbers are separate from message language; generated default names become persisted data after submission. English quantities distinguish one from other (including zero); Chinese forms use their own wording.

## Public presentation contract

- `PresetDisplaySummary`, `PresetTotals` and `SpaceShortage` expose `text(localization:)`; existing `.text` properties resolve the startup language.
- `PresetDetail.make`, `PresetListing.render`, `TopologyNaming.title`, `DisplayArrangementLayout.layout`, `MainWindowState.make`, `GeneralPageState.make`, `PresetManagerState.make`, and the `MainWindowModel`, `PresetManagerModel`, `SavePresetFlow`, `OverwritePresetFlow` initializers accept `localization:` defaulting to `L10n.current`.
- `PresetDateFormat.formatter(timeZone:locale:)` formats both dates using medium date/short time styles with the region. Its legacy raw values remain source compatible; they no longer control presentation.
- `PresetStoreError.message(localization:)` localizes user explanations while leaving enum diagnostics from `String(describing:)` intact. External error details remain verbatim. Capture/write diagnostics use fixed English classifications separately from notification text.
- `PresetLocalization` stores an immutable language identifier and the actual regional `Locale` for equatable value states. No test mutates `L10n.current` or real shared preferences.
- `SelectedTopologyState.autoRestoreNote(localization:)`, `PresetManagerState.noTopologyText(localization:)`, and `GeneralPageState.permissionDotHelp(granted:localization:)` support explicit presentation tests while keeping existing production conveniences.

## Verification

Five sequential red/green slices cover plural/region summaries, detail/name preservation and regional dates, sidebar/save validation, resolution formatting, and localized store errors with stable diagnostics. Each red log records a missing API failure; green logs record actual XCTest success. The initial sandbox cache failure is environmental and is not red evidence. Tests use the worktree-local module cache and `swift test --disable-sandbox`.

The latest scoped run before integration passed **133 tests**: 93 MenubarKit and 40 Core, including eight non-window MainWindowModel tests. The scope exercises save/overwrite gates, cancellation, validation/retry, rename/delete, stored data, preview/commit/discard and all-language model presentation. It excludes native window-host acceptance and rendering. Logs: `.worktrees/i18n-02/build/ticket02/{slice1-red,slice1-green,slice2-red,slice3-red,slice3-green,slice4-red,slice5-red,slice5-green,final-scoped}.log`. `slice3-green` includes the successful second slice after normalizing Foundation's narrow no-break space in the independent US expected date.

`resource-audit.txt` verifies 101 unique keys per language, identical key sets/interpolation signatures, no Chinese source prose, and English comments in every assigned test. Intentional multilingual fixture data and expected translations remain. The coordinator independently reviewed all Traditional Chinese wording, including the later mirrored-display error. The final alias resource adds localized punctuation only.

## Acceptance boundaries

- `unit`: scoped pass; final integrated rerun is recorded in the root ticket.
- `render_1x`, `render_2x`: **not_verified**. An attempted `ArrangementLabelsTests` render returned Vision `nilError`; no visual pass is claimed. OCR normalization accepts regional grouping separators without changing expected pixel values. Ticket 13 owns serial rendering, light/dark, long-label/minimum-window review and the shared MainWindowRenderHarness assertions.
- `manual_acceptance`: **not_verified**, reserved for ticket 14 and explicit user/device confirmation.
- Ticket 04 owns `AlertPresetManagerDialogs` in MainWindowController and the actual sidebar/header helpers in MainWindowStyle. Those dialogs/chrome complete the cross-ticket user flow; they were not edited here.
- MainWindowModel's ticket 01 language-preference/restart hooks remain intact. GeneralPage itself remains ticket 04 ownership; GeneralPageState is localized here through the Presets table.

## Exact source/test/resource inventory

- `Sources/Core/PresetDateFormat.swift`
- `Sources/Core/PresetDetail.swift`
- `Sources/Core/PresetEditing.swift`
- `Sources/Core/PresetListing.swift`
- `Sources/Core/PresetStore.swift`
- `Sources/Core/PresetSummary.swift`
- `Sources/MenubarKit/DisplayArrangementLayout.swift`
- `Sources/MenubarKit/LayoutCaptureSupport.swift`
- `Sources/MenubarKit/MainWindowModel.swift`
- `Sources/MenubarKit/MainWindowState.swift`
- `Sources/MenubarKit/MainWindowView.swift`
- `Sources/MenubarKit/OverwritePresetFlow.swift`
- `Sources/MenubarKit/PresetAppDrag.swift`
- `Sources/MenubarKit/PresetDetailView.swift`
- `Sources/MenubarKit/PresetDragSession.swift`
- `Sources/MenubarKit/PresetManagerModel.swift`
- `Sources/MenubarKit/PresetManagerState.swift`
- `Sources/MenubarKit/SavePresetFlow.swift`
- `Sources/MenubarKit/TopologyPage.swift`
- `Tests/CoreTests/PresetDetailTests.swift`
- `Tests/CoreTests/PresetListingTests.swift`
- `Tests/CoreTests/PresetStoreTests.swift`
- `Tests/CoreTests/PresetSummaryTests.swift`
- `Tests/MenubarKitTests/ArrangementLabelsTests.swift`
- `Tests/MenubarKitTests/DisplayArrangementLayoutTests.swift`
- `Tests/MenubarKitTests/MainWindowModelTests.swift`
- `Tests/MenubarKitTests/MainWindowStateTests.swift`
- `Tests/MenubarKitTests/OverwritePresetFlowTests.swift`
- `Tests/MenubarKitTests/PresetManagerModelTests.swift`
- `Tests/MenubarKitTests/PresetManagerStateTests.swift`
- `Tests/MenubarKitTests/SavePresetFlowTests.swift`
- `Sources/Localization/Resources/en.lproj/Presets.strings`
- `Sources/Localization/Resources/zh-Hans.lproj/Presets.strings`
- `Sources/Localization/Resources/zh-Hant.lproj/Presets.strings`
