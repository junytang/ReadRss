# Automation candidates (not implemented)

Rules that tooling can enforce more reliably than prose. Keep the skill text lean and promote these into lint/type/tests/CI when practical.

## Static / lint (ArkTS or repo lint)

- Ban module-level `@Builder` functions passed as `CustomBuilder` (currently a source-guard candidate; runtime crash).
- Ban `Image.syncLoad(true)` on network URLs.
- Enforce `fs()` + `appFont()` for new text and theme-role colors instead of raw color literals; flag new system `AlertDialog`/`showAlertDialog` destructive confirms.
- Flag `dataSource.replace()` / `onDataReloaded` in scroll hot paths, array-element swaps of article objects, and row keys containing read/star state.
- Flag missing post-mutation `bumpTick('rowsTick')` after parent `@Watch` projections.
- Add `devecocli check arkts` (or equivalent) to CI alongside the existing unit tests/build.

## Test / source-guard expansion

- Keep invariant assertions in `DesignInvariants.test.ets` for stable numeric gates and pure rules.
- Expand `testcases/list_notifications.py` for new `@Component` wiring conventions; always perform red verification on a deliberate regression before trusting a new guard.
- Add focused Hypium tests for pure helpers extracted from `ArticleListView`/`Reader`/notification/scheduling logic.
- Guard menu style conventions: icon menus left-aligned/compact/theme-colored; text-only menus keep original centered 50% style.

## Documentation / process

- Check test counts and stale claims in `handoff.md`/`README.md`/`features.md` before release or when changing test files (e.g., current baseline is 404 tests / 19 fixtures, docs still show older counts).
- Auto-generate or CI-check the test-count line instead of hand-maintaining it.
- Optional instrumentation (no product targets set): record cold-start, sync duration, and list jank baselines before/after performance work; do not turn them into invented pass thresholds.
