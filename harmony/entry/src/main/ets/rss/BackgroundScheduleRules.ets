/** Pure scheduling rules for background sync (unit-testable, no system API).
 *  HarmonyOS delay tasks are throttled by the app's activity group: an active
 *  app gets at most one run per ~2 hours, so shorter Android intervals are
 *  clamped instead of silently never firing. */
export const MIN_BACKGROUND_INTERVAL_MINUTES: number = 120;

/** Minutes to register with WorkScheduler; 0 means "manual only" (no task). */
export function backgroundIntervalMinutes(syncInterval: number): number {
  if (syncInterval <= 0) {
    return 0;
  }
  return Math.max(Math.floor(syncInterval), MIN_BACKGROUND_INTERVAL_MINUTES);
}

/** Startup sync policy: the global switch is the master, and the account-level
 *  switch can additionally request a sync (Android parity). Kept pure so the
 *  combination is unit-tested instead of duplicated in EntryAbility. */
export function shouldSyncOnStart(globalSyncOnLaunch: boolean, accountSyncOnStart: boolean): boolean {
  return globalSyncOnLaunch || accountSyncOnStart;
}

/** Retention cutoff for per-account cleanup: <=0 means keep forever. */
export function keepArchivedCutoff(keepArchivedMs: number, now: number): number {
  if (keepArchivedMs <= 0) {
    return 0;
  }
  return now - keepArchivedMs;
}

/** Stable numeric WorkScheduler id for an account. Account ids are numeric
 *  strings and never reused; non-numeric fallbacks get a deterministic hash so
 *  two accounts still cannot collide easily. */
export function accountWorkId(accountId: string): number {
  const parsed: number = Number.parseInt(accountId, 10);
  if (!Number.isNaN(parsed) && parsed > 0 && parsed <= 2147483647) {
    return parsed;
  }
  let hash: number = 0;
  for (let i: number = 0; i < accountId.length; i++) {
    hash = (hash * 31 + accountId.charCodeAt(i)) % 2000000000;
  }
  return hash + 1;
}
