import { notificationManager } from '@kit.NotificationKit';
import { Logger } from './Logger';

/** Launcher icon badge for the active account's unread count. A count of 0
 *  clears the badge. Failures (notifications disabled / launcher without badge
 *  support) are non-fatal and only logged. */
export async function setAppIconBadge(count: number): Promise<void> {
  const value: number = Number.isFinite(count) ? Math.max(0, Math.floor(count)) : 0;
  try {
    await notificationManager.setBadgeNumber(value);
  } catch (error) {
    Logger.warn(`[Badge] setBadgeNumber(${value}) failed: ${(error as Error).message}`);
  }
}
