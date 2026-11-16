# Ticket 12: public documentation in three languages

Added the first public README as an English primary entry point, with equivalent Simplified Chinese and independently written Taiwanese Traditional Chinese versions. Each language links to the other two. No runtime behavior or internal guide was changed. The coordinator independently reviewed the Traditional Chinese and public behavior claims; the final text incorporates that review.

## Inventory

Owned tracked files:

- `README.md`
- `README.zh-Hans.md`
- `README.zh-Hant.md`
- `docs/i18n/ticket12-public-documentation.md` (this English audit)

There was no root README or separate maintained public user guide at the baseline. The README now contains the getting-started and usage guide, so there is no additional public guide to keep in sync. The tracked Markdown inventory is retained in the evidence directory. `docs/signing.md` is an internal development/distribution guide owned by ticket 09; all versions link to it with an explicit English-language annotation. Glossary/ADRs/agent guides, historical requirements and handoffs, executable-prototype notes, plugin/skill instructions, generated material, and frozen review evidence retain their existing ownership/exclusions.

## Content correspondence

All three versions contain the same five sections and the same commands, requirements, permissions, operational limits, language rules, and diagnostic contract:

1. macOS 15+, source-build prerequisites, signing identity, exact app build/output/launch commands.
2. Accessibility and Screen Recording purposes, Not Ready behavior, permission restart and app/system language distinction.
3. Manual save/restore, one Auto Preset per arrangement, Restore Prompt, no continuous capture or startup restore, arrangement matching, mirrored-display restriction, conservative restoration and one-level/two-stage Undo.
4. Four language choices, saved preference and restart, ordered system matching, script-first Chinese rules, regions, default Chinese and English fallback, Taiwanese Traditional Chinese, shared app/CLI preference, independent regional formatting and preserved saved/external names.
5. Local data/log folders, CLI help/list commands, stable machine output, verifier baseline and exit-code meaning.

Language matching tables have six equivalent rule rows. Two shell blocks (five command lines) are identical across versions. Translations retain the distinction between Restore/還原 and Undo/復原. The Traditional Chinese prose was drafted directly using Taiwanese terms including 預設組合、螢幕、視窗、儲存、設定、檔案夾、終端機 and 處理程序; it was not produced by character conversion.

## Verification and source evidence

Initial worktree ancestry was `303e9b5`; integration updates `f6f4791` (shell) and `b578416` (DebugCLI) were merged before verification. Commands and claims were checked against Makefile, Package.swift, Scripts/make-app.sh, both CLI entry points/dispatch, Localization.swift, GeneralPage, PermissionGuideState, current Language/Shell/Presets resources, TriggerChain startup behavior, GLOSSARY.md, ADRs 0001/0002, and the merged feature audits.

- Nine local Markdown destinations exist; reciprocal language targets match the exact filenames.
- The command blocks, section count, list steps, matching-table rows, machine literals, and exit-code coverage agree across all versions. Semantic equivalence was reviewed paragraph by paragraph.
- Independent coordinator review caught the temporary Dock icon shown while MainWindowController displays the Main Window; corrected all three versions and used 圖示 in Traditional Chinese. Quoted UI labels were compared with all three language resource tables. This caught and corrected Simplified Chinese `授权引导…` and `在访达中显示` before delivery.
- `make -n app debug ARGS=help` confirmed the build and CLI target dispatch without signing, launching, or changing the user's app.
- Compiled and ran `swift run --disable-sandbox DebugCLI help` and `swift run --disable-sandbox VerifyCLI --help`: both exited 0. Builds used worktree-local module caches. `list-presets` dispatch was checked in source; it was not run against user data. No restore/save/undo command was run.
- `git diff --check` passed. No artificial prose tests or runtime test suite were added/run for this documentation-only change.

Evidence is preserved under root `.scratch/i18n/evidence/ticket12/`, including the reproducible document checker, content-checks JSON, final README copies, tracked inventory, make dry-run, CLI help, and build logs. These are document/command checks, not unit, native-render, or actual-device acceptance.

## Integration checks for tickets 13 and 14

No screenshot is embedded or claimed as evidence. Ticket 13 must compare the final build's menu labels, General language/restart choices, permission guide and direct navigation (including different app/system languages), Save Current Layout, overwrite, Auto Restore, and Undo labels with the three READMEs. Check the three languages in light/dark appearances and at minimum window sizes using the integration render workflow. Any later screenshot should identify language, build, appearance, and scale rather than reuse an old untranslated capture.

At this checkpoint, ticket 06's full VerifyCLI translation is not yet merged: the help command works, but most help text remains Chinese in the current executable. The README describes the approved final integrated behavior, not a claim that ticket 06 already passed. Ticket 13 must reconcile this with the delivered verifier and recheck all public claims after remaining migrations. `render_1x`, `render_2x`, and `manual_acceptance` remain **not_verified** here; ticket 14 requires explicit user confirmation tied to the tested build/device.

Git commit/merge hooks are disabled per invocation as directed by integration coordination; checks run separately and no persistent hook configuration is changed.
