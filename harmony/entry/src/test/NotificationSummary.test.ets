import { describe, it, expect } from '@ohos/hypium';
import { backgroundSummaryText } from '../main/ets/common/NotificationSummary';

/** Wording of the single background-sync notification. Pure formatting kept
 *  out of NotificationHelper so it can be tested without the notification kit. */
export default function notificationSummaryTest(): void {
  describe('NotificationSummary', () => {
    it('nothing new and no failures means no notification', 0, () => {
      expect(backgroundSummaryText(0, 0)).assertEqual('');
    });

    it('reports the number of new articles', 0, () => {
      expect(backgroundSummaryText(12, 0)).assertEqual('新增 12 篇未读文章');
    });

    it('reports both new articles and failed feeds', 0, () => {
      expect(backgroundSummaryText(3, 2)).assertEqual('新增 3 篇未读文章，2 个源失败');
    });

    it('reports failures only when nothing new arrived', 0, () => {
      expect(backgroundSummaryText(0, 4)).assertEqual('4 个源同步失败');
    });

    it('clamps negative counts', 0, () => {
      expect(backgroundSummaryText(-1, -2)).assertEqual('');
      expect(backgroundSummaryText(-1, 2)).assertEqual('2 个源同步失败');
    });
  });
}
