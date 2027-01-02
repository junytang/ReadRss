import { describe, it, expect } from '@ohos/hypium';
import { backgroundSummaryText } from '../main/ets/common/NotificationSummary';
import { setStringResolverForTest } from '../main/ets/common/I18n';

/** Run with a resolver that renders `key(arg1,arg2)` so both the chosen
 *  resource and its format arguments are asserted. */
function withKeyArgs(run: () => void): void {
  setStringResolverForTest((key: string, args: (string | number)[]): string =>
    args.length > 0 ? `${key}(${args.join(',')})` : key);
  try {
    run();
  } finally {
    setStringResolverForTest(undefined);
  }
}

/** Wording of the single background-sync notification. Pure formatting kept
 *  out of NotificationHelper so it can be tested without the notification kit. */
export default function notificationSummaryTest(): void {
  describe('NotificationSummary', () => {
    it('nothing new and no failures means no notification', 0, () => {
      expect(backgroundSummaryText(0, 0)).assertEqual('');
    });

    it('reports the number of new articles', 0, () => {
      withKeyArgs(() => {
        expect(backgroundSummaryText(12, 0)).assertEqual('notif_new_unread(12)');
      });
    });

    it('reports both new articles and failed feeds', 0, () => {
      withKeyArgs(() => {
        expect(backgroundSummaryText(3, 2)).assertEqual('notif_new_unread_failed(3,2)');
      });
    });

    it('reports failures only when nothing new arrived', 0, () => {
      withKeyArgs(() => {
        expect(backgroundSummaryText(0, 4)).assertEqual('notif_failed_feeds(4)');
      });
    });

    it('clamps negative counts', 0, () => {
      withKeyArgs(() => {
        expect(backgroundSummaryText(-1, -2)).assertEqual('');
        expect(backgroundSummaryText(-1, 2)).assertEqual('notif_failed_feeds(2)');
      });
    });
  });
}
