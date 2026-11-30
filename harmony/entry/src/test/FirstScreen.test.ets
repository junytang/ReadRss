import { describe, it, expect, MockKit, when } from '@ohos/hypium';
import { GoogleReaderSyncService } from '../main/ets/rss/GoogleReaderSyncService';
import { FeverSyncService } from '../main/ets/rss/FeverSyncService';
import { MinifluxSyncService } from '../main/ets/rss/MinifluxSyncService';
import { Account, AccountType, dbId } from '../main/ets/account/AccountModels';
import { GReaderItem, ItemsContentsResult } from '../main/ets/rss/GoogleReaderApi';
import { FeverItem } from '../main/ets/rss/FeverApi';
import { Article } from '../main/ets/model/Models';
import { database } from '../main/ets/data/Database';

interface CommitAccess {
  commitFirstWindow(articles: Article[], account: Account): Promise<number>;
}

function accountOf(type: AccountType, updateAt: number): Account {
  return {
    id: '1', name: 'a', type: type, securityKey: '',
    updateAt: updateAt, lastArticleId: null, syncInterval: 30, syncOnStart: false,
    syncOnlyOnWiFi: false, syncOnlyWhenCharging: false, keepArchived: 2592000000,
    syncBlockList: '',
  };
}

function article(id: string): Article {
  return {
    id: id, feedId: 'f', feedTitle: 'F', title: 'T', author: '', link: '',
    summary: '', content: '', fullContent: '', imageUrl: '', publishedAt: 0,
    isRead: false, isStarred: false,
  };
}

/**
 * Incremental first-window coverage using fake server payloads. The pure
 * builders make it possible to assert the projection without a network, and
 * MockKit verifies that incremental commits use INSERT OR IGNORE so cached
 * full text / optimistic marks survive a refresh.
 */
export default function firstScreenTest(): void {
  describe('GReader first-screen projection (fake contents)', () => {
    it('projects valid items and drops invalid ids', 0, () => {
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const items: GReaderItem[] = [
        {
          id: '101', title: 'Alpha', published: 1700000000,
          origin: { streamId: 'feed/f1', title: 'Feed 1' },
          summary: { content: '<p>hello <b>world</b></p>' },
        },
        { id: 'not-an-id', title: 'Bad', origin: { streamId: 'feed/f1' } },
        {
          id: '102', title: 'Beta',
          origin: { streamId: 'feed/f2' }, summary: { content: 'plain' },
        },
      ];
      const contents: ItemsContentsResult = { items: items, updated: undefined };
      const result: Article[] = svc.articlesFromContents(contents, accountOf(AccountType.GOOGLE_READER, 1000), 1700000000000);
      expect(result.length).assertEqual(2);
      expect(result[0].id).assertEqual(dbId('1', '101'));
      expect(result[0].feedId).assertEqual(dbId('1', 'f1'));
      expect(result[0].summary).assertEqual('hello world');
      expect(result[0].isRead).assertFalse();
      expect(result[0].isStarred).assertFalse();
      expect(result[1].id).assertEqual(dbId('1', '102'));
    });
  });

  describe('Fever first-screen projection (fake items)', () => {
    it('honours the fresh-only keep filter and item flags', 0, () => {
      const svc: FeverSyncService = new FeverSyncService();
      const items: FeverItem[] = [
        { id: '11', feed_id: 7, title: 'A', html: '<p>one</p>', is_read: 0, is_saved: 1, created_on_time: 100 },
        { id: '12', feed_id: 7, title: 'B', html: '<p>two</p>', is_read: 1, is_saved: 0, created_on_time: 101 },
      ];
      const titles: Map<string, string> = new Map<string, string>();
      titles.set(dbId('1', '7'), 'Seven');
      const all: Article[] = svc.articlesFromItems(items, accountOf(AccountType.FEVER, 0), titles, 1000);
      expect(all.length).assertEqual(2);
      expect(all[0].isStarred).assertTrue();
      expect(all[1].isRead).assertTrue();
      const kept: Article[] = svc.articlesFromItems(
        items, accountOf(AccountType.FEVER, 0), titles, 1000,
        (id: string): boolean => id === '11'
      );
      expect(kept.length).assertEqual(1);
      expect(kept[0].id).assertEqual(dbId('1', '11'));
    });
  });

  describe('Incremental commit uses IGNORE (mocked DB)', () => {
    it('GReader passes ignoreExisting=true on incremental first window', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const rows: Article[] = [article(dbId('1', '101'))];
      // updateAt != 0 makes this an incremental account: the service, not the
      // test, must derive ignoreExisting=true from it.
      const incremental: Account = accountOf(AccountType.GOOGLE_READER, 1000);
      const dbFn = mock.mockFunc(database, database.insertArticles);
      when(dbFn)(rows, '1', true).afterReturn(Promise.resolve(1));
      const access = svc as object as CommitAccess;
      const inserted: number = await access.commitFirstWindow(rows, incremental);
      expect(inserted).assertEqual(1);
      mock.verify('insertArticles', [rows, '1', true]).once();
      mock.clear(database);
    });

    it('Fever passes ignoreExisting=true on incremental first window', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: FeverSyncService = new FeverSyncService();
      const rows: Article[] = [article(dbId('1', '11'))];
      const incremental: Account = accountOf(AccountType.FEVER, 1000);
      incremental.lastArticleId = dbId('1', '55');
      const dbFn = mock.mockFunc(database, database.insertArticles);
      when(dbFn)(rows, '1', true).afterReturn(Promise.resolve(1));
      const access = svc as object as CommitAccess;
      const inserted: number = await access.commitFirstWindow(rows, incremental);
      expect(inserted).assertEqual(1);
      mock.verify('insertArticles', [rows, '1', true]).once();
      mock.clear(database);
    });

    it('Miniflux passes ignoreExisting=true on incremental first window', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: MinifluxSyncService = new MinifluxSyncService();
      const rows: Article[] = [article(dbId('1', '21'))];
      const incremental: Account = accountOf(AccountType.MINIFLUX, 1000);
      incremental.lastArticleId = dbId('1', '55');
      const dbFn = mock.mockFunc(database, database.insertArticles);
      when(dbFn)(rows, '1', true).afterReturn(Promise.resolve(1));
      const access = svc as object as CommitAccess;
      const inserted: number = await access.commitFirstWindow(rows, incremental);
      expect(inserted).assertEqual(1);
      mock.verify('insertArticles', [rows, '1', true]).once();
      mock.clear(database);
    });
  });

  describe('Miniflux first-screen window parameters', () => {
    it('fresh uses unread sorted by published_at; incremental is unfiltered after the cursor', 0, () => {
      const svc: MinifluxSyncService = new MinifluxSyncService();
      const fresh = svc.firstScreenParams(true, 0);
      expect(fresh.status).assertEqual('unread');
      expect(fresh.afterEntryId).assertEqual(undefined);
      expect(fresh.order).assertEqual('published_at');
      const incremental = svc.firstScreenParams(false, 42);
      expect(incremental.status).assertEqual(undefined);
      expect(incremental.afterEntryId).assertEqual(42);
      expect(incremental.limit).assertEqual(20);
    });
  });
}
