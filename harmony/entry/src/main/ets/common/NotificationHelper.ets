import { notificationManager } from '@kit.NotificationKit';
import { wantAgent, WantAgent } from '@kit.AbilityKit';
import { Logger } from './Logger';
import { backgroundSummaryText } from './NotificationSummary';

/** In-app notifications for sync results (background summary only). */
export class NotificationHelper {
  /** Fixed id so repeated background runs replace the previous summary. */
  private static readonly BACKGROUND_SUMMARY_ID: number = 9001;

  /** One stable summary notification for a finished background sync. Reusing
   *  the id replaces the previous summary instead of stacking one per run. */
  static async notifyBackgroundSummary(
    accountName: string, unreadArticles: number, failedFeeds: number
  ): Promise<void> {
    const text: string = backgroundSummaryText(unreadArticles, failedFeeds);
    if (text.length === 0) {
      return;
    }
    let enabled: boolean = false;
    try {
      enabled = await notificationManager.isNotificationEnabled();
    } catch (error) {
      return;
    }
    if (!enabled) {
      return;
    }
    try {
      // Publishing over an existing id only updates it silently (no alert), so
      // a second background run would look like "no notification". Cancel the
      // old summary first, then publish a fresh alert with the same id so the
      // shade never accumulates one notification per run.
      try {
        await notificationManager.cancel(NotificationHelper.BACKGROUND_SUMMARY_ID);
      } catch (error) {
        // Nothing to replace.
      }
      // Tapping the summary brings the app back to the foreground.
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
        id: NotificationHelper.BACKGROUND_SUMMARY_ID,
        // DEFAULT/OTHER_TYPES slots are silent. SERVICE_INFORMATION is the
        // service-reminder slot that supports ringtone (and vibration) alerts
        // while still respecting the user's per-app/channel switches.
        notificationSlotType: notificationManager.SlotType.SERVICE_INFORMATION,
        content: {
          notificationContentType: notificationManager.ContentType.NOTIFICATION_CONTENT_BASIC_TEXT,
          normal: {
            title: accountName.length > 0 ? `后台同步完成 · ${accountName}` : '后台同步完成',
            text: text,
          },
        },
      };
      if (clickAgent !== undefined) {
        request.wantAgent = clickAgent;
      }
      await notificationManager.publish(request);
    } catch (error) {
      Logger.warn(`[BgSync] Publish background summary failed: ${(error as Error).message}`);
    }
  }


}
