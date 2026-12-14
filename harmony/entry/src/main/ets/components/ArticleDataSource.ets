import { Article } from '../model/Models';

/**
 * IDataSource backing the article list's LazyForEach.
 *
 * LazyForEach materialises only the visible rows (plus the List's cachedCount
 * window) and reuses a row's node when its key is unchanged, so a 500~1000
 * row list no longer eagerly builds every node the way ForEach did (the cause
 * of "scroll gets laggier the further you go").
 *
 * The component keeps `articles` as the canonical array and mirrors every
 * change here. Two notification paths:
 *  - replace(): full onDataReloaded — the row key is the article id only
 *    (RowIdentity), so every surviving row reuses its node and NO row is ever
 *    rebuilt by a reload; reused rows re-read state through their live
 *    lookups on the rowsTick the component bumps. Used when the whole set
 *    changes (load, filter/sort switch, sync batch).
 *  - notifyAppended(): per-index onDataAdd for a tail append — LazyForEach
 *    builds only the new rows and never re-keys the visible ones. A full
 *    onDataReloaded for appends re-anchored the List mid-scroll and made the
 *    screen blink whenever loadMore/expand landed during a fling.
 * notifyKeysChanged()/notifyIdsChanged() exist for read-status ticks, but with
 * an id-only key a row's key never changes, so both are no-ops on this build
 * — kept because the store's tick path still calls them and a future key
 * change (id collision handling, sort keys) would make them meaningful again.
 * `data` is the component's `articles` array BY REFERENCE (replace stores it
 * as-is), so in-place element writes are visible to getData immediately; the
 * component pushes appended rows itself and then calls notifyAppended.
 */
export class ArticleDataSource implements IDataSource {
  // Returned for out-of-range getData() calls (defensive; LazyForEach should
  // never ask) so a stray index renders a blank row instead of crashing.
  private static readonly EMPTY: Article = {
    id: '',
    feedId: '',
    feedTitle: '',
    title: '',
    author: '',
    link: '',
    summary: '',
    content: '',
    fullContent: '',
    imageUrl: '',
    publishedAt: 0,
    isRead: false,
    isStarred: false,
  };

  private data: Article[] = [];
  // Mirror of keyOf(data[i]) per index, kept in sync by every notification
  // path so notifyKeysChanged() can diff without re-keying unchanged rows.
  private keys: string[] = [];
  private readonly keyOf: (article: Article) => string;
  private listeners: DataChangeListener[] = [];

  constructor(keyOf: (article: Article) => string) {
    this.keyOf = keyOf;
  }

  totalCount(): number {
    return this.data.length;
  }

  getData(index: number): Article {
    if (index < 0 || index >= this.data.length) {
      return ArticleDataSource.EMPTY;
    }
    return this.data[index];
  }

  registerDataChangeListener(listener: DataChangeListener): void {
    if (this.listeners.indexOf(listener) < 0) {
      this.listeners.push(listener);
    }
  }

  unregisterDataChangeListener(listener: DataChangeListener): void {
    const index: number = this.listeners.indexOf(listener);
    if (index >= 0) {
      this.listeners.splice(index, 1);
    }
  }

  /** Replace the whole data set (new array reference). */
  replace(items: Article[]): void {
    this.data = items;
    this.keys = [];
    for (let i: number = 0; i < items.length; i++) {
      this.keys.push(this.keyOf(items[i]));
    }
    for (const listener of this.listeners) {
      listener.onDataReloaded();
    }
  }

  /** Notify that `count` items were appended to the tail of the data array.
   *  The caller has ALREADY pushed the items into the shared array; this only
   *  fires onDataAdd per new index so LazyForEach creates just the new tail
   *  rows without re-keying or re-anchoring the visible ones. */
  notifyAppended(count: number): void {
    const first: number = Math.max(this.data.length - count, 0);
    for (let i: number = first; i < this.data.length; i++) {
      this.keys[i] = this.keyOf(this.data[i]);
    }
    for (const listener of this.listeners) {
      for (let index: number = first; index < this.data.length; index++) {
        listener.onDataAdd(index);
      }
    }
  }

  /** Re-diff every row's key against the mirror and fire onDataChange ONLY
   *  for rows whose key changed since the last sync (the component wrote
   *  elements of the shared array in place or swapped them). With the id-only
   *  row key this never fires — kept as the generic key-diff path. */
  notifyKeysChanged(): void {
    for (let i: number = 0; i < this.data.length; i++) {
      const key: string = this.keyOf(this.data[i]);
      if (key === this.keys[i]) {
        continue;
      }
      this.keys[i] = key;
      for (const listener of this.listeners) {
        listener.onDataChange(i);
      }
    }
  }

  /** Same as notifyKeysChanged(), but only for the rows whose id is in
   *  `ids`. With the id-only row key a row's key never changes, so this is a
   *  no-op — rows re-render read/star state in place through their
   *  readStatusTick subscription instead. */
  notifyIdsChanged(ids: string[]): void {
    if (ids.length === 0) {
      return;
    }
    const targets: Set<string> = new Set<string>(ids);
    for (let i: number = 0; i < this.data.length; i++) {
      const article: Article = this.data[i];
      if (!targets.has(article.id)) {
        continue;
      }
      const key: string = this.keyOf(article);
      if (key === this.keys[i]) {
        continue;
      }
      this.keys[i] = key;
      for (const listener of this.listeners) {
        listener.onDataChange(i);
      }
    }
  }
}