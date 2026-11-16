# Final internationalization review fixes

Baseline: `83d44d8f272df032a535cd52aa95731408ec6f47` (`codex/i18n-integration`). Review evidence: root `build/reviews/i18n-final-01`; immutable manifest verified by both reviewers. Worktree: `.worktrees/i18n-review-fix`. Final evidence will be copied to root `.scratch/i18n/evidence/review-fix`.

## CLI and shared presentation

The resource probe now recognizes only its dedicated invocation, optionally with Foundation's process-local `-AppleLanguages` pair. A Preset name or snapshot path equal to `--localization-check` reaches ordinary argument parsing. Both subprocess regressions failed with status 0/probe output before the fix and passed with status 2/ordinary invalid-argument handling afterward. Their trailing invalid option keeps the regression free of captures, real Preset access, or permission prompts.

System Settings pane names moved to the dependency-light Localization module; MenubarKit keeps only the PermissionMonitor-specific convenience methods. Verifier missing-permission prose still uses the application language, while link captions use the same primary-system-language and OS-version resolver as the GUI. Tests cover English prose with Traditional Chinese macOS 26/27 and unsupported French system language.

Verifier outside-snapshot and omitted-window quantities now use the injected region. English, Simplified Chinese and Traditional Chinese fixtures check US and German formatting while preserving `wid=1000`, user titles, and stable verdict fields.

Red/green logs: `probe-red.log`, `probe-green.log`, `quantities-red.log`, `panes-red.log`, and `cli-final-green.log`. The first broad sandboxed CLI run could not persist UUID preference domains across subprocesses; its failures are retained as `cli-green.log`. The final scoped run uses the authorized host environment and isolated test preferences.

## Render verification

In progress. Original failures remain preserved; this checkpoint does not claim render or manual acceptance.
