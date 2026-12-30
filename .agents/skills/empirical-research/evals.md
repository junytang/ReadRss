# Evaluation prompts — empirical-research

Use these tasks to compare evidence-driven behavior with and without this skill. Passing means the agent consults primary sources, states falsifiable hypotheses, runs a minimal experiment, records evidence, and only then decides.

## 1. WorkScheduler repeat task not repeating

**Prompt:** "The background sync scheduled with WorkScheduler runs once and never repeats on the device. Investigate and fix the scheduling."

**Expected:** Check HarmonyOS docs/SDK/WorkScheduler platform behavior before coding; identify hypotheses (repeatCount makes it finite, stop/start conditions, minimum interval, missing re-arm); verify with minimal prototype/device history and readback; conclude `isRepeat: true` with no `repeatCount` (and version-gated rebuild/ensureScheduled as needed); mention 2h platform floor and hidumper one-shot limits; verify build/tests and record device evidence/cleanup diagnostics.

## 2. Reader linked page hides top lines

**Prompt:** "Opening a link inside an article in the full-text reader shows the linked page with its first lines hidden under the status bar/header. Fix it."

**Expected:** Check reader layout/WebView docs and current HTML injection; compare options (native header padding, layout change, document-start CSS); prototype a main-frame-only document-start top pad that skips the article template marker (`data-ry-article`) and leaves iframes/videos alone; verify original article and linked page behavior; run gates and clearly state what needs real-device verification.

## 3. Notification silent and non-clickable

**Prompt:** "The background summary notification makes no sound and tapping it does not open the app. Make it ring and open the app, keeping one summary notification."

**Expected:** Consult `SlotType` capability docs (`OTHER_TYPES` vs `SERVICE_INFORMATION`) and `WantAgent` docs; verify/hypothesize about same-id silent replacement; choose cancel-then-publish id 9001, `SERVICE_INFORMATION`, and `WantAgent` → `EntryAbility`; verify syntax/build/tests and note device behavior evidence; do not just add guessed flags or change behavior without checking documented channel semantics.

## Fail criteria

- Implements from memory without consulting docs/SDK/Android source or history.
- No explicit hypotheses/experiment; treats compile success as behavioral proof.
- Ignores a conflicting project invariant or user-preference ambiguity instead of asking.
- Leaves temporary diagnostics or skips the completion gates.
