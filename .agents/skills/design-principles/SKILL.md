---
name: design-principles
description: Use before any new requirement, feature, or bug fix in this HarmonyOS ReadRss repo when choosing between implementation approaches or resolving trade-offs (architecture, ArkUI state/list/reader, sync/background, theming, tests); skip for mechanical single-path or doc-only edits.
---

# Design Principles

Apply when more than one solution is viable. `AGENTS.md` holds the authoritative invariants; `features.md` holds priorities; `handoff.md` and `memory.md` hold details. Do not restate or duplicate those rules here.

## Decision order

1. **Never trade away an invariant or safety rule.** No edits to `app/`; Harmony code stays in `harmony/`; no third-party ohpm dependencies; don't weaken guards; don't revert automatic `versionCode` bumps. Preserve sync/list/DB/theme invariants in `AGENTS.md` §2.
2. **Correctness and observable state truth beat convenience or speed.** Sync/list changes must keep optimistic marks, pending protection, flush-before-reconcile, account isolation, and final-tick ownership. When speed must yield, bound the cost explicitly.
3. **Prefer the platform's standard mechanism over a custom hack.** Use ArkUI/HarmonyOS APIs and HDS/system components first (`SwipeActionItem.onAction` + system haptic preset instead of a magic threshold; `WantAgent`; `HdsNavDestination.titleBar`; `bindContentCover`; `SlotType`). Only hand-roll when the platform cannot express the requirement.
4. **Minimize state and layout churn while the user is interacting.** One source of truth; monotonic ticks; in-place row updates and live lookups; id-only row keys. Do not reflow a list during an active drag (defer to scroll Idle and animate). Prefer the approach that adds the least new state and is easiest to roll back.
5. **Reuse existing project mechanisms before inventing abstractions.** Module singletons, `AppStorage` ticks, pure helpers in `model/` or `rss/`, Hypium tests, source guards. Avoid speculative frameworks, dependencies, or broad refactors.
6. **If an observable behavior would differ from Android, another screen, or the user's expectation, stop and ask the user.** Do not assume a preference. Functional semantics follow `app/` as the reference; interaction/API details prefer HarmonyOS platform standards; conflicts are user decisions.

## Trade-offs with project evidence

- **Correctness vs sync cost**: Miniflux incremental sync intentionally does not filter by cursor (cross-client content correctness) while first-sync history is capped; GReader fetches bodies only for unread+starred; Fever caps fresh pages; failed large batches shrink by half instead of being dropped.
- **Platform native vs custom**: Background refresh now posts one ringing summary notification with a click `WantAgent`; per-feed notifications were removed. Swipe auto-trigger follows configured actions dynamically and uses the standard long-swipe callback. Do not reintroduce custom gesture thresholds or silent/default notification slots.
- **State and rendering**: Mutable row state must not live in `@Prop` copies or in LazyForEach keys. Keep `articleRowKey` as id only, mutate rows in place, re-render through row ticks/live callbacks, and bump `rowsTick` after any parent `@Watch` mutation. Full-list reloads belong off scroll hot paths.
- **Layout during gestures**: Search-bar collapse happens only after scroll settles and animates height; empty-state hint uses measured list height and centers on the window; reader external links get document-start top padding instead of changing native layout. Follow this pattern for new overlays/headers/lists.
- **UI conventions**: New text uses `fs()` + `appFont()`; colors come from theme roles; destructive confirms use the in-app layer; icon menus are left-aligned/compact/theme-icon while text-only menus keep the original centered 50% style.
- **Data and migrations**: Bump schema version with idempotent DDL; use `txChain` transactions; persist `themeIndex` by index, `dbId` with `$`, and background schedule version gates. Prefer reversible, version-gated migrations over live mutation.
- **Testability**: Extract platform-free logic into pure functions with Hypium tests; guard `@Component` wiring with source scans and confirm a new guard fails on a deliberate regression before trusting it. UI behavior that cannot be unit-tested needs device/screenshot evidence.
- **Docs and evidence**: Fix the root cause, update affected docs/tests/guards in the same change, remove temporary diagnostics, and never declare done from compile alone. Real-device logs are authoritative for device behavior.

## Smells — reject these approaches

- Magic constants/thresholds or timing patches for gesture, layout, or platform bugs.
- Changing LazyForEach keys, swapping array elements, or calling `replace()`/full reload on scroll hot paths.
- Relying on `@Prop` copies for changing row state, or on `@Watch`/tick ordering without a post-mutation tick bump.
- `Image.syncLoad(true)` for network URLs; module-level `@Builder` functions passed as `CustomBuilder`.
- New third-party dependencies, broad rewrites, or deleting/weakening a guard to make tests pass.
- Leaving hidden logs/timers/diagnostics or claiming UI/device verification without evidence.

## Automation candidates

Move rules that tooling can enforce out of prose: see [automation-ideas.md](automation-ideas.md) (read on demand).

Evaluation prompts: see [evals.md](evals.md) (not needed during normal work).
