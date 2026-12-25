import { workScheduler } from '@kit.BackgroundTasksKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { Account } from '../account/AccountModels';
import { accountRepository } from '../account/AccountRepository';
import { settingsStore } from '../data/SettingsStore';
import { Logger } from '../common/Logger';
import { accountWorkId, backgroundIntervalMinutes } from './BackgroundScheduleRules';

/** Must match module.json5 + bundleName. */
const BUNDLE_NAME: string = 'me.ash.reader.harmony';
const ABILITY_NAME: string = 'WorkSchedulerAbility';
/** Bump when the registration shape changes (repeatCount/isRepeat/conditions):
 *  the next launch rebuilds every task once, then leaves them alone. The
 *  system does not reliably report isRepeat back, so launch-time field
 *  comparison cannot be used to decide whether a task is valid. */
const SCHEDULE_VERSION: number = 5;

/** One repeat WorkInfo per account (≤10 accounts; the system allows at most 10
 *  delay tasks per app). Conditions mirror the account's settings: only Wi-Fi
 *  and only-when-charging are enforced by the system, so an unmetered or
 *  unplugged device simply does not run the task.
 *
 *  WorkScheduler is throttled by the app activity group (≈2h minimum for an
 *  active app), which is why backgroundIntervalMinutes() clamps shorter
 *  intervals. */
function buildWorkInfo(account: Account): workScheduler.WorkInfo {
  const minutes: number = backgroundIntervalMinutes(account.syncInterval);
  const info: workScheduler.WorkInfo = {
    workId: accountWorkId(account.id),
    bundleName: BUNDLE_NAME,
    abilityName: ABILITY_NAME,
    // Tasks are re-registered on every launch (rescheduleAll) and are
    // diagnostics-friendly; persisted restore after reboot/UID change has been
    // unreliable on device (obtainAllWorks showed the work but the scheduler
    // never dispatched it). Keep the task process-lifetime only.
    isPersisted: false,
    isRepeat: true,
    repeatCycleTime: minutes * 60 * 1000,
    // Do NOT set repeatCount. OpenHarmony's native mapping treats
    // `isRepeat && repeatCount > 0` as a FINITE repeat ("RepeatCount has been
    // set, ignore isRepeat") and the read-back loses isRepeat; omitting it is
    // the only way to get an indefinitely repeating TIMER condition.
    networkType: account.syncOnlyOnWiFi
      ? workScheduler.NetworkType.NETWORK_TYPE_WIFI
      : workScheduler.NetworkType.NETWORK_TYPE_ANY,
    isCharging: account.syncOnlyWhenCharging,
    parameters: { accountId: account.id },
  };
  return info;
}

function minimalWorkInfo(workId: number): workScheduler.WorkInfo {
  const info: workScheduler.WorkInfo = {
    workId: workId,
    bundleName: BUNDLE_NAME,
    abilityName: ABILITY_NAME,
    // stopWork rejects a WorkInfo whose conditions are all empty (401).
    networkType: workScheduler.NetworkType.NETWORK_TYPE_ANY,
  };
  return info;
}

/** Register/replace the account's repeat task. `syncInterval === 0` (manual)
 *  cancels it instead. */
export function scheduleAccount(account: Account): void {
  if (backgroundIntervalMinutes(account.syncInterval) === 0) {
    cancelAccount(account.id);
    return;
  }
  // startWork rejects an existing workId (9700005 "already added"), so the old
  // registration must be removed first; otherwise changed settings silently
  // kept the previous (possibly one-shot) task forever.
  cancelAccount(account.id);
  try {
    workScheduler.startWork(buildWorkInfo(account));
    Logger.info(`[BgSync] Background sync scheduled account=${account.id} every ${backgroundIntervalMinutes(account.syncInterval)}min`);
  } catch (error) {
    Logger.warn(`[BgSync] Schedule background sync for ${account.id} failed: ${(error as Error).message}`);
  }
}

/** Ensure a task exists without replacing it. Used by the extension after a
 *  run: stopWork+startWork there replaced the registered work, which both
 *  reset the 2h cycle and broke the system's manual/debug trigger for the next
 *  call (only a fresh app registration brought it back). */
export async function ensureScheduled(account: Account): Promise<void> {
  if (backgroundIntervalMinutes(account.syncInterval) === 0) {
    return;
  }
  try {
    const existing: workScheduler.WorkInfo[] = await workScheduler.obtainAllWorks();
    const workId: number = accountWorkId(account.id);
    if (existing.some((work: workScheduler.WorkInfo): boolean => work.workId === workId)) {
      return;
    }
  } catch (error) {
    Logger.warn(`[BgSync] ensureScheduled list failed: ${(error as Error).message}`);
  }
  scheduleAccount(account);
}

export function cancelAccount(accountId: string): void {
  try {
    workScheduler.stopWork(minimalWorkInfo(accountWorkId(accountId)), true);
  } catch (error) {
    // First install / already-removed task: stopWork reports 9700004. That is
    // the expected "nothing to cancel" case, not a failure worth warning about.
    const code: number = (error as BusinessError).code;
    if (code !== 9700004) {
      Logger.warn(`[BgSync] Cancel background sync for ${accountId} failed: ${(error as Error).message}`);
    }
  }
}

/** Reconcile system tasks with the account table. Only tasks that are missing
 *  or whose settings changed are (re)registered; stale ones are removed. */
export async function rescheduleAll(): Promise<void> {
  const accounts: Account[] = await accountRepository.list();
  const wanted: Map<number, Account> = new Map<number, Account>();
  for (const account of accounts) {
    if (backgroundIntervalMinutes(account.syncInterval) > 0) {
      wanted.set(accountWorkId(account.id), account);
    }
  }
  let existing: workScheduler.WorkInfo[] = [];
  try {
    existing = await workScheduler.obtainAllWorks();
  } catch (error) {
    Logger.warn(`[BgSync] List background tasks failed: ${(error as Error).message}`);
    return;
  }
  const byId: Map<number, workScheduler.WorkInfo> = new Map<number, workScheduler.WorkInfo>();
  for (const work of existing) {
    byId.set(work.workId, work);
  }
  const storedVersion: number = await settingsStore.backgroundScheduleVersion();
  const rebuildAll: boolean = storedVersion !== SCHEDULE_VERSION;
  wanted.forEach((account: Account): void => {
    const desired: workScheduler.WorkInfo = buildWorkInfo(account);
    const current: workScheduler.WorkInfo | undefined = byId.get(desired.workId);
    if (current === undefined || rebuildAll) {
      scheduleAccount(account);
    }
  });
  if (rebuildAll) {
    await settingsStore.setBackgroundScheduleVersion(SCHEDULE_VERSION);
  }
  for (const work of existing) {
    if (!wanted.has(work.workId)) {
      try {
        // Use the WorkInfo the system returned: a minimal stub was silently
        // failing and stale tasks piled up (existing=7 for 2 accounts).
        workScheduler.stopWork(work, true);
        Logger.info(`[BgSync] Dropped stale background task ${work.workId}`);
      } catch (error) {
        Logger.warn(`[BgSync] Drop stale background task ${work.workId} failed: ${(error as Error).message}`);
      }
    }
  }
}
