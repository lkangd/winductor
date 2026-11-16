# Final internationalization review fixes

Baseline: `83d44d8f272df032a535cd52aa95731408ec6f47` (`codex/i18n-integration`). Review evidence: root `build/reviews/i18n-final-01`; immutable manifest verified by both reviewers. Worktree: `.worktrees/i18n-review-fix`. Final evidence will be copied to root `.scratch/i18n/evidence/review-fix`.

## CLI and shared presentation

The resource probe now recognizes only its dedicated invocation, optionally with Foundation's process-local `-AppleLanguages` pair. A Preset name or snapshot path equal to `--localization-check` reaches ordinary argument parsing. Both subprocess regressions failed with status 0/probe output before the fix and passed with status 2/ordinary invalid-argument handling afterward. Their trailing invalid option keeps the regression free of captures, real Preset access, or permission prompts.

System Settings pane names moved to the dependency-light Localization module; MenubarKit keeps only the PermissionMonitor-specific convenience methods. Verifier missing-permission prose still uses the application language, while link captions use the same primary-system-language and OS-version resolver as the GUI. Tests cover English prose with Traditional Chinese macOS 26/27 and unsupported French system language.

Verifier outside-snapshot and omitted-window quantities now use the injected region. English, Simplified Chinese and Traditional Chinese fixtures check US and German formatting while preserving `wid=1000`, user titles, and stable verdict fields.

Red/green logs: `probe-red.log`, `probe-green.log`, `quantities-red.log`, `panes-red.log`, and `cli-final-green.log`. The first broad sandboxed CLI run could not persist UUID preference domains across subprocesses; its failures are retained as `cli-green.log`. The final scoped run uses the authorized host environment and isolated test preferences.

## Render verification

The original native-source failure is reproduced in `baseline-2x.log`: after the first move, SwiftUI retains an outgoing source whose visibleRect is empty, whose ancestor has zero height, and which native hit testing rejects. The former test selected this first descendant and invoked its closure despite its lack of interaction. The revised test requires exactly one hit-test-reachable source, preserves all four moves/session/destination/draft assertions, and separately renders HeaderBackdrop to require zero native sources and destinations.

The main-window compositor waits at most two seconds for two exact-size captures with stable window frame/backing. It throws on timeout and retains the last dimensions; no image is resized and no fallback simulates a backing scale. Original scaled-capture evidence remains in ticket 13.

Content-button discovery uses the public content-pane boundary and bordered push-button role, excluding the language pop-up and clipped controls. It does not use fixed AppKit alignment insets. Exact counts precede pairing; actual alignment rectangles and native backing remain the measured geometry. SwiftUI virtual accessibility identifiers were unavailable from this test host; those failed probes remain diagnostic evidence rather than a dependency.

Text references are ordinary AppKit buttons captured on the actual display, independently of ContentButtonStyle. The system font's capital H spans its cap-height box; relative native raster offsets accommodate each translated label's glyph extents. The CoreText diagnostic `font-metrics.log` confirms that Chinese fallback runs preserve the system font's ascent/descent while their ink extents differ. The former arbitrary 中 normalization produced cross-script errors. Release Notes text and trailing chevron have separate pixel sets and assertions; the arrow's geometric center is independent of the label. The half-physical-pixel tolerance and action/disabled checks remain unchanged.

A separately centered NSImageView with the same SF Symbol/font establishes the ellipsis reference. It exposed an inherited More-button defect at 1x: light ink was 1pt below its face center. Only the ellipsis receives a −0.5pt optical correction; the shared text offset remains 1pt. Before/after geometry is retained in `symbol-reference-1x.log` and `symbol-correction-{1,2}x.log`: 1x light +1→0pt, dark +0.5→−0.5pt (reference 0, tolerance 0.5); 2x both +0.25→−0.25pt (independent symbol reference −0.25, tolerance 0.25). No text, chevron, button frame, action or disabled behavior changes.

Targeted calibration passed all three text languages at 2x and all text/chevrons at 1x. The final icon correction passes English at both scales. Both independent mutations were detected: increasing the shared label offset by 1pt fails the text centering assertions; increasing only the Release Notes chevron baseline by 1pt fails only its separate arrow assertion while the label remains centered. `mutation-report.json` records the pristine, mutated and restored SHA-256 values; `mutation-{label,arrow}.diff` proves the changes landed before the runs. Both source files were restored byte for byte. Final complete automated stages will be recorded below. Manual acceptance remains not_verified.


## Incoming drag readiness follow-up

The first complete run at `bcffd20` passed all centering cases, all 2x cases, and 590 unit cases (16 expected skips), but English 1x hit a second transition boundary: zero sources were hit-test-ready after the fixed 0.4s delay. Its original `ui-final/report.json` and all logs/PNGs remain unchanged (1x 20 passed/1 failed; 2x 21 passed).

The harness now waits at most two seconds for one hit-test-reachable source belonging to the committed Desktop. More than one interactive source fails immediately; zero ready sources or a stale source times out and fails. Four move results, shared session/destination checks, separate read-only backdrop checks and the final no-draft assertion remain intact.

Six focused 1x runs passed. A reversible timing stress shortened only the post-drop delay to 0.01s, reproducing the precise zero-source state: the outgoing source had an empty visibleRect; the incoming source had full bounds but native hit testing still rejected it for about 0.1s. The bounded wait then completed all four moves successfully. `readiness-stress.log`, `.diff` and `.json` preserve the geometry and before/stressed/restored hashes. The normal 0.4s delay was restored. This follow-up changes test readiness only; the final packaged product remains the byte-identical `bcffd20` build.


## Final automated acceptance

Verification source: `03adc58`; production source: `bcffd20`. `ui-settled/report.json` records **590 unit cases passed, 16 expected skips, zero failures; 1x 21 passed/0 skipped/0 failed; 2x 21 passed/0 skipped/0 failed**. Each render total includes three style prerequisites plus all six required cases in all three languages. The final real run naturally exercised the incoming-source wait (about 0.45s and 0.29s) and completed every move. Light/dark, minimum/default windows, long saved names, independent system-language permission guidance and Restore presentations are retained as PNGs. Minimum-size English/Hans/Hant samples were visually inspected.

The standard build, 27 tooling regressions and resource coverage passed. An earlier `check.sh` invocation reported a MenubarKit unit failure whose diagnostic was lost by that script's last-eight-lines filter; the truncated failure is preserved as `standard-check.log`, and no cause is invented. The focused MainWindow unit diagnostic and both subsequent complete logged current-source unit runs passed. Final acceptance uses the complete final log and counts above; the earlier failure is not erased or relabeled.

All **23 opt-in package/shared-preference/localization/brand cases passed without skips**. The relocated final app passed all three language probes and all 317 keys per language while reads from the entire checkout were denied and the denial was demonstrated. No installed app, real language preference, permission or user Preset was changed; the product was neither registered nor launched into normal runtime.

Final app: `/Users/liangkangda/side-projects/winductor/build/i18n-final/Winductor.app`, **0.1.0 build 214**, ad-hoc Hardened Runtime signature, SDK **15.0**. Executable SHA-256: `441471bcfb59259eede790b8cdfd8e1d6ad3088447e65f33dd7220bb75eda5d4`. The earlier ticket-13 bundle remains at `build/i18n-final-before-review-fix/Winductor.app`. `final-artifact.json` includes complete bundle hashes, signature/OS/compiler metadata and verification source; `verification-provenance.json` proves production files are unchanged since packaging.

Durable evidence: `/Users/liangkangda/side-projects/winductor/.scratch/i18n/evidence/review-fix`. `ui-settled/report-durable.json` rewrites only artifact paths for use after worktree cleanup; the original report/logs are preserved. `final-owned-files.txt` records the exact tracked inventory, and `evidence-manifest.json` hashes the complete evidence. All five review findings are closed by the independent follow-up reviews. **Automated acceptance passed; actual-device manual acceptance remains not_verified and belongs to ticket 14.**
