import { describe, it, expect } from '@ohos/hypium';
import { ArticleDataSource } from '../main/ets/components/ArticleDataSource';
import { articleRowKey } from '../main/ets/model/RowIdentity';
import { Article } from '../main/ets/model/Models';

/**
 * Unit tests for the LazyForEach data source. The list's row refresh depends
 * on replace() firing onDataReloaded for every registered listener, on
 * notifyKeysChanged()/notifyIdsChanged() firing onDataChange ONLY for rows
 * whose key changed (a stray reload re-anchors the whole list mid-scroll),
 * and on getData() never crashing on a stray index.
 *
 * The production row key is the article id ONLY (RowIdentity): read/star
 * display state re-renders rows in place (row-side ticks + live lookups), so
 * the key-diff paths are exercised here with a SYNTHETIC state-bearing key —
 * they stay correct for any future key shape.
 */

/** Counts onDataReloaded/onDataAdd/onDataChange calls; other members are no-ops. */
class CountingListener implements DataChangeListener {
  reloadCount: number = 0;
  addedIndexes: number[] = [];
  changedIndexes: number[] = [];

  onDataReloaded(reuseImmediately?: boolean): void {
    this.reloadCount++;
  }

  onDataAdd(index: number): void {
    this.addedIndexes.push(index);
  }

  onDataChange(index: number): void {
    this.changedIndexes.push(index);
  }

  onDataAdded(index: number): void {}
  onDataMoved(from: number, to: number): void {}
  onDataMove(from: number, to: number): void {}
  onDataDeleted(index: number): void {}
  onDataDelete(index: number): void {}
  onDataChanged(index: number): void {}
  onDatasetChange(dataOperations: DataOperation[]): void {}
}

function makeArticle(id: string): Article {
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
    publishedAt: 0,
    isRead: false,
    isStarred: false,
  };
}

/** Synthetic state-bearing key: lets the key-diff tests observe WHICH rows a
 *  diff would touch. The real production key is articleRowKey (id only). */
function keyOf(article: Article): string {
  return `${article.id}$${article.isRead ? 1 : 0}$${article.isStarred ? 1 : 0}`;
}

function makeSource(): ArticleDataSource {
  return new ArticleDataSource(keyOf);
}

function withRead(article: Article): Article {
  const copy: Article = makeArticle(article.id);
  copy.isRead = true;
  return copy;
}

export default function articleDataSourceTest(): void {
  describe('ArticleDataSource', () => {
    it('replace mirrors items into totalCount/getData', 0, () => {
      const source: ArticleDataSource = makeSource();
      expect(source.totalCount()).assertEqual(0);
      source.replace([makeArticle('a'), makeArticle('b'), makeArticle('c')]);
      expect(source.totalCount()).assertEqual(3);
      expect(source.getData(0).id).assertEqual('a');
      expect(source.getData(1).id).assertEqual('b');
      expect(source.getData(2).id).assertEqual('c');
    });

    it('replace notifies every registered listener once per call', 0, () => {
      const source: ArticleDataSource = makeSource();
      const first: CountingListener = new CountingListener();
      const second: CountingListener = new CountingListener();
      source.registerDataChangeListener(first);
      source.registerDataChangeListener(second);
      source.replace([makeArticle('a')]);
      source.replace([makeArticle('a'), makeArticle('b')]);
      expect(first.reloadCount).assertEqual(2);
      expect(second.reloadCount).assertEqual(2);
    });

    it('registering the same listener twice does not double-notify', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      source.registerDataChangeListener(listener);
      source.replace([makeArticle('a')]);
      expect(listener.reloadCount).assertEqual(1);
    });

    it('unregister stops further notifications', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      source.replace([makeArticle('a')]);
      source.unregisterDataChangeListener(listener);
      source.replace([makeArticle('a'), makeArticle('b')]);
      expect(listener.reloadCount).assertEqual(1);
    });

    it('unregistering an unknown listener is a no-op', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.unregisterDataChangeListener(listener);
      source.replace([makeArticle('a')]);
      expect(listener.reloadCount).assertEqual(0);
    });

    it('getData out of range returns the blank sentinel instead of crashing', 0, () => {
      const source: ArticleDataSource = makeSource();
      source.replace([makeArticle('a')]);
      expect(source.getData(-1).id).assertEqual('');
      expect(source.getData(1).id).assertEqual('');
      expect(source.getData(999).id).assertEqual('');
    });

    it('replace() stores the array by reference (push-then-notify contract)', 0, () => {
      const source: ArticleDataSource = makeSource();
      // The component keeps this.articles and dataSource.data as the SAME
      // array: replace() stores the reference, so a caller-side push is
      // immediately visible to totalCount/getData without another replace.
      const shared: Article[] = [makeArticle('a'), makeArticle('b')];
      source.replace(shared);
      shared.push(makeArticle('c'));
      expect(source.totalCount()).assertEqual(3);
      expect(source.getData(2).id).assertEqual('c');
    });

    it('notifyAppended fires onDataAdd for exactly the new tail indexes', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      const shared: Article[] = [makeArticle('a'), makeArticle('b')];
      source.replace(shared);
      // Caller pushes the tail into the shared array, then notifies.
      shared.push(makeArticle('c'), makeArticle('d'));
      source.notifyAppended(2);
      expect(listener.reloadCount).assertEqual(1);
      expect(listener.addedIndexes.length).assertEqual(2);
      expect(listener.addedIndexes[0]).assertEqual(2);
      expect(listener.addedIndexes[1]).assertEqual(3);
      expect(source.totalCount()).assertEqual(4);
    });

    it('notifyAppended(0) is a no-op and never fires onDataReloaded', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      source.replace([makeArticle('a')]);
      const reloadsBefore: number = listener.reloadCount;
      source.notifyAppended(0);
      expect(listener.reloadCount).assertEqual(reloadsBefore);
      expect(listener.addedIndexes.length).assertEqual(0);
    });

    it('notifyAppended notifies every registered listener', 0, () => {
      const source: ArticleDataSource = makeSource();
      const first: CountingListener = new CountingListener();
      const second: CountingListener = new CountingListener();
      source.registerDataChangeListener(first);
      source.registerDataChangeListener(second);
      const shared: Article[] = [makeArticle('a')];
      source.replace(shared);
      shared.push(makeArticle('b'));
      source.notifyAppended(1);
      expect(first.addedIndexes.length).assertEqual(1);
      expect(second.addedIndexes.length).assertEqual(1);
    });

    it('notifyKeysChanged fires onDataChange only for key-changed rows', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      const shared: Article[] = [makeArticle('a'), makeArticle('b'), makeArticle('c')];
      source.replace(shared);
      // markScrolledArticles pattern: swap out-of-viewport rows for read copies.
      shared[0] = withRead(shared[0]);
      shared[1] = withRead(shared[1]);
      source.notifyKeysChanged();
      expect(listener.reloadCount).assertEqual(1); // no full reload
      expect(listener.changedIndexes.length).assertEqual(2);
      expect(listener.changedIndexes[0]).assertEqual(0);
      expect(listener.changedIndexes[1]).assertEqual(1);
    });

    it('notifyKeysChanged detects in-place isRead mutations', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      const shared: Article[] = [makeArticle('a'), makeArticle('b')];
      source.replace(shared);
      // applyTo pattern: mutate the element object in place (no array write).
      shared[1].isRead = true;
      source.notifyKeysChanged();
      expect(listener.changedIndexes.length).assertEqual(1);
      expect(listener.changedIndexes[0]).assertEqual(1);
    });

    it('notifyKeysChanged is silent when no key changed', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      const shared: Article[] = [makeArticle('a')];
      source.replace(shared);
      // Same key shape, fresh object: reuse semantics — no notification.
      shared[0] = makeArticle('a');
      source.notifyKeysChanged();
      expect(listener.changedIndexes.length).assertEqual(0);
      expect(listener.reloadCount).assertEqual(1);
    });

    it('notifyKeysChanged updates the mirror so a second call is silent', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      const shared: Article[] = [makeArticle('a')];
      source.replace(shared);
      shared[0].isRead = true;
      source.notifyKeysChanged();
      expect(listener.changedIndexes.length).assertEqual(1);
      source.notifyKeysChanged();
      expect(listener.changedIndexes.length).assertEqual(1);
    });

    it('notifyKeysChanged notifies every registered listener', 0, () => {
      const source: ArticleDataSource = makeSource();
      const first: CountingListener = new CountingListener();
      const second: CountingListener = new CountingListener();
      source.registerDataChangeListener(first);
      source.registerDataChangeListener(second);
      const shared: Article[] = [makeArticle('a')];
      source.replace(shared);
      shared[0].isStarred = true;
      source.notifyKeysChanged();
      expect(first.changedIndexes.length).assertEqual(1);
      expect(second.changedIndexes.length).assertEqual(1);
    });

    it('replace() rebuilds the key mirror (post-replace diff is silent)', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      const first: Article[] = [makeArticle('a')];
      source.replace(first);
      // Full reload path replaces the data with rows already carrying the new
      // state: the subsequent key diff must not double-notify those rows.
      const readRow: Article = withRead(makeArticle('a'));
      source.replace([readRow]);
      source.notifyKeysChanged();
      expect(listener.changedIndexes.length).assertEqual(0);
    });

    it('notifyIdsChanged touches only the listed ids', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      const shared: Article[] = [makeArticle('a'), makeArticle('b'), makeArticle('c')];
      source.replace(shared);
      // Two rows changed state, but the tick only reports 'b': the read-status
      // store's changed-id buffer is authoritative for the hot path.
      shared[0].isRead = true;
      shared[1].isRead = true;
      source.notifyIdsChanged(['b']);
      expect(listener.reloadCount).assertEqual(1);
      expect(listener.changedIndexes.length).assertEqual(1);
      expect(listener.changedIndexes[0]).assertEqual(1);
    });

    it('with the REAL id-only row key, state flips never notify (in-place design)', 0, () => {
      // articleRowKey is the id only, so read/star/icon changes are invisible
      // to every key-diff path — rows re-render in place through their own
      // tick subscriptions instead. If this test starts failing, mutable state
      // leaked back into the row key and scroll marking will flash the
      // immersive bar again.
      const source: ArticleDataSource = new ArticleDataSource(articleRowKey);
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      const shared: Article[] = [makeArticle('a'), makeArticle('b')];
      source.replace(shared);
      shared[0].isRead = true;
      shared[1].isStarred = true;
      source.notifyKeysChanged();
      source.notifyIdsChanged(['a', 'b']);
      expect(listener.changedIndexes.length).assertEqual(0);
      expect(listener.reloadCount).assertEqual(1); // the initial replace only
    });

    it('notifyIdsChanged ignores unchanged ids and empty lists', 0, () => {
      const source: ArticleDataSource = makeSource();
      const listener: CountingListener = new CountingListener();
      source.registerDataChangeListener(listener);
      const shared: Article[] = [makeArticle('a')];
      source.replace(shared);
      source.notifyIdsChanged([]);
      source.notifyIdsChanged(['missing']);
      source.notifyIdsChanged(['a']);
      expect(listener.changedIndexes.length).assertEqual(0);
      expect(listener.reloadCount).assertEqual(1);
    });
  });
}
