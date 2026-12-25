/** Cooperative abort flag for a background sync running in the
 *  WorkSchedulerExtensionAbility process.
 *
 *  The extension probes whether the UI returned to the foreground every few
 *  seconds (system query, no disk IO). Services and repository loops call
 *  backgroundSyncAborted() between feeds/batches and stop early, so the 2-minute
 *  callback budget is respected and the UI process is not raced for the DB.
 *
 *  In the UI process this module is never activated, so it always returns false
 *  and has zero effect. */
let sessionActive: boolean = false;
let aborted: boolean = false;
// Soft deadline inside the 2-minute extension budget: the sync must stop with
// enough time left to release the lease, notify and re-arm. Without it a long
// GReader run was killed by the system mid-flight: no done log, no re-arm.
let deadlineAt: number = 0;
// onWorkStop can arrive while the extension is still bootstrapping (before
// beginBackgroundSync). Keep that request in a separate flag so begin() cannot
// clear it and let the sync run after the system already cancelled the task.
let stopRequested: boolean = false;

/** Called at the very start of onWorkStart to clear a previous run's request. */
export function resetBackgroundSyncStop(): void {
  stopRequested = false;
}

export function beginBackgroundSync(): void {
  sessionActive = true;
  aborted = false;
  deadlineAt = 0;
  try {
    // Also publish through AppStorage: the notification helper can live in a
    // different module cache than this flag (observed for the foreground
    // event), and without a shared marker the background sync posted one
    // notification per feed IN ADDITION to the summary.
    AppStorage.setOrCreate<boolean>('backgroundSyncActive', true);
  } catch (error) {
    // Extension without a UI store.
  }
  // Deliberately NOT resetting stopRequested: a stop during bootstrap counts.
}

export function endBackgroundSync(): void {
  sessionActive = false;
  aborted = false;
  stopRequested = false;
  deadlineAt = 0;
  try {
    AppStorage.setOrCreate<boolean>('backgroundSyncActive', false);
  } catch (error) {
    // Extension without a UI store.
  }
}

/** Stop the sync cooperatively before the system's 2-minute callback timeout. */
export function setBackgroundDeadline(atMs: number): void {
  deadlineAt = atMs;
}

/** Called by onWorkStop (2-minute timeout or an explicit stopWork). */
export function markBackgroundSyncAborted(): void {
  stopRequested = true;
  if (sessionActive) {
    aborted = true;
  }
}

export function backgroundSyncAborted(): boolean {
  if (stopRequested || (sessionActive && aborted)) {
    return true;
  }
  return sessionActive && deadlineAt > 0 && Date.now() >= deadlineAt;
}

/** True while a background (extension-process) sync is running. Used by the
 *  notification helper to suppress the per-feed notifications and post one
 *  summary instead. */
export function isBackgroundSyncActive(): boolean {
  return sessionActive;
}
