import { common } from '@kit.AbilityKit';
import { workScheduler, WorkSchedulerExtensionAbility } from '@kit.BackgroundTasksKit';
import { initBackgroundAppData } from '../common/BackgroundBootstrap';
import { isAppForeground } from '../common/AppForeground';
import { Logger } from '../common/Logger';
import { initI18n } from '../common/I18n';
import { rssRepository } from '../rss/RssRepository';
import { accountRepository } from '../account/AccountRepository';
import { database } from '../data/Database';
import { Account } from '../account/AccountModels';
import { isAccountDeleted } from '../account/AccountTombstones';
import { setAppIconBadge } from '../common/AppBadge';
import { ensureScheduled } from '../rss/BackgroundSyncScheduler';
import { NotificationHelper } from '../common/NotificationHelper';
import { refreshWidgets } from '../common/WidgetData';
import { SyncResult } from '../rss/SyncService';
import {
  backgroundSyncAborted, beginBackgroundSync, endBackgroundSync,
  markBackgroundSyncAborted, resetBackgroundSyncStop, setBackgroundDeadline,
} from '../rss/BackgroundSyncSession';

interface WorkParameters {
  accountId: string;
}

/** How often the running sync re-checks whether the user opened the app. */
const FOREGROUND_PROBE_MS: number = 5000;

/**
 * Background sync entry (延迟任务). Runs in its own extension process and is
 * limited to ~2 minutes per callback.
 *
 * L1 (no heartbeat file): only a system process-state query is used —
 *   - before touching the DB, and
 *   - every 5s while syncing (cooperative abort).
 * L2: the sync itself takes the cross-process DB lease, so it cannot overlap
 * the UI process' own sync.
 */
export default class WorkSchedulerAbility extends WorkSchedulerExtensionAbility {
  private probeTimer: number = -1;
  private probing: boolean = false;

  onWorkStart(workInfo: workScheduler.WorkInfo): void {
    // This extension runs in its own process: localise notifications and
    // repository messages independently from EntryAbility.
    initI18n(this.context);
    resetBackgroundSyncStop();
    this.run(workInfo).catch((error: Error) => {
      Logger.error(`[BgSync] Background sync failed: ${error.message}`);
    });
  }

  onWorkStop(workInfo: workScheduler.WorkInfo): void {
    // 2-minute timeout or an explicit stopWork: stop at the next checkpoint.
    markBackgroundSyncAborted();
  }

  private async run(workInfo: workScheduler.WorkInfo): Promise<void> {
    let accountId: string = WorkSchedulerAbility.accountIdOf(workInfo);
    Logger.info(`[BgSync] onWorkStart accountId='${accountId}' params=${JSON.stringify(workInfo.parameters ?? {})}`);
    const context: common.Context = this.context;
    if (await isAppForeground(context)) {
      Logger.info(`[BgSync] Background sync skipped (app foreground) account=${accountId}`);
      return;
    }
    try {
      await initBackgroundAppData(context);
    } catch (error) {
      Logger.error(`[BgSync] Background init failed: ${(error as Error).message}`);
      return;
    }
    // Re-check after the (async) bootstrap: the user may have opened the app,
    // or the system may have cancelled the task (onWorkStop) while we initialised.
    if (await isAppForeground(context) || backgroundSyncAborted()) {
      Logger.info(`[BgSync] Background sync skipped after init account=${accountId}`);
      return;
    }
    if (accountId.length === 0) {
      // The dumper test path may omit parameters; fall back to the active
      // account so the callback is still verifiable on-device.
      const active = await accountRepository.active();
      accountId = active !== undefined ? active.id : '';
      if (accountId.length === 0) {
        Logger.warn('[BgSync] No account to sync (no parameter and no active account)');
        return;
      }
    }
    beginBackgroundSync();
    // Leave ~10s of the 2-minute window for lease release, notification, badge
    // and re-arming; otherwise the system kills the process mid-sync.
    setBackgroundDeadline(Date.now() + 110000);
    this.startForegroundProbe(context);
    Logger.info(`[BgSync] Background sync start account=${accountId}`);
    try {
      const result: SyncResult = await rssRepository.syncAccount(accountId, true);
      Logger.info(`[BgSync] Background sync done account=${accountId} new=${result.newArticles} failed=${result.failed}`);
      await rssRepository.cleanExpiredArticlesForAccount(accountId);
      const account = await database.getAccount(accountId);
      // Launcher badge reflects the ACTIVE account (may differ from the one
      // this task synced); show the same total in the notification so "added"
      // and "what I see after opening" cannot look inconsistent.
      const activeUnread: number = await rssRepository.unreadCountWithPending();
      await setAppIconBadge(activeUnread);
      await NotificationHelper.notifyBackgroundSummary(
        account !== undefined ? account.name : '', result.unreadArticles, result.failed,
        result.newByFeed, accountId
      );
      // Keep home-screen cards fresh after a background sync.
      await refreshWidgets(context);
    } catch (error) {
      Logger.warn(`[BgSync] Background sync aborted/failed: ${(error as Error).message}`);
    } finally {
      this.stopForegroundProbe();
      endBackgroundSync();
      // Re-arm explicitly after every run. Relying on the system's repeat flag
      // alone was observed to execute only once on some builds; stopping and
      // starting the same workId from the extension guarantees a fresh 2h cycle
      // even when the repeat metadata is dropped or throttled.
      try {
        const current: Account | undefined = await database.getAccount(accountId);
        if (current !== undefined && !isAccountDeleted(accountId)) {
          await ensureScheduled(current);
          Logger.info(`[BgSync] re-armed account=${accountId}`);
        }
      } catch (error) {
        Logger.warn(`[BgSync] re-arm failed: ${(error as Error).message}`);
      }
    }
  }

  private startForegroundProbe(context: common.Context): void {
    this.probeTimer = setInterval((): void => {
      this.probe(context);
    }, FOREGROUND_PROBE_MS);
  }

  private async probe(context: common.Context): Promise<void> {
    if (this.probing) {
      return;
    }
    this.probing = true;
    try {
      if (await isAppForeground(context)) {
        markBackgroundSyncAborted();
      }
    } finally {
      this.probing = false;
    }
  }

  private stopForegroundProbe(): void {
    if (this.probeTimer !== -1) {
      clearInterval(this.probeTimer);
      this.probeTimer = -1;
    }
  }

  private static accountIdOf(workInfo: workScheduler.WorkInfo): string {
    try {
      if (workInfo.parameters === undefined) {
        return '';
      }
      // The delayed-task service hands parameters back as a JSON STRING
      // (JSON.stringify of it produced an extra quoted layer, so the accountId
      // was always empty and we silently fell back to the active account).
      const raw: string = typeof workInfo.parameters === 'string'
        ? String(workInfo.parameters)
        : JSON.stringify(workInfo.parameters);
      if (raw.length === 0) {
        return '';
      }
      const params: WorkParameters = JSON.parse(raw) as WorkParameters;
      return typeof params.accountId === 'string' ? params.accountId : '';
    } catch (error) {
      return '';
    }
  }
}
