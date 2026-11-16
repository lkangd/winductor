# Ticket 04: menus, permissions, and application shell

Implementation covers the exclusive ticket 04 inventory in `.scratch/i18n/ownership.md`: 32 shell/app sources, 19 existing test/support files, and three new Shell tables. It preserves ticket 01's persisted language picker and ticket 02's state/model ownership. MainWindowController also supplies Preset rename/alias/delete dialogs. All owned source comments and fixed diagnostic text are English; test translations, saved-name fixtures, and external window titles intentionally remain multilingual.

## Presentation contract

- Menus, status counts, capability summaries, permission guidance, dialogs, and icon accessibility accept explicit `Localization` values. Production defaults to the startup snapshot. Existing properties remain convenience wrappers for callers.
- System Settings pane names use the system's **primary** preferred language independently of the saved app preference. An unsupported primary language uses English navigation hints, even when another supported language appears later in the list. This reflects the language of the system UI, rather than selecting the app's next supported language.
- macOS 27 labels were read directly from `/System/Library/ExtensionKit/Extensions/SecurityPrivacyExtension.appex/Contents/Resources/{Localizable,InfoPlist}.loctable` for en, zh_CN, and zh_TW. Earlier version branching and direct pane URLs are preserved. Traditional Chinese uses the official labels `裝置控制和資料取用`, `螢幕與系統錄音`, and `隱私權與安全性`.
- App-owned status labels use region-formatted numbers. English count labels use “Displays:” and “Presets:” to avoid singular/plural ambiguity. User preset names, arrangement aliases, external error strings, and IDs are passed through unchanged.
- MainWindowController's alert presenter is injectable so tests observe actual NSAlert content and button responses without displaying modal dialogs or changing shared preferences.
- Known capability layer names come from RestoreNoticeLayers with the requested language; raw SpaceAdapter technical probe details are not displayed. Unknown external layer labels remain verbatim.

## Verification

Eight behavior slices observed failing compilation for the missing injection API before implementing the behavior: system navigation, menus, permission state, region-formatted status, dialogs, Not Ready menus, reconfirmation, and capability summaries. A ninth slice covers icon accessibility. Logs named `red-*` and `green-*` are retained in the ticket evidence directory. Initial sandbox module-cache failure was environmental, not the red assertion; subsequent runs used a local module cache and `--disable-sandbox`.

The final owned scoped run executed **118 tests: 116 passed, 2 skipped, 0 failures**. The skips are existing packaged-brand checks requiring a supplied app. After expanding dialog cancellation/external-text assertions and adding a General state characterization, the targeted two-test run passed. Combined final coverage contains 119 unique tests, with the same two packaging skips. These are scoped unit results, not a full repository or packaged-app gate.

The General characterization exercises login-launch checked/unchecked and unavailable Undo with all three app languages, English system labels, and a preserved external folder name. Permission state covers both permissions on/off and both readiness histories in all three app languages. Existing window tests cover action gating and direct URLs; three-language menu tests verify callbacks, enabled states, automatic names, and Command-Q.

All **66 Shell keys** exist in English, Simplified Chinese, and Traditional Chinese with identical interpolation signatures. The coordinator independently reviewed the Traditional Chinese table and requested `視窗清單` in the screen-capture explanation; applied. No subsequent keys were added. `git diff --check` passed. No owned source contains untranslated Chinese literals or comments; Chinese test content is limited to intentional user-data fixtures and translation expectations.

Commands use `CLANG_MODULE_CACHE_PATH="$PWD/build/module-cache" SWIFTPM_MODULECACHE_OVERRIDE="$PWD/build/module-cache" swift test --disable-sandbox --filter ...`. Commit/merge hooks are disabled per invocation to avoid concurrently launching the full native suite; no global hook configuration changes.

## Layout and acceptance remainder

- NSMenu retains native intrinsic sizing and existing shortcuts, separators, enabled states, and action routing. Long preset names remain intact.
- General settings rows use ViewThatFits to fall back from a horizontal row to stacked controls at the minimum window width; this accommodates long system-language permission names.
- Permission names and navigation paths wrap, the trailing action column is 160pt, and Restart Now keeps its intrinsic size. The 580pt window continues sizing vertically from content. About release notes retain a shared text/symbol baseline. Sidebar labels retain their existing truncation/tooltips.
- `unit`: scoped pass with the two explicit packaging skips. `render_1x`, `render_2x`, and `manual_acceptance`: **not_verified**. Ticket 13 owns all render harness changes and must inspect English/Hans/Hant, light/dark, long menu labels, mismatched system/app languages, and minimum-window layouts. Ticket 14 requires user confirmation tied to a build/device.
- Integration adaptation in ticket 02-owned MainWindowStateTests: the OS-version label test must pass `preferredLanguages: ["zh-Hans"]` when retaining its existing Chinese expectations.
- Integration adaptation in ticket 03-owned MenuRestoreCoordinator: forward its injected localization into the two WiredMenuBuilder calls, StatusLineState.title, and CapabilityStatusLine.title. Production defaults remain correct; explicit forwarding is needed for deterministic injected coordinator tests.

## Exact inventory

- `Sources/MenubarKit/AboutPage.swift`
- `Sources/MenubarKit/ActionCarrier.swift`
- `Sources/MenubarKit/ApplicationIcons.swift`
- `Sources/MenubarKit/ApplicationNames.swift`
- `Sources/MenubarKit/BrandAssets.swift`
- `Sources/MenubarKit/CapabilityStatusLine.swift`
- `Sources/MenubarKit/FinderFolderOpener.swift`
- `Sources/MenubarKit/GeneralPage.swift`
- `Sources/MenubarKit/LoginItemService.swift`
- `Sources/MenubarKit/MainWindowController.swift`
- `Sources/MenubarKit/MainWindowStyle.swift`
- `Sources/MenubarKit/MenuBarIconAnimator.swift`
- `Sources/MenubarKit/MenuBarIconImages.swift`
- `Sources/MenubarKit/NotReadyGateCoordinator.swift`
- `Sources/MenubarKit/PermissionGuideState.swift`
- `Sources/MenubarKit/PermissionGuideView.swift`
- `Sources/MenubarKit/PermissionGuideWindow.swift`
- `Sources/MenubarKit/PermissionHeaderAlignment.swift`
- `Sources/MenubarKit/PermissionMonitor.swift`
- `Sources/MenubarKit/PlaceholderMenu.swift`
- `Sources/MenubarKit/RuntimeAssembly.swift`
- `Sources/MenubarKit/RuntimeBundle.swift`
- `Sources/MenubarKit/ScreenCaptureReconfirmGuide.swift`
- `Sources/MenubarKit/SingleInstanceGuard.swift`
- `Sources/MenubarKit/StatusItemController.swift`
- `Sources/MenubarKit/StatusLineState.swift`
- `Sources/MenubarKit/SystemNotifier.swift`
- `Sources/MenubarKit/SystemSettingsOpener.swift`
- `Sources/MenubarKit/SystemSettingsPaneNames.swift`
- `Sources/MenubarKit/TrafficLightPositioner.swift`
- `Sources/MenubarKit/WiredMenuBuilder.swift`
- `Sources/Winductor/AppDelegate.swift`
- `Tests/MenubarKitTests/AboutPageTests.swift`
- `Tests/MenubarKitTests/BrandAssetsTests.swift`
- `Tests/MenubarKitTests/CapabilityStatusLineTests.swift`
- `Tests/MenubarKitTests/GeneralActionTestSupport.swift`
- `Tests/MenubarKitTests/MainWindowStyleTests.swift`
- `Tests/MenubarKitTests/MenuBarIconAnimatorTests.swift`
- `Tests/MenubarKitTests/MenuBarIconImagesTests.swift`
- `Tests/MenubarKitTests/NotReadyGateCoordinatorTests.swift`
- `Tests/MenubarKitTests/PermissionGuideStateTests.swift`
- `Tests/MenubarKitTests/PermissionGuideWindowTests.swift`
- `Tests/MenubarKitTests/PermissionMonitorTests.swift`
- `Tests/MenubarKitTests/PlaceholderMenuTests.swift`
- `Tests/MenubarKitTests/ReadyMenuInjectionTests.swift`
- `Tests/MenubarKitTests/RuntimeAssemblyTests.swift`
- `Tests/MenubarKitTests/ScreenCaptureReconfirmGuideTests.swift`
- `Tests/MenubarKitTests/SingleInstanceGuardTests.swift`
- `Tests/MenubarKitTests/StatusLineStateTests.swift`
- `Tests/MenubarKitTests/SystemSettingsPaneNamesTests.swift`
- `Tests/MenubarKitTests/WiredMenuBuilderTests.swift`
- `Sources/Localization/Resources/en.lproj/Shell.strings`
- `Sources/Localization/Resources/zh-Hans.lproj/Shell.strings`
- `Sources/Localization/Resources/zh-Hant.lproj/Shell.strings`
- `docs/i18n/ticket04-shell-localization.md`
