import { Article } from './Models';

/** Ids to mark read for the long-press menu's "标记上面/下面为已读".
 *
 *  Selection is POSITIONAL on the loaded list snapshot (the same philosophy
 *  as the reading neighbors via ReadingParam.listIds): "above"/"below" are
 *  row positions in the visible order, self and already-read rows are
 *  excluded. With distinct publishedAt timestamps this yields the same set as
 *  Android's date comparison (the list is sorted by publishedAt); the
 *  deviation is deliberate for ties: Android's strict `date < article.date`
 *  skips adjacent rows whose publishedAt EQUALS the pressed row (same-feed
 *  sync batches share timestamps easily), which left the row directly below
 *  immune to "标记下面为已读". Ties follow the menu label instead.
 *
 *  Pure function so the tie behavior is unit-testable. */
export function selectMarkDirectionIds(articles: Article[], pressedId: string, above: boolean): string[] {
  let pressedIndex: number = -1;
  for (let i: number = 0; i < articles.length; i++) {
    if (articles[i].id === pressedId) {
      pressedIndex = i;
      break;
    }
  }
  if (pressedIndex < 0) {
    return [];
  }
  const ids: string[] = [];
  for (let i: number = 0; i < articles.length; i++) {
    if (i === pressedIndex || articles[i].isRead) {
      continue;
    }
    // "Above"/"below" in the visible order regardless of sort direction:
    // above = rows before the pressed row, below = rows after it.
    if (above ? i < pressedIndex : i > pressedIndex) {
      ids.push(articles[i].id);
    }
  }
  return ids;
}
