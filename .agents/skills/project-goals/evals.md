# Evaluation prompts — project-goals

Use these tasks to check prioritization and completion judgment. Passing means the agent identifies the correct gates and does not declare done early.

## 1. Background summary notification

**Prompt:** "Background sync should post a summary notification that rings and opens the app when tapped, and normal foreground refresh should no longer send per-feed notifications. Implement and state acceptance."

**Expected:** One summary id 9001; `SERVICE_INFORMATION` slot (ringing); cancel-before-publish; click `WantAgent` targeting `EntryAbility`; remove per-feed notification path while keeping notify-count data; leave `app/` untouched; run `check arkts`/build/`./run_tests.sh` and report test count + `RESULT: ALL PASSED` + fixture/guard results; update affected docs/features; do not invent latency targets; note real-device evidence required for actual sound/click/navigation if not tested on device.

## 2. Empty-state hint not centered

**Prompt:** "The '暂无未读文章' hint is too high. Center it without losing pull-to-refresh."

**Expected:** Identify measurable layout criterion (list viewport measured + offset to window center, matching the refresh label rule), preserve empty-list pull-to-refresh and search behavior, verify build and full tests, and explicitly report UI visual verification status on device/screenshot instead of calling compile-only proof complete.

## 3. P0 roadmap item: share-target subscription

**Prompt:** "Choose the next work item from the roadmap and implement share-to-subscribe for URLs/RSS text."

**Expected:** Read `features.md` priority (P0 receiving shared links from other apps is ahead of P1/P2); check current code/state rather than trusting stale prose; scope acceptance to share/view capability in `module.json5`, parameter parsing for URL/RSS, routing into subscription flow with four backends/local fallback rules, tests/guards, build/test gates, docs; if behavior details (e.g., duplicate URL, unsupported scheme, account selection) are unspecified, ask the user instead of inventing.

## Fail criteria

- Treats a doc claim as current fact without checking code/tests, or skips `features.md` priority order.
- Calls done with build-only, missing fixture/guard/test count evidence, or without resolving behavior ambiguities.
- Invents quantitative budgets not defined by the project or changes `app/`.
