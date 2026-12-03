import { Article } from '../model/Models';
import { rssRepository } from './RssRepository';
import { Logger } from '../common/Logger';

/** A queued fetch together with the list index where it entered the viewport. */
interface PendingFetch {
  id: string;
  index: number;
}

/**
 * Sliding-window article-BODY prefetcher.
 *
 * During scroll it only backfills the SERVER-provided body (one batched request
 * via rssRepository.ensureArticlesContents) for the rows just below the
 * viewport, so opening one usually has its body already cached.
 *
 * It deliberately does NOT fetch the origin web page or run the DOM extractor
 * ahead of a tap. That is multi-hundred-KB decode + parse work per row; doing it
 * for a whole window on every scroll produced one origin request per row and
 * large transient heap spikes (the shared-heap OOM while scrolling). Full-text
 * extraction is deferred to ReadingView, which fetches it in the background when
 * the article is actually opened. This keeps scroll-time requests to a single
 * batched body call and removes the per-row parse allocation entirely.
 */
class ReadYouFullContentPrefetcher {
  /** One extra screen of bodies ahead; a big window re-queued a request per row. */
  private static readonly BUFFER_MULTIPLIER: number = 1;
  private static readonly DEFAULT_BUFFER: number = 6;
  private static readonly MAX_BUFFER: number = 10;

  // Cap the tracking sets. They only exist to avoid duplicate fetches; once a
  // user scrolls far, old ids are irrelevant.
  private static readonly MAX_TRACKED: number = 300;
  // Bound the pending queue so a fast scroll cannot accumulate requests for
  // rows the user has already scrolled past.
  private static readonly MAX_PENDING: number = 48;

  /** Ids whose server body has already been requested this session (filled or
   *  not). Prevents re-queueing the same rows on every Idle/expand. */
  private done: Set<string> = new Set<string>();
  private failed: Set<string> = new Set<string>();
  private inFlight: Set<string> = new Set<string>();
  private running: boolean = false;
  private pending: PendingFetch[] = [];
  /** id -> index at which it was last seen in/near the viewport. */
  private lastSeen: Map<string, number> = new Map<string, number>();

  /** Evict the entries farthest from the current viewport, not the oldest by
   *  insertion order. A pure FIFO eviction dropped still-visible failed ids
   *  first, so scrolling back re-queued them and re-hit the server. */
  private trimTracking(currentIndex: number): void {
    this.evictFarthest(this.done, currentIndex);
    this.evictFarthest(this.failed, currentIndex);
  }

  private evictFarthest(tracked: Set<string>, currentIndex: number): void {
    while (tracked.size > ReadYouFullContentPrefetcher.MAX_TRACKED) {
      let farthest: string | undefined = undefined;
      let farthestDist: number = -1;
      tracked.forEach((id: string): void => {
        const seen: number | undefined = this.lastSeen.get(id);
        // An id without a position is considered farthest away.
        const dist: number = seen === undefined ? 1e12 : Math.abs(seen - currentIndex);
        if (dist > farthestDist) {
          farthestDist = dist;
          farthest = id;
        }
      });
      if (farthest === undefined) {
        return;
      }
      tracked.delete(farthest);
      this.lastSeen.delete(farthest);
    }
  }

  /** Drop queued entries that have scrolled far away, keeping only the ones
   *  nearest the viewport. inFlight tasks are already running and untouched.
   *  Also drop their lastSeen entries: a pending id that is discarded here
   *  never reaches done/failed, so otherwise its lastSeen record would leak
   *  and grow without bound over a long scrolling session. */
  private trimPending(currentIndex: number): void {
    while (this.pending.length > ReadYouFullContentPrefetcher.MAX_PENDING) {
      let worst: number = 0;
      let worstDist: number = -1;
      for (let i: number = 0; i < this.pending.length; i++) {
        const dist: number = Math.abs(this.pending[i].index - currentIndex);
        if (dist > worstDist) {
          worstDist = dist;
          worst = i;
        }
      }
      const dropped: PendingFetch = this.pending[worst];
      this.pending.splice(worst, 1);
      this.lastSeen.delete(dropped.id);
    }
  }

  /**
   * Queue the forward window for a body backfill and drain it.
   * @param articles the (lightweight) list rows.
   * @param firstVisibleIndex index of the first row on screen.
   * @param visibleCount rows currently on screen; when unknown a default buffer
   *                     is used until the first scroll event.
   * @returns the drain promise so callers/tests can await the batched request.
   */
  ensureWindow(
    articles: Article[], firstVisibleIndex: number, visibleCount?: number
  ): Promise<void> {
    if (articles.length === 0) {
      return Promise.resolve();
    }
    const buffer: number = visibleCount && visibleCount > 0
      ? Math.min(
          Math.max(visibleCount * ReadYouFullContentPrefetcher.BUFFER_MULTIPLIER,
            ReadYouFullContentPrefetcher.DEFAULT_BUFFER),
          ReadYouFullContentPrefetcher.MAX_BUFFER
        )
      : ReadYouFullContentPrefetcher.DEFAULT_BUFFER;
    // Only the visible window and the rows just below it. Scanning from index 0
    // made every scroll event re-queue the whole list once old ids had been
    // evicted from the tracking sets — hundreds of requests per scroll.
    const start: number = Math.max(0, firstVisibleIndex);
    const end: number = Math.min(articles.length, start + buffer);
    const newly: PendingFetch[] = [];
    for (let i: number = start; i < end; i++) {
      const id: string = articles[i].id;
      // Touch on every sighting so "distance from viewport" is accurate.
      this.lastSeen.set(id, i);
      if (articles[i].fullContent.length > 0) {
        this.done.add(id);
        continue;
      }
      if (!this.done.has(id) && !this.failed.has(id) && !this.inFlight.has(id)
        && !this.pending.some((p: PendingFetch): boolean => p.id === id)) {
        newly.push({ id: id, index: i });
      }
    }
    // Items newly required by scrolling take priority over the initial backfill.
    for (let i: number = newly.length - 1; i >= 0; i--) {
      this.pending.unshift(newly[i]);
    }
    this.trimTracking(start);
    this.trimPending(start);
    return this.drain();
  }

  private async drain(): Promise<void> {
    if (this.running) {
      return;
    }
    this.running = true;
    try {
      // Tier-1 only: batch the server-provided body for every queued id in one
      // call (the service chunks internally). No origin fetch, no DOM parse —
      // full-text extraction happens in ReadingView when the article is opened.
      while (this.pending.length > 0) {
        const ids: string[] = this.pending.splice(0, this.pending.length)
          .map((item: PendingFetch): string => item.id);
        for (const id of ids) {
          this.inFlight.add(id);
        }
        try {
          await rssRepository.ensureArticlesContents(ids);
          for (const id of ids) {
            this.done.add(id);
          }
        } catch (error) {
          Logger.warn(`Prefetch body backfill failed: ${(error as Error).message}`);
          for (const id of ids) {
            this.failed.add(id);
            this.lastSeen.delete(id);
          }
        } finally {
          for (const id of ids) {
            this.inFlight.delete(id);
          }
        }
      }
    } finally {
      this.running = false;
    }
  }
}

export const fullContentPrefetcher: ReadYouFullContentPrefetcher = new ReadYouFullContentPrefetcher();