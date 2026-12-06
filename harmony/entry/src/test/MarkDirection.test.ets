import { describe, it, expect } from '@ohos/hypium';
import { Article } from '../main/ets/model/Models';
import { selectMarkDirectionIds } from '../main/ets/model/MarkDirection';

/**
 * Regression tests for the "标记以上/以下为已读" selection: the row DIRECTLY
 * below the pressed row must be included even when its publishedAt equals the
 * pressed row (Android's strict date comparison skipped it — the reported bug
 * where only the second-to-last row stayed unread and "could not be marked"),
 * selection must be positional on the loaded snapshot, and self/read rows must
 * be excluded.
 */

function makeArticle(id: string, publishedAt: number, isRead: boolean): Article {
  return {
    id: id,
    feedId: 'feed',
    feedTitle: 'Feed',
    title: `Title ${id}`,
    author: '',
    link: '',
    summary: '',
    content: '',
    fullContent: '',
    imageUrl: '',
    publishedAt: publishedAt,
    isRead: isRead,
    isStarred: false,
  };
}

export default function markDirectionTest(): void {
  describe('MarkDirection', () => {
    it('mark-below selects unread rows after the pressed row only', 0, () => {
      const articles: Article[] = [
        makeArticle('a', 500, false),
        makeArticle('b', 400, false), // pressed
        makeArticle('c', 300, false),
        makeArticle('d', 200, true), // already read
        makeArticle('e', 100, false),
      ];
      const ids: string[] = selectMarkDirectionIds(articles, 'b', false);
      expect(ids.length).assertEqual(2);
      expect(ids[0]).assertEqual('c');
      expect(ids[1]).assertEqual('e');
    });

    it('mark-below includes the row with an EQUAL publishedAt directly below (tie regression)', 0, () => {
      // Same-feed sync batches share timestamps: the strict date comparison
      // skipped the adjacent tie row, leaving it immune to mark-below.
      const articles: Article[] = [
        makeArticle('pressed', 400, false),
        makeArticle('tie', 400, false),
        makeArticle('older', 100, false),
      ];
      const ids: string[] = selectMarkDirectionIds(articles, 'pressed', false);
      expect(ids.length).assertEqual(2);
      expect(ids[0]).assertEqual('tie');
      expect(ids[1]).assertEqual('older');
    });

    it('mark-above selects unread rows before the pressed row only', 0, () => {
      const articles: Article[] = [
        makeArticle('a', 500, false),
        makeArticle('b', 400, true), // already read above
        makeArticle('c', 300, false), // pressed
        makeArticle('d', 200, false),
      ];
      const ids: string[] = selectMarkDirectionIds(articles, 'c', true);
      expect(ids.length).assertEqual(1);
      expect(ids[0]).assertEqual('a');
    });

    it('mark-above includes an EQUAL-timestamp row directly above', 0, () => {
      const articles: Article[] = [
        makeArticle('tie', 400, false),
        makeArticle('pressed', 400, false),
      ];
      const ids: string[] = selectMarkDirectionIds(articles, 'pressed', true);
      expect(ids.length).assertEqual(1);
      expect(ids[0]).assertEqual('tie');
    });

    it('the pressed row itself is never selected in either direction', 0, () => {
      const articles: Article[] = [
        makeArticle('a', 500, false),
        makeArticle('pressed', 400, false),
        makeArticle('c', 300, false),
      ];
      const below: string[] = selectMarkDirectionIds(articles, 'pressed', false);
      const above: string[] = selectMarkDirectionIds(articles, 'pressed', true);
      expect(below.indexOf('pressed')).assertEqual(-1);
      expect(above.indexOf('pressed')).assertEqual(-1);
    });

    it('unknown pressed id selects nothing', 0, () => {
      const articles: Article[] = [makeArticle('a', 500, false)];
      expect(selectMarkDirectionIds(articles, 'missing', false).length).assertEqual(0);
      expect(selectMarkDirectionIds(articles, 'missing', true).length).assertEqual(0);
    });

    it('all-below-read yields an empty selection (no-op)', 0, () => {
      const articles: Article[] = [
        makeArticle('pressed', 400, false),
        makeArticle('c', 300, true),
        makeArticle('d', 200, true),
      ];
      expect(selectMarkDirectionIds(articles, 'pressed', false).length).assertEqual(0);
    });
  });
}
