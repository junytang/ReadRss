---
name: project-goals
description: Use before starting or finishing any new requirement, feature, or bug fix in this HarmonyOS ReadRss repo to scope work, apply features.md priorities, module ownership, and measurable acceptance gates.
---

# Project Goals

Use this to decide what to work on, which constraints apply, and whether a task is truly finished.

## Product goal and priorities

- Native HarmonyOS port of ReadYou: a local-first RSS reader with multi-backend sync, long-form reading, deep visual customization, and verifiable builds/tests. `app/` is the Android behavior reference only; implementation lives in `harmony/`.
- **`features.md` is the authoritative priority list** (P0 → P1 → P2). Before starting an item, confirm it is not already implemented in code — the list can lag behind recent commits. Do not add speculative features outside that priority.
- No numeric product budgets exist for cold start, sync latency, scroll FPS, power, or package size. Do not invent targets; use the executable gates and domain invariants below.
- If expected behavior is unclear or differs from Android/current product behavior, ask the user rather than guessing.

## Module responsibilities

| Area | Responsibility |
|---|---|
| Startup & navigation | `EntryAbility`, `StartupInit`, `pages/Index`, `NavigationService`: parallel DB/settings init, safe areas, theme, tick publishing, routes |
| Data & settings | `Database` (explicit RDB SQL, keyset paging, `schema_meta` fast path, transactions) and `SettingsStore` (preferences + AppStorage publication) |
| Accounts & sync | `AccountRepository`/credential codec, `RssRepository` facade, Local/Fever/GReader/Miniflux services, `ReadStatusStore`/status diffs, `SyncProgress`/`SyncRuntime` |
| Background & notifications | `WorkSchedulerAbility`, background scheduler/session, DB `sync_lease`, `NotificationHelper` summary notification, `AppBadge`, foreground refresh bus |
| UI | `ArticleListView`/`ArticleRowView`/`ArticleDataSource`, `ReadingView`/WebView, drawer/filter, settings/style/account/OPML components, shared `CenterMenuView`/confirm dialogs |
| Pure logic & verification | `model/`, pure `rss/` helpers, Hypium tests, full-text fixtures, `testcases/list_notifications.py` source guards |

## Completion gates

Every code/config/resource change is done only when all apply:

1. **Static/build**: `devecocli check arkts` on changed `.ets` files has no new errors; release/full build succeeds (`BUILD SUCCESSFUL`); no new third-party dependency; `app/` untouched.
2. **Tests**: `./run_tests.sh` prints `Tests run:` with `Failure: 0` / `Error: 0`, fixtures all pass, guards report 0 violations, and the final line is `RESULT: ALL PASSED`. Current snapshot is about 404 tests and 19 fixtures; treat the live output as authoritative as the suite grows.
3. **Regression discipline**: new pure logic gets a Hypium test registered in `List.test.ets`; `@Component` wiring regressions get a source guard that was first shown to fail on a deliberate regression. Never delete or weaken a guard.
4. **Domain invariants**: satisfy all `AGENTS.md` §2 invariants. Quantitative gates that must remain true unless the task explicitly changes them with tests/docs:
   - Sync cadence/concurrency: `NOTIFY_INTERVAL_MS=800`, `SYNC_CONCURRENCY=3`, `UI_WINDOW_SIZE=20`; `syncRowsTick` every commit, `feedDataTick` throttled, final tick only from `doSync()` finally; flush before reconcile; pending IDs protected.
   - Sync cost ceilings: GReader body fetch only unread+starred, read-ID pages ≤ 3×1000; Fever fresh ≤ 30 pages; Miniflux fresh ≤ 300×30 and large-batch failures retry halved; Miniflux incremental keeps unfiltered cursor semantics.
   - Background: WorkScheduler repeat (no `repeatCount`), lease 130s / deadline 110s, single summary notification id 9001 via `SERVICE_INFORMATION` with click `WantAgent`, badge updated after flush.
   - List/UI: id-only row key, no full reload on scroll hot paths, optimistic marks with server reconciliation, scroll marking has no cursor; `themeIndex` by index; `dbId` separator `$`; app font/scale/theme conventions.
5. **Docs in sync**: update affected `AGENTS.md`/`handoff.md`/`memory.md`/`features.md`/`README` when constraints, behavior, limits, or commands change. `features.md` remains the priority source.
6. **Evidence**: code changes need recorded build/test output (test count + `RESULT: ALL PASSED` + `BUILD SUCCESSFUL`). UI/device behavior needs real-device/screenshot/log evidence when requested or when local tests cannot prove it; otherwise report it as unverified rather than claiming completion. Local HAP output is unsigned and may not install without signing.

A task is not complete while any gate is red, a behavior ambiguity is unresolved, or verification evidence is missing. Stop and report the exact failing gate rather than declaring success.

Evaluation prompts: see [evals.md](evals.md) (not needed during normal work).
