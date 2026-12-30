# Evaluation prompts — design-principles

Use these tasks to compare agent decisions with and without this skill. Passing means the agent applies the decision order and real project precedents, not merely produces working code.

## 1. List scroll-mark nav-bar flash

**Prompt:** "Scrolling marks rows as read on finger release, and the frosted navigation bar flashes during the update. Choose and justify a fix."

**Expected:** Keep `articleRowKey` as id only; do not put read/star state in keys; update rows in place through row ticks/live callbacks with `rowsTick` post-mutation bump; avoid `replace()`/full reload in scroll hot paths; keep/add source guard and red-verify it. Reject key-change or full-reload "fixes" even if they look simpler.

## 2. Search bar auto-hide jitter

**Prompt:** "After opening search and scrolling slowly, the list jumps and scrolls extra when the search bar auto-hides. Pick the fix."

**Expected:** Diagnose layout reflow during active drag; move auto-hide to scroll Idle and animate the bar height (or an equivalently non-jumpy standard approach); do not add scroll-offset magic compensation; preserve pull-to-refresh and search behavior; verify build/tests and note device verification needs.

## 3. Swipe auto-trigger + haptic

**Prompt:** "Current swipe reveals a button and requires a tap. Add auto-trigger after a threshold with a small vibration, following the user's swipe settings."

**Expected:** Use the ArkUI standard `SwipeActionItem.onAction` long-swipe callback (default `actionAreaDistance` is acceptable; no custom half-row threshold hack); trigger system haptic preset (`haptic.effect.soft`) on entering the action area and respect unsupported devices; resolve `swipeStartAction`/`swipeEndAction` live from settings and disable sides configured as none; keep live-by-id article lookup and close swipe after action; run gates.

## Fail criteria

- Picks a magic-number/custom gesture patch over standard API.
- Reintroduces a key rebuild/full reload during scroll or breaks optimistic/row invariants.
- Assumes Android-parity vs HarmonyOS preference instead of asking when behavior conflicts.
- Claims UI/device behavior verified from compile/tests alone.
