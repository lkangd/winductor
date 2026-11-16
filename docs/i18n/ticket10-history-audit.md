# Ticket 10 historical-language audit

Translated the maintained original window-restorer history to English without changing its historical decisions or completion claims. Historical ticket 20 remains claimed; deferred physical-device checks remain deferred. Later decisions do not overwrite earlier research recommendations or conflicting evidence.

Baseline: `9f030320850298209ec712d5b88bab311866ac78`. Worker: `codex/i18n-10`; integration tip merged before checkpoint: `266f4ba`. These ignored documents were copied into the isolated worktree, translated, verified, and copied back to their original root paths. They are deliberately not force-added to Git.

## Inventory

38 translated Markdown documents under `.scratch/mac-window-layout-restorer/`:

- `implementation/10-report.md`
- `implementation/12-report.md`
- `implementation/13-report.md`
- `implementation/14-report.md`
- `implementation/15-report.md`
- `implementation/16-report.md`
- `implementation/17-report.md`
- `implementation/18-report.md`
- `implementation/19-report.md`
- `implementation/review-fixes-report.md`
- `issues/01-research-existing-tools.md`
- `issues/02-research-macos-api.md`
- `issues/03-grilling-restore-semantics.md`
- `issues/04-grilling-snapshot-model.md`
- `issues/05-prototype-feasibility-spike.md`
- `issues/06-grilling-spec-final.md`
- `issues/07-grilling-signing-approach.md`
- `issues/08-grilling-verification-plan.md`
- `issues/09-grilling-menubar-ui.md`
- `issues/10-scaffold-signing.md`
- `issues/11-schema-verify-skeleton.md`
- `issues/12-snapshot-engine.md`
- `issues/13-adapter-layer.md`
- `issues/14-restore-core-l1l2.md`
- `issues/15-restore-l3l4-fullscreen-minimized.md`
- `issues/16-undo-two-stage.md`
- `issues/17-trigger-chain-auto-restore.md`
- `issues/18-permission-not-ready.md`
- `issues/19-menubar-wiring.md`
- `issues/20-final-acceptance.md`
- `map.md`
- `research/01-existing-tools.md`
- `research/02-macos-api.md`
- `research/03-product-opportunities.md`
- `spec.md`
- `spike/README.md`
- `verification/replug-day-runbook.md`
- `verification/step1-verdict.md`

13 files excluded and verified byte-for-byte unchanged:

- `research/04-cgwindowlist-bench.swift` — ticket08 executable source.
- `spike/RESULTS.md` — frozen primary-evidence transcript.
- `spike/spike` — generated/frozen evidence.
- `spike/spike.swift` — ticket08 executable source.
- `verification/00-baseline-verify.txt` — generated/frozen evidence.
- `verification/01-preflight-verify.txt` — generated/frozen evidence.
- `verification/02-trigger-chain.txt` — generated/frozen evidence.
- `verification/03-verify-after-restore.txt` — generated/frozen evidence.
- `verification/04-verify-rerun.txt` — generated/frozen evidence.
- `verification/05-partial.txt` — generated/frozen evidence.
- `verification/09-regression-fix-evidence.txt` — generated/frozen evidence.
- `verification/a20-a21-a23-evidence.txt` — generated/frozen evidence.
- `verification/app-log-20261030.txt` — generated/frozen evidence.

`spike/RESULTS.md` explicitly identifies itself as a raw-output transcript and primary evidence, so its entire contents, including annotations, remain frozen. No handoffs or original third-party files were found within this collection. The two executable Swift sources belong to ticket 08.

## Verification

- Complete 51-file inventory captured before editing, with original SHA-256 hashes.
- All 38 translations preserve every original inline code literal, every Markdown link target (including repeated targets), and checkbox sequence. Machine triage states and dependencies retain their meaning; only human-language status explanations were translated.
- Original JSON schema example preserved. Code examples retain commands, APIs, identifiers, values, and protocol spellings; explanatory comments are English.
- All root copies match verified worker output. All 13 exclusions match their original hashes.
- Local Markdown destinations checked; all existing destinations remain available. Historical source line anchors are preserved, not retargeted to newer implementation lines. External links were preserved, not freshly researched.
- No runtime tests: this ticket changes historical prose only. Git hooks disabled for merge/commit at coordinator instruction because the tooling fixture environment was known to inherit Git metadata variables; this is not a runtime-test pass claim.

Remaining Chinese is limited to explained historical app/log/UI terminology, original command/file placeholders, the schema's external window title, and one pre-existing malformed URL suffix. The exact old terminology is necessary to understand the recorded glossary corrections. The malformed URL is preserved rather than silently changing a historical citation. No untranslated maintained narrative remains.

## Recoverable checkpoint

Root artifact directory: `.scratch/i18n/evidence/ticket10/`.

- `inventory-before.json`: complete ownership/exclusion inventory and baseline hashes.
- `history-before.tar.gz` and `before/`: original maintained documents.
- `history-english.patch`: all 38 translations as an archival unified patch, paths rooted at the repository.
- `history-english-after.tar.gz`: complete final maintained-document checkpoint.
- `verification.json`: per-file link/literal/checkbox/coverage/hash results and root-copy confirmation.
- `local-links.json`, `summary.json`, `SHA256SUMS`: destination results, totals, artifact integrity.

The tracked audit anchors the ignored-file checkpoint; integration must retain the artifact directory and original `.scratch` paths. This language migration does not resolve historical product defects or supply missing hardware acceptance.
