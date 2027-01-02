import { t } from './I18n';

/** Text for the single background-sync summary notification. Pure so the
 *  wording/edge cases are unit-tested without the notification kit.
 *  Returns '' when there is nothing worth notifying. */
export function backgroundSummaryText(newArticles: number, failedFeeds: number): string {
  const added: number = Math.max(0, newArticles);
  const failed: number = Math.max(0, failedFeeds);
  if (added === 0 && failed === 0) {
    return '';
  }
  if (added > 0) {
    return failed > 0
      ? t('notif_new_unread_failed', added, failed)
      : t('notif_new_unread', added);
  }
  return t('notif_failed_feeds', failed);
}

/** Stable notification id for one feed's new-article notification
 *  (20000..29999). Derived from the feed id so repeated background runs
 *  replace the same slot instead of stacking one notification per run. */
export function notificationIdForFeed(feedId: string): number {
  let hash: number = 0;
  for (let i: number = 0; i < feedId.length; i++) {
    hash = (hash * 31 + feedId.charCodeAt(i)) % 1000000007;
  }
  return 20000 + (hash % 10000);
}
