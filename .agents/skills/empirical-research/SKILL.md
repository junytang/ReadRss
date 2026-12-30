---
name: empirical-research
description: Use at the start of any new requirement, feature, or bug fix in this HarmonyOS ReadRss repo, especially technology choices, performance work, or unexplained device/ArkUI/WorkScheduler behavior: check primary sources, form hypotheses, verify with minimal experiments, then decide.
---

# Empirical Research

Use this workflow before implementing when the answer depends on platform behavior, ArkUI/WebView internals, WorkScheduler semantics, sync trade-offs, or an unclear bug. Do not decide from memory or generic assumptions.

## Workflow

1. **Frame the decision.** Write the question, constraints (`AGENTS.md` invariants), priority/acceptance (`features.md`, `project-goals`), current baseline (git history, tests, device logs), and what evidence would change your mind.
2. **Consult primary sources first.**
   - HarmonyOS docs/SDK: `devecocli docs search <keywords>` → read the matching guide; inspect SDK `.d.ts`/platform source when behavior is subtle.
   - Android behavior: read the relevant `app/` implementation as the functional reference.
   - Project evidence: recent commits (`git log`), `handoff.md`, `memory.md`, tests, fixtures, source guards, `features.md`.
   - Treat README/features claims as potentially stale; verify against code and tests.
3. **List 2–3 hypotheses/options** with a falsifiable prediction, cost, and risk for each. Name unknowns explicitly instead of filling them with assumptions.
4. **Run the cheapest sufficient experiment.**
   - Pure logic: Hypium unit test in `harmony/entry/src/test/` (register in `List.test.ets`).
   - `@Component` wiring: source guard in `testcases/list_notifications.py`; deliberately inject a regression first to prove the guard catches it, then restore.
   - UI/device behavior: minimal prototype, `devecocli log`, layout dump/screenshot, or signed-HAP installation on a real device; keep tests isolated and remove temporary diagnostics after recording results.
   - Performance/scale: compare baseline vs change under the same fixed conditions; do not ship unmeasured optimizations.
5. **Decide against principles and goals.** Prefer standard platform mechanisms, preserve invariants, bound any cost. If evidence is inconclusive, say so. **If the intended behavior conflicts with Android/current product behavior or needs a product-preference call, ask the user before implementing.**
6. **Land and record.** Make the smallest change that follows from the evidence; add the test/guard and update affected docs; run the completion gates from `project-goals`. Keep the evidence (commands, outputs, logs) in the task report.

## Project-specific traps already verified

- **WorkScheduler**: platform minimum repeat interval is about 2h; `isRepeat` with `repeatCount > 0` becomes a finite task and readback loses `isRepeat` — omit `repeatCount` for endless repeat. `stop` on a non-existent work returns error; start over an existing ID requires stop first; schedule changes need a version-gated rebuild. `hidumper ... WorkSchedulerAbility` triggers `ideDebugList` only once and `-w` is ignored. Extension runs in a separate process: use DB `sync_lease` (130s TTL) / 110s soft deadline, not heartbeats.
- **ArkUI state/list**: reused LazyForEach nodes do not refresh `@Prop`; rows need in-place ticks/live lookups, id-only keys, and no full reload on scroll hot paths. A module-level `@Builder` passed as `CustomBuilder` compiles but crashes at runtime. Changing layout during a drag causes jumps — defer to scroll Idle and animate. Parent `@Watch` and row tick order is not contractual: bump `rowsTick` after mutations.
- **Reader/WebView**: top inset for external linked pages must be injected at document start on the main frame only; the article template is marked with `data-ry-article` and skipped. AVIF/font URLs use `onInterceptRequest`; `loadData` uses the article link as base URL for Referer.
- **Notifications**: `OTHER_TYPES`/default slots are silent; use `SERVICE_INFORMATION` for a ringing summary, cancel old id 9001 before publishing again so it re-alerts, and attach a `WantAgent` for click-to-open. Verify channel behavior, not just API compile.
- **DB/state**: cross-process DB copies can be inconsistent — use the lease/authoritative sync path, not ad-hoc queries. Schema changes bump `SCHEMA_VERSION` and keep DDL idempotent; use transactions/`txChain`; pending status IDs must survive server reconciliation.
- **Verification**: daemon/incremental builds can give false confidence; final evidence needs clean full build/test. Fixture goldens are not freely editable. Confirm a guard is red on the injected bug before trusting it. Clean up temporary logging/timers/diagnostic persistence after validation.

## Evidence summary template

Keep the final report to:

- **Question/decision** and constraints
- **Sources** checked (doc/API/source/Android/code)
- **Hypotheses** and what each predicted
- **Experiment** (command/device/log/screenshot + observed result)
- **Outcome**: chosen approach, rejected options, cost/risks, tests/docs added

Evaluation prompts: see [evals.md](evals.md) (not needed during normal work).
