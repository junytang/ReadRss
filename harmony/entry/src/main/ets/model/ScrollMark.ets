import { Article } from './Models';

/**
 * Indices of the UNREAD articles sitting ABOVE the viewport top, for the
 * mark-as-read-on-scroll sweep.
 *
 * Semantics mirror Android FlowPage.kt exactly: every time scrolling stops,
 * re-sweep EVERYTHING above the first visible row and mark the unread ones
 * read — no cursor, no mark-once. A cursor made a manually-reverted row
 * (scroll-marked read, then hand-marked unread) permanently immune to scroll
 * marking once it sat above the cursor, which diverges from Android: there
 * the next scroll stop re-marks it. Already-read rows above the viewport are
 * skipped here (Android re-writes them idempotently into its diff map;
 * skipping is the same observable behavior with no redundant writes).
 *
 * The caller guards against stale viewport reports before calling: the
 * reported index must belong to the current array generation
 * (firstVisibleGen === layoutGen), and marking runs only on
 * ScrollState.Idle in the unread filter.
 */
export function collectScrollMarkIndices(articles: Article[], start: number): number[] {
  const indices: number[] = [];
  const limit: number = Math.min(start, articles.length);
  for (let i: number = 0; i < limit; i++) {
    if (!articles[i].isRead) {
      indices.push(i);
    }
  }
  return indices;
}
