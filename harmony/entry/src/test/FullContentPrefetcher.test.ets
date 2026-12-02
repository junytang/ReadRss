import { describe, it, expect, MockKit, when } from '@ohos/hypium';
import { fullContentPrefetcher } from '../main/ets/rss/FullContentPrefetcher';
import { rssRepository } from '../main/ets/rss/RssRepository';
import { Article } from '../main/ets/model/Models';

function art(id: string): Article {
  return {
    id: id, feedId: 'f', feedTitle: 'F', title: id, author: '', link: '',
    summary: '', content: '', fullContent: '', imageUrl: '', publishedAt: 0,
    isRead: false, isStarred: false,
  };
}

/**
 * Locks the scroll-time prefetch contract: the window issues ONE batched
 * server-body request (ensureArticlesContents) for the forward window and
 * nothing else — no per-article body fetch, no origin full-text parse (that
 * is deferred to ReadingView on open). This is what keeps server requests
 * and transient memory low while scrolling a long list.
 */
export default function fullContentPrefetcherTest(): void {
  describe('FullContentPrefetcher scroll window', () => {
    it('backfills the body in one batch (no per-article/origin fetch)', 0, async () => {
      // Unique account prefix so the shared singleton's tracking sets do not
      // collide with other suites.
      const expected: string[] = ['pf$0', 'pf$1', 'pf$2', 'pf$3', 'pf$4', 'pf$5'];
      const articles: Article[] = expected.map((id: string): Article => art(id));

      const mock: MockKit = new MockKit();
      const bodyFn = mock.mockFunc(rssRepository, rssRepository.ensureArticlesContents);
      when(bodyFn)(expected).afterReturn(Promise.resolve());

      // visibleCount 5 -> buffer clamped to 6 -> the whole 6-row window.
      await fullContentPrefetcher.ensureWindow(articles, 0, 5);

      // Exactly one batched body request covering the window ids.
      mock.verify('ensureArticlesContents', [expected]).once();
      mock.clear(rssRepository);
    });
  });
}