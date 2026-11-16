# Ticket 11: Preset/UI history and handoff English audit

Implementation worktree: `.worktrees/i18n-11`, branch `codex/i18n-11`. Initial integration ancestry: `266f4ba` fast-forwarded to `19d0df9` before edits. This is a prose-only migration; it does not alter product behavior or reinterpret historical acceptance.

## Inventory and provenance

Translated 51 maintained Markdown documents: 19 Display Presets specifications/issues, 14 UI-refactor specifications/issues/archived decision documents, 16 handoffs, and two historical todo documents. All are ignored local documents; only this audit is tracked. Existing handoffs remain under `docs/handoffs/`; no documents moved, so no link relocation was needed. A filename scan of `.scratch` found no additional maintained handoff: the matching integration handoff under cleanup-backups is frozen evidence.

The rejected notification helper ADR is authored historical decision prose, not a generated report or fixed-range snapshot. It was translated at its existing archived location. Its original choice and consequences remain historical; later handoffs still explicitly record rejection/removal. Its archived executable sources, tests, compiled application, and signatures were not modified.

Exact owned inventory:

- `.scratch/display-presets/issues/01-topology-identity.md`
- `.scratch/display-presets/issues/02-preset-store.md`
- `.scratch/display-presets/issues/03-manual-save.md`
- `.scratch/display-presets/issues/04-trigger-chain-presets.md`
- `.scratch/display-presets/issues/05-restore-prompt-popover.md`
- `.scratch/display-presets/issues/06-menu-status-line.md`
- `.scratch/display-presets/issues/07-preset-manager-window.md`
- `.scratch/display-presets/issues/08-preset-detail.md`
- `.scratch/display-presets/issues/09-cli-tooling.md`
- `.scratch/display-presets/issues/10-final-acceptance.md`
- `.scratch/display-presets/issues/11-window-set-hygiene.md`
- `.scratch/display-presets/issues/12-space-targeting.md`
- `.scratch/display-presets/issues/13-manager-overwrite-button.md`
- `.scratch/display-presets/issues/14-auto-restore-notice-visual.md`
- `.scratch/display-presets/issues/15-verify-space-ordinal.md`
- `.scratch/display-presets/issues/16-l4-minimized-latency.md`
- `.scratch/display-presets/issues/17-fullscreen-and-minimized-noop.md`
- `.scratch/display-presets/issues/18-fullscreen-frame-before-entering.md`
- `.scratch/display-presets/spec.md`
- `.scratch/ui-refactor/issues/01-brand-assets.md`
- `.scratch/ui-refactor/issues/02-menubar-icon.md`
- `.scratch/ui-refactor/issues/03-main-window-shell.md`
- `.scratch/ui-refactor/issues/04-topology-page.md`
- `.scratch/ui-refactor/issues/05-permission-window.md`
- `.scratch/ui-refactor/issues/06-glossary-and-cleanup.md`
- `.scratch/ui-refactor/issues/07-final-acceptance.md`
- `.scratch/ui-refactor/issues/08-icon-transparent-and-conforming.md`
- `.scratch/ui-refactor/issues/09-permission-window-polish.md`
- `.scratch/ui-refactor/issues/10-main-window-header.md`
- `.scratch/ui-refactor/issues/11-menu-open-double-reload.md`
- `.scratch/ui-refactor/issues/12-render-1x-stability.md`
- `.scratch/ui-refactor/rejected-notification-helper/docs/adr/0003-isolate-system-notification-identity.md`
- `.scratch/ui-refactor/spec.md`
- `docs/handoffs/2026-11-05-developer-id-distribution.md`
- `docs/handoffs/2026-11-09-ui-acceptance-followup.md`
- `docs/handoffs/2026-11-09-ui-refactor-implementation.md`
- `docs/handoffs/2026-11-09-ui-refactor-kickoff.md`
- `docs/handoffs/2026-11-09-ui-refactor-polish-acceptance.md`
- `docs/handoffs/2026-11-10-notification-registration-investigation.md`
- `docs/handoffs/2026-11-10-ui-button-centering.md`
- `docs/handoffs/2026-11-10-ui-header-border-notification-record-check.md`
- `docs/handoffs/2026-11-10-ui-main-merge-cleanup.md`
- `docs/handoffs/2026-11-10-ui-refactor-acceptance-round3.md`
- `docs/handoffs/2026-11-12-undo-interface-acceptance.md`
- `docs/handoffs/2026-11-12-undo-interface-session-handoff.md`
- `docs/handoffs/2026-11-15-211446-notion-fullscreen-restoration.md`
- `docs/handoffs/2026-11-16-preset-management-wrapup.md`
- `docs/handoffs/mac-app-store-api-policy-research.md`
- `docs/handoffs/menubar-menu-refresh.md`
- `docs/todos/acceptance-issue.md`
- `docs/todos/index.md`

## Exclusions and preservation

234 other files under the inventoried collections were hashed and left byte-identical. These include the entire `premerge-review/` fixed-range evidence/snapshot/reports, `cleanup-backups/` (including the historical integration handoff and prototype Git bundle), notification preference backups and raw JSON/error reports, rejected-helper source/tests/compiled assets, the separately owned notification inspection script, and the two todo reference PNGs. The complete path/hash/size inventory is in `.scratch/i18n/evidence/ticket11/inventory.json`.

Original window-restorer history belongs to ticket 10 and was not rewritten. Current runtime/tooling/internal/public documentation belongs to other tickets. User changes to `skills-lock.json`, `.agents/skills/stageshow/`, and `.claude/skills` were not touched.

## Coverage and checks

- All 51 files translated; no omitted owned document.
- Every original backtick-delimited inline literal is retained, including commands, paths, identifiers, commit messages and their occurrence counts.
- All issue `Status:` and `Blocked by:` values and all checkbox states/order are unchanged. Historical resolved issues with unchecked template items remain that way.
- All original Markdown link destinations and counted build/commit/time/version numeric literals are retained.
- Excluded-file SHA-256 comparison: 234/234 unchanged.
- 48 lines retain Chinese only as historical UI diagrams/labels, preserved user/preset data, exact user confirmation, commit-message text, or command placeholders. English explanations accompany those contexts; the exact path/line inventory is in `retained-literals.json`.
- No new unit tests were created for prose. No Swift, GUI, or device suite was run; this ticket claims document verification only. Existing historical unit/render/manual results are preserved, including failures, skips, pending states, and the distinction between automated `not_verified` and later user confirmation.

## References and pre-existing limitations

No link destination changed or new missing target was introduced. Literal reference coverage was checked against the originals. `pre-existing-references.json` records 78 candidate references unavailable as root/document-relative paths; many are intentionally branch names, bundle-relative paths, artifact-relative names, or old worktree locations rather than broken links. They are not reported as 78 broken links.

Known historical references include deleted `../winductor-wt/integration` and prototype worktrees, old `Sources/MenubarKit/PresetManagerView.swift`, external `winductor-wt/notes/` artifacts, temporary `/tmp` reports, and source line numbers tied to old builds. These were preserved because the handoffs record earlier repository states; newer handoffs already explain the deleted integration/prototype paths and retained bundle. Frozen paths and evidence were never rewritten to make reference checks appear green. Apple source URLs in the historical policy research are unchanged; this ticket translates the supplied research and does not revalidate its dated legal/API assessment.

## Evidence and delivery

Local evidence directory: `.scratch/i18n/evidence/ticket11/`.

- `before/`: original copies of all owned documents.
- `after/`, `after-hashes.json`: completed copies and SHA-256/size manifest.
- `inventory.json`: owned originals and excluded-file hashes.
- `translation.patch`: complete before/after unified diff.
- `content-checks.json`, `verification.json`: per-file literal/link/checklist/status checks and aggregate result.
- `retained-literals.json`, `pre-existing-references.json`: language exceptions and reference candidates.
- `verify.py`: reproducible migration verification used before publishing.

Before copying documents back, root originals were checked against their initial hashes to detect concurrent changes. Only the 51 owned completed files were copied to their original root paths. Git checkpoint/merge hooks are disabled per invocation as directed by integration coordination; document checks run independently, and full integration verification belongs to ticket 13. No permanent hook configuration changed.
