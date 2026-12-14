import { describe, it, expect } from '@ohos/hypium';
import { Article } from '../main/ets/model/Models';
import { collectScrollMarkIndices } from '../main/ets/model/ScrollMark';

/**
 * Regression tests for the scroll-mark sweep. Semantics align with Android
 * FlowPage.kt: every scroll stop re-sweeps EVERYTHING above the first
 * visible row and marks the unread ones — no cursor, no mark-once. The old
 * id-cursor made a manually-reverted row (scroll-marked read, then
 * hand-marked unread) permanently immune to scroll marking once it sat
 * above the cursor, which diverged from Android (the 滚出屏幕手动标未读后
 * 再滚出仍为未读 report).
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

function makeList(count: number, readPrefix: number): Article[] {
  const list: Article[] = [];
  for (let i: number = 0; i < count; i++) {
    list.push(makeArticle(`id${i}`, 1000 - i, i < readPrefix));
  }
  return list;
}

export default function scrollMarkTest(): void {
  describe('ScrollMark', () => {
    it('sweeps every unread row above the viewport top, skips read rows', 0, () => {
      const articles: Article[] = [
        makeArticle('a', 500, true), // already read above: skipped
        makeArticle('b', 400, false),
        makeArticle('c', 300, true), // already read: skipped
        makeArticle('d', 200, false),
        makeArticle('e', 100, false), // viewport top: excluded (still visible)
      ];
      const indices: number[] = collectScrollMarkIndices(articles, 4);
      expect(indices.length).assertEqual(2);
      expect(indices[0]).assertEqual(1);
      expect(indices[1]).assertEqual(3);
    });

    it('a manually-unread row above the viewport is re-swept (Android alignment)', 0, () => {
      // Scroll marked everything above read; the user hand-reverted 'id1'
      // (index 1) to unread. The next scroll stop must re-mark it —
      // the old cursor design made it permanently immune.
      const articles: Article[] = makeList(10, 10);
      articles[1].isRead = false;
      const indices: number[] = collectScrollMarkIndices(articles, 8);
      expect(indices.length).assertEqual(1);
      expect(indices[0]).assertEqual(1);
    });

    it('steady-state scrolling flips only the newly exited rows', 0, () => {
      // Everything above the viewport already read: the sweep is empty —
      // same flip set the old cursor produced, no extra marking work.
      const articles: Article[] = makeList(30, 20);
      const indices: number[] = collectScrollMarkIndices(articles, 20);
      expect(indices.length).assertEqual(0);
    });

    it('at the top (start 0) nothing is swept', 0, () => {
      const articles: Article[] = makeList(5, 0);
      expect(collectScrollMarkIndices(articles, 0).length).assertEqual(0);
      expect(collectScrollMarkIndices([], 0).length).assertEqual(0);
    });

    it('an out-of-range viewport report sweeps at most the array length', 0, () => {
      const articles: Article[] = makeList(5, 2);
      const indices: number[] = collectScrollMarkIndices(articles, 99);
      expect(indices.length).assertEqual(3);
      expect(indices[0]).assertEqual(2);
      expect(indices[2]).assertEqual(4);
    });
  });
}
