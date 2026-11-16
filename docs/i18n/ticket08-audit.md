# Ticket 08: development tooling language audit

Inventory recorded before prose edits. The urgent Git hook isolation repair was implemented first, at the coordinator’s explicit request.

## Exclusive inventory

- `.claude/settings.json`
- `.githooks/post-merge`
- `.githooks/pre-commit`
- `.githooks/pre-push`
- `.gitignore`
- `.pi/extensions/codemode-guardrails/guardrails.mjs`
- `.pi/extensions/codemode-guardrails/guardrails.test.mjs`
- `.pi/extensions/codemode-guardrails/index.ts`
- `.pi/extensions/codemode-guardrails/package-lock.json`
- `.pi/extensions/codemode-guardrails/package.json`
- `.vscode/launch.json`
- `Makefile`
- `Scripts/brand-subject.swift`
- `Scripts/check-ui.py`
- `Scripts/check.sh`
- `Scripts/issue-status`
- `Scripts/legacy-app-icon.swift`
- `Scripts/make-dmg.sh`
- `Scripts/menubar-icons.swift`
- `Scripts/prepare-review.py`
- `Scripts/release.sh`
- `Scripts/setup-distribution.sh`
- `Scripts/test-mainwindow-render.sh`
- `Tests/ToolingTests/test_review_evidence.py`
- `Tests/ToolingTests/test_ui_verification.py`
- `.scratch/mac-window-layout-restorer/spike/spike.swift`
- `.scratch/mac-window-layout-restorer/research/04-cgwindowlist-bench.swift`
- `.scratch/ui-refactor/inspect-notification-records.sh`

## Exclusions

- `Scripts/make-app.sh`: ticket 01 packaging ownership.
- Feature Swift sources/tests and localization verification: respective feature owners and ticket 13.
- `.pi` Markdown and maintained historical prose: tickets 09–11.
- `.scratch/ui-refactor/rejected-notification-helper/**`: frozen rejected implementation evidence; not maintained prototypes.
- `.scratch/**/evidence/**`, archived snapshots, third-party code, generated outputs, user data, and intentional multilingual fixtures remain verbatim.
- The two maintained Swift prototypes already contain English text; inspected without prose edits.
- Hooks, Pi executable/config/test files, check scripts, test support, VS Code/Claude config, gitignore, and menubar icon generator already have English fixed prose.

## Hook isolation checkpoint

Commit `bcc9498` fixes inherited hook repository/index/config scope. `python3 Tests/ToolingTests/test_review_evidence.py HookEnvironmentTests` is the safe hook-context regression: it creates a disposable outer repository, simulates hook variables in a child process, verifies HEAD/index/config unchanged, and verifies explicit target committed evidence. It never points simulated variables at root metadata. Red reproduced Fixture overwriting outer config; after fixture isolation, red caught prepare-review selecting the wrong repository; both now pass. All 24 Python tooling tests passed in 3.95 seconds.

## Ignored-file evidence

Original copies and SHA-256/mode manifest: `.scratch/i18n/evidence/ticket08/`. Worktree copies are retained. Only the three named maintained executable sources may be copied back; frozen artifacts are untouched.

## Completed verification

- `python3 -m unittest discover -s Tests/ToolingTests -v`: 24 passed, including the isolated hook regression.
- `npm test --prefix .pi/extensions/codemode-guardrails`: 13 passed, 0 failed, 1 existing native Pi QuickJS smoke test skipped (native Pi runtime is optional and unavailable here). The initial fresh-worktree run lacked Acorn; the offline install had no cached tarball. Copied the existing root Acorn 8.15.0 installation into the worktree after verifying its version; no package files changed.
- `bash -n`: all Scripts shell files, issue-status, Git hooks, and the maintained diagnostic wizard passed.
- `python3 -m py_compile`: check-ui, prepare-review, and tooling tests passed.
- `xcrun swiftc -frontend -parse`: three icon generators and both maintained Swift prototypes passed.
- `make help` and `git diff --check` passed.
- Scoped Han scan found no remaining Chinese in owned executable/config/test sources (packaging and Markdown excluded by ownership).
- Diff inspection confirmed translation-only edits outside the isolated Git-environment repair; executable modes, shebangs, commands, interpolation, machine markers, and exit conditions are preserved.
- Logs are retained in worktree `build/ticket08/` and root `.scratch/i18n/evidence/ticket08/`. Root prototype copies match the after hashes in `prototype-manifest.json`; before copies and modes are retained there.

No product UI, release signing, notarization, credential setup, diagnostic permission wizard, or real-device acceptance was executed. These prose changes do not claim UI/device acceptance. Full Swift integration verification belongs to ticket 13.
