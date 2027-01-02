import { notificationManager } from '@kit.NotificationKit';
import { common, wantAgent, WantAgent, Want } from '@kit.AbilityKit';
import { Logger } from './Logger';
import { backgroundSummaryText, notificationIdForFeed } from './NotificationSummary';
import { t } from './I18n';
import { settingsStore } from '../data/SettingsStore';
import { FeedNewCount } from '../rss/SyncService';
import {
  PARAM_ACCOUNT, PARAM_ID, PARAM_ROUTE, ROUTE_KIND_FEED, ROUTE_KIND_FILTER, ROUTE_KIND_MARK_FEED_READ,
} from './AppRouter';

/** Target route attached to a notification / action button want. */
interface NotifRoute {
  kind: string;
  id: string;
  accountId: string;
}

/** In-app notifications for sync results. */
export class NotificationHelper {
  /** Fixed id so repeated background runs replace the previous summary. */
  private static readonly BACKGROUND_SUMMARY_ID: number = 9001;
  /** Cap per-feed notifications from one run (the rest still show as unread badges). */
  private static readonly MAX_PER_FEED_NOTIFICATIONS: number = 6;

  /** Build the WantAgent for a notification tap (requestCode 0) or action
   *  button (requestCode 1). The route travels as want parameters so
   *  EntryAbility can hand it to AppRouter on cold start (onCreate) and while
   *  the app is already running (onNewWant). */
  private static async agentFor(route: NotifRoute | undefined,
    requestCode: number): Promise<WantAgent | undefined> {
    try {
      const params: Record<string, Object> = {};
      if (route !== undefined) {
        params[PARAM_ROUTE] = route.kind;
        if (route.id.length > 0) {
          params[PARAM_ID] = route.id;
        }
        if (route.accountId.length > 0) {
          params[PARAM_ACCOUNT] = route.accountId;
        }
      }
      const want: Want = {
        bundleName: 'me.ash.reader.harmony',
        abilityName: 'EntryAbility',
        parameters: params,
      };
      const agentInfo: wantAgent.WantAgentInfo = {
        wants: [want],
        actionType: wantAgent.OperationType.START_ABILITY,
        requestCode: requestCode,
        actionFlags: [wantAgent.WantAgentFlags.UPDATE_PRESENT_FLAG],
      };
      return await wantAgent.getWantAgent(agentInfo);
    } catch (error) {
      Logger.warn(`[BgSync] Build notification wantAgent failed: ${(error as Error).message}`);
      return undefined;
    }
  }

  /** Publish one basic-text notification that opens the app when tapped.
   *  Cancels the same id first so a replaced notification alerts again.
   *  `route` makes the tap land on a specific screen; `actionTitle` +
   *  `actionRoute` add a single action button (e.g. "mark all read"). */
  private static async publish(id: number, title: string, text: string,
    route?: NotifRoute, actionTitle?: string, actionRoute?: NotifRoute): Promise<void> {
    try {
      // Publishing over an existing id only updates it silently (no alert), so
      // a second run would look like "no notification". Cancel first, then
      // publish a fresh alert with the same id so the shade never accumulates.
      await notificationManager.cancel(id);
    } catch (error) {
      // Nothing to replace.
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
    const clickAgent: WantAgent | undefined = await NotificationHelper.agentFor(route, 0);
    if (clickAgent !== undefined) {
      request.wantAgent = clickAgent;
    }
    if (actionTitle !== undefined && actionTitle.length > 0) {
      const actionAgent: WantAgent | undefined =
        await NotificationHelper.agentFor(actionRoute, 1);
      if (actionAgent !== undefined) {
        const button: notificationManager.NotificationActionButton = {
          title: actionTitle,
          wantAgent: actionAgent,
        };
        request.actionButtons = [button];
      }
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
   * When the sync reports per-feed new article counts (`newByFeed`, quiet feeds
   * already excluded) each source gets its own notification with a stable id,
   * tapping opens that feed and the action button marks the whole feed as read
   * for the synced account. The summary notification covers failed feeds and
   * protocols without per-feed data.
   */
  static async notifyBackgroundSummary(
    accountName: string, unreadArticles: number, failedFeeds: number,
    newByFeed?: FeedNewCount[], accountId: string = ''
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
        const openRoute: NotifRoute = {
          kind: ROUTE_KIND_FEED, id: entry.feedId, accountId: accountId,
        };
        const readRoute: NotifRoute = {
          kind: ROUTE_KIND_MARK_FEED_READ, id: entry.feedId, accountId: accountId,
        };
        await NotificationHelper.publish(
          notificationIdForFeed(entry.feedId), title, t('notif_feed_new_articles', entry.count),
          openRoute, t('notif_action_mark_read'), readRoute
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
    const summaryRoute: NotifRoute | undefined = notifyNew && unreadArticles > 0
      ? { kind: ROUTE_KIND_FILTER, id: 'unread', accountId: accountId }
      : undefined;
    await NotificationHelper.publish(
      NotificationHelper.BACKGROUND_SUMMARY_ID, summaryTitle, text, summaryRoute
    );
  }

  /** Ask the system for notification permission (the in-app dialog). Returns
   *  whether notifications are enabled afterwards; never throws. */
  static async requestPermission(context: common.UIAbilityContext): Promise<boolean> {
    try {
      if (await notificationManager.isNotificationEnabled()) {
        return true;
      }
      await notificationManager.requestEnableNotification(context);
      return await notificationManager.isNotificationEnabled();
    } catch (error) {
      Logger.warn(`Notification permission request failed: ${(error as Error).message}`);
      return false;
    }
  }
}
