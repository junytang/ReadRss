import { notificationManager } from '@kit.NotificationKit';
import { wantAgent, WantAgent } from '@kit.AbilityKit';
import { Logger } from './Logger';
import { backgroundSummaryText, notificationIdForFeed } from './NotificationSummary';
import { t } from './I18n';
import { settingsStore } from '../data/SettingsStore';
import { FeedNewCount } from '../rss/SyncService';

/** In-app notifications for sync results. */
export class NotificationHelper {
  /** Fixed id so repeated background runs replace the previous summary. */
  private static readonly BACKGROUND_SUMMARY_ID: number = 9001;
  /** Cap per-feed notifications from one run (the rest still show as unread badges). */
  private static readonly MAX_PER_FEED_NOTIFICATIONS: number = 6;

  /** Publish one basic-text notification that opens the app when tapped.
   *  Cancels the same id first so a replaced notification alerts again. */
  private static async publish(id: number, title: string, text: string): Promise<void> {
    try {
      // Publishing over an existing id only updates it silently (no alert), so
      // a second run would look like "no notification". Cancel first, then
      // publish a fresh alert with the same id so the shade never accumulates.
      await notificationManager.cancel(id);
    } catch (error) {
      // Nothing to replace.
    }
    // Tapping the notification brings the app back to the foreground.
    let clickAgent: WantAgent | undefined = undefined;
    try {
      const agentInfo: wantAgent.WantAgentInfo = {
        wants: [{
          bundleName: 'me.ash.reader.harmony',
          abilityName: 'EntryAbility',
        }],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: 0,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      clickAgent = await wantAgent.getWantAgent(agentInfo);
    } catch (error) {
      Logger.warn(`[BgSync] Build notification wantAgent failed: ${(error as Error).message}`);
    }
    const request: notificationManager.NotificationRequest = {
      id: id,
      // DEFAULT/OTHER_TYPES slots are silent. SERVICE_INFORMATION is the
      // service-reminder slot that supports ringtone (and vibration) alerts
      // while still respecting the user's per-app/channel switches.
      notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
      content: {
        notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
        normal: {
          title: title,
          text: text,
        },
      },
    };
    if (clickAgent !== undefined) {
      request.wantAgent = clickAgent;
    }
    try {
      await notificationManager.publish(request);
    } catch (error) {
      Logger.warn(`[BgSync] Publish notification failed: ${(error as Error).message}`);
    }
  }

  /**
   * Notify the result of a finished background sync.
   *
   * Refinement over the single summary: when the sync reports per-feed new
   * article counts (`newByFeed`, quiet feeds already excluded) and the user
   * enabled new-article notifications, each source gets its own notification
   * (stable id per feed, tapping opens the app). The summary notification is
   * still used for failed feeds and for protocols without per-feed data.
   */
  static async notifyBackgroundSummary(
    accountName: string, unreadArticles: number, failedFeeds: number,
    newByFeed?: FeedNewCount[]
  ): Promise<void> {
    let enabled: boolean = false;
    try {
      enabled = await notificationManager.isNotificationEnabled();
    } catch (error) {
      return;
    }
    if (!enabled) {
      return;
    }
    const notifyNew: boolean = settingsStore.get().notifyNewArticles;
    const perFeed: FeedNewCount[] = newByFeed ?? [];
    const summaryTitle: string = accountName.length > 0
      ? t('notif_background_sync_title_account', accountName)
      : t('notif_background_sync_title');
    if (notifyNew && perFeed.length > 0) {
      let published: number = 0;
      for (const entry of perFeed) {
        if (entry.count <= 0) {
          continue;
        }
        if (published >= NotificationHelper.MAX_PER_FEED_NOTIFICATIONS) {
          break;
        }
        const title: string = entry.feedTitle.length > 0 ? entry.feedTitle : summaryTitle;
        await NotificationHelper.publish(
          notificationIdForFeed(entry.feedId), title, t('notif_feed_new_articles', entry.count)
        );
        published += 1;
      }
      if (failedFeeds > 0) {
        await NotificationHelper.publish(
          NotificationHelper.BACKGROUND_SUMMARY_ID, summaryTitle,
          backgroundSummaryText(0, failedFeeds)
        );
      }
      return;
    }
    const text: string = backgroundSummaryText(notifyNew ? unreadArticles : 0, failedFeeds);
    if (text.length === 0) {
      return;
    }
    await NotificationHelper.publish(NotificationHelper.BACKGROUND_SUMMARY_ID, summaryTitle, text);
  }
}
