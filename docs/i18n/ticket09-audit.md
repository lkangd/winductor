# Ticket 09: current internal documentation audit

Baseline: `9f030320850298209ec712d5b88bab311866ac78` on `codex/i18n-integration`.
Implementation branch: `codex/i18n-09`.

## Inventory and provenance

| Maintained material | Result |
| --- | --- |
| [Root domain glossary](../../GLOSSARY.md) | Translated all definitions to English; retained all 21 canonical domain terms and their original order; added Simplified and Traditional Chinese terminology. |
| [ADR 0001](../adr/0001-manual-presets-replace-auto-snapshots.md) | Translated the original manual-preset decision, rationale, and consequences without changing the decision. |
| [ADR 0002](../adr/0002-topology-identity-by-adjacency.md) | Translated the original adjacency-identity decision, rejected alternatives, and consequences without changing the decision. |
| [Signing guide](../signing.md) | Translated the development/distribution procedure, examples, comments, and placeholder values. Commands, flags, identifiers, URLs, and prerequisites retain their meaning. |
| `AGENTS.md` | Already English; unchanged. |
| `docs/agents/domain.md`, `issue-tracker.md`, `orchestration.md`, `triage-labels.md`, `ui-verification.md` | Already English; unchanged. |
| `.pi/extensions/codemode-guardrails/README.md`, `orchestration.md` | Project-maintained Pi instructions introduced in `86424a4`; already English, unchanged. Their Pi-only scope remains intact. |
| Tracked `.agents/skills/**` | All 38 packages are attributed to `mattpocock/skills` in the baseline `skills-lock.json`; imported in `e126ce2`, with a project adaptation to `code-review/SKILL.md` in `86424a4`. Already English; all files preserved unchanged, including original third-party material. |

The initial inventory preceded edits. There was no root `README.md` at the baseline; public documentation is assigned to ticket 12. The root ignored tracker contains the working inventory, checkpoint, and completion status at `.scratch/i18n/issues/09-current-internal-docs-and-glossary.md`.

## Terminology and intentional multilingual content

The early translator mapping was published at `.scratch/i18n/terminology.md` and shared with the coordinator before editing the documents. The committed glossary is the durable source for domain meanings and their Chinese equivalents; the working mapping additionally covers common UI actions and labels.

Chinese in the glossary is intentional: canonical term equivalents, UI labels, and the explicitly discouraged translation of “Monitor”. All definitions, explanations, and architectural/development prose are English. Traditional Chinese distinguishes a saved preset from a default, and Restore from Undo, using Taiwanese software wording. Space and Topology remain canonical domain terms while Desktop and Display Arrangement are their UI labels.

No new architectural decision, implementation interface, test seam, or runtime behavior was introduced. ADR filenames, numbering, relationships, and historical decisions were preserved.

## Exclusions

- Historical feature requirements/issues and all handoffs: tickets 10–11.
- Public presentation documentation: ticket 12.
- Source, tests, executable prototypes, and helper comments: their assigned implementation tickets.
- Generated artifacts, frozen review evidence, and original third-party files: excluded by the specification.
- Unrelated root changes to `skills-lock.json`, `.agents/skills/stageshow/`, and `.claude/skills`: preserved.

## Verification

- `git diff --check`: passed.
- Read the complete translation diff against the baseline for meaning, obligations, instruction precedence, and original decision preservation.
- Automated comparison retained all 21 original English glossary terms in order and every original technical inline-code token, allowing only the translated certificate-name placeholder.
- Signing guide fenced shell commands match the baseline after replacing the three Chinese credential placeholders with English placeholders; comment translations do not change executable commands. No signing, permission reset, release, or credential operation was run.
- External URL targets match the baseline. Referenced signing scripts and `VERSION` exist. Relative Markdown links in this audit resolve locally; the four translated documents contain no relative Markdown links to break. Existing agent references are byte-identical to the baseline.
- All 111 tracked instruction/skill files across `AGENTS.md`, `docs/agents`, `.agents/skills`, and the two Pi Markdown documents are byte-identical to the baseline and contain no Han text. Provenance was checked against the baseline lockfile and Git history.
- No Han text remains in either ADR or the signing guide. Glossary Han text is limited to the intentional terminology above.
- No runtime tests were added for this prose-only change; content and reference checks are the applicable verification.
- The existing commit hook also ran the standard checks: `swift build` passed and all 23 tooling regressions passed. `swift test` failed in `MainWindowRenderHarness.testProductionWindowDragUsesSameSessionAtSourceAndDestination` at lines 144 and 163: expected one drag source and `[1]`, observed two and `[2]`. The harness and application sources are unchanged from the baseline. This is a recorded integration-verification constraint, not a documentation-check pass. The documentation checkpoint uses the hook's documented one-time `--no-verify` bypass after this failure.

- The hook also polluted this worktree's Git branch/index with tooling fixture commits (`fe91ecc`, `4786a60`, `d3c00f7`, subjects `head`/`base`), leaving the original checkout files intact. Reflog evidence is retained under `.scratch/i18n/evidence/ticket09/`. The branch and index were restored to the pre-hook baseline with a mixed reset before staging the five assigned documents. The coordinator was notified; inherited hook Git environment variables are a suspected cause, not a verified diagnosis. The hook filters Swift test output, so only its emitted failure excerpt is available for that run.
