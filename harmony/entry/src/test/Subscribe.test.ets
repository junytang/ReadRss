import { describe, it, expect, MockKit, when } from '@ohos/hypium';
import { database } from '../main/ets/data/Database';
import { relationalStore } from '@kit.ArkData';
import { GoogleReaderSyncService } from '../main/ets/rss/GoogleReaderSyncService';
import { GoogleReaderApi, QuickAddDto } from '../main/ets/rss/GoogleReaderApi';
import { MinifluxSyncService } from '../main/ets/rss/MinifluxSyncService';
import { MinifluxApi, MinifluxCategory } from '../main/ets/rss/MinifluxApi';
import { LocalSyncService } from '../main/ets/rss/LocalSyncService';
import { FeverSyncService } from '../main/ets/rss/FeverSyncService';
import {
  Account, AccountType, dbId, categoryStreamId,
} from '../main/ets/account/AccountModels';
import { DEFAULT_GROUP_SUFFIX } from '../main/ets/account/AccountRepository';
import { Feed } from '../main/ets/model/Models';

/** Minimal ResultSet shape the DB layer touches (nextRow/closeRs/str). */
interface FakeResultSet {
  goToNextRow(): boolean;
  getColumnIndex(name: string): number;
  getString(i: number): string;
  getLong(i: number): number;
  close(): void;
}

/** In-memory RdbStore that records every executed statement. subscribe()
 *  builds Feed/FeedGroup rows internally with Date.now()-derived fields, so
 *  instead of stubbing the upsert methods we let them run against this store
 *  and assert on the captured SQL arguments (the deterministic fields). */
class CaptureStore {
  execs: string[] = [];
  execArgs: Array<Array<relationalStore.ValueType>> = [];

  querySql(sql: string, args: Array<relationalStore.ValueType>): Promise<relationalStore.ResultSet> {
    return Promise.resolve(new EmptyResultSet() as object as relationalStore.ResultSet);
  }

  executeSql(sql: string, args: Array<relationalStore.ValueType>): Promise<void> {
    this.execs.push(sql);
    this.execArgs.push(args);
    return Promise.resolve();
  }

  beginTransaction(): void {}
  commit(): void {}
  rollBack(): void {}
}

class EmptyResultSet implements FakeResultSet {
  goToNextRow(): boolean { return false; }
  getColumnIndex(name: string): number { return 0; }
  getString(i: number): string { return ''; }
  getLong(i: number): number { return 0; }
  close(): void {}
}

function findExec(sqls: string[], needle: string): number {
  for (let i: number = 0; i < sqls.length; i++) {
    if (sqls[i].indexOf(needle) >= 0) {
      return i;
    }
  }
  return -1;
}

function accountOf(type: AccountType): Account {
  const a: Account = {
    id: '1', name: 'a', type: type, securityKey: '',
    updateAt: 0, lastArticleId: null, syncInterval: 30, syncOnStart: false,
    syncOnlyOnWiFi: false, syncOnlyWhenCharging: false, keepArchived: 2592000000,
    syncBlockList: '',
  };
  return a;
}

function feedOf(id: string, groupId: string): Feed {
  const f: Feed = {
    id: id, title: '源', url: 'https://example.com/f.xml', groupId: groupId,
    iconUrl: '', sortOrder: 0, unreadCount: 0, starredCount: 0,
  };
  return f;
}

const SUB_XML: string = `<?xml version="1.0"?>
<rss version="2.0"><channel>
  <title>发现源</title>
  <item>
    <title>文章一</title>
    <link>https://example.com/1</link>
    <guid>https://example.com/1</guid>
    <description>摘要内容</description>
  </item>
</channel></rss>`;

export default function subscribeTest(): void {
  describe('GoogleReaderSyncService addGroup pure-name group id', () => {
    it('stores the plain category name, not the stream id (regression: user/-/label/xxx)', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const a: Account = accountOf(AccountType.GOOGLE_READER);
      const fakeApi: GoogleReaderApi = new GoogleReaderApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const editMock = mock.mockFunc(fakeApi, fakeApi.subscriptionEdit);
      when(editMock)('edit', 'feed/xyz', 'user/-/label/tech', '', '')
        .afterReturn(Promise.resolve('OK'));
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const group = await svc.addGroup(a, 'tech', feedOf(dbId('1', 'xyz'), ''));
      // Plain name remote part: the exact id format sync stores, so the
      // follow-up move applies categoryStreamId exactly once.
      expect(group.id).assertEqual(dbId('1', 'tech'));
      expect(group.id.indexOf('user/-/label/')).assertEqual(-1);
      expect(group.name).assertEqual('tech');
      const idx: number = findExec(store.execs, 'INSERT OR REPLACE INTO feed_group');
      expect(idx >= 0).assertTrue();
      expect(store.execArgs[idx][0]).assertEqual(dbId('1', 'tech'));
      expect(store.execArgs[idx][2]).assertEqual('tech');
      mock.verify('subscriptionEdit', ['edit', 'feed/xyz', 'user/-/label/tech', '', '']).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });

    it('skips the server edit when no destination feed is given', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const a: Account = accountOf(AccountType.GOOGLE_READER);
      const fakeApi: GoogleReaderApi = new GoogleReaderApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      mock.mockFunc(fakeApi, fakeApi.subscriptionEdit);
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const group = await svc.addGroup(a, 'solo');
      expect(group.id).assertEqual(dbId('1', 'solo'));
      const idx: number = findExec(store.execs, 'INSERT OR REPLACE INTO feed_group');
      expect(idx >= 0).assertTrue();
      expect(store.execArgs[idx][0]).assertEqual(dbId('1', 'solo'));
      mock.verify('subscriptionEdit', ['edit', 'feed/xyz', 'user/-/label/solo', '', '']).never();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });
  });

  describe('GoogleReaderSyncService subscribe', () => {
    it('applies user title and group in one subscription/edit', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const a: Account = accountOf(AccountType.GOOGLE_READER);
      const fakeApi: GoogleReaderApi = new GoogleReaderApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const dto: QuickAddDto = { streamId: 'feed/123', streamName: '发现名' };
      const quickMock = mock.mockFunc(fakeApi, fakeApi.quickAdd);
      when(quickMock)('https://e.com/f').afterReturn(Promise.resolve(dto));
      const editMock = mock.mockFunc(fakeApi, fakeApi.subscriptionEdit);
      when(editMock)('edit', 'feed/123', 'user/-/label/tech', '', '自定义名')
        .afterReturn(Promise.resolve('OK'));
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const feed = await svc.subscribe(a, 'https://e.com/f', '自定义名', dbId('1', 'tech'));
      expect(feed.id).assertEqual(dbId('1', '123'));
      expect(feed.title).assertEqual('自定义名');
      expect(feed.groupId).assertEqual(dbId('1', 'tech'));
      expect(feed.url).assertEqual('https://e.com/f');
      const idx: number = findExec(store.execs, 'INSERT OR REPLACE INTO feed ');
      expect(idx >= 0).assertTrue();
      expect(store.execArgs[idx][0]).assertEqual(dbId('1', '123'));
      expect(store.execArgs[idx][2]).assertEqual('自定义名');
      expect(store.execArgs[idx][4]).assertEqual(dbId('1', 'tech'));
      mock.verify('quickAdd', ['https://e.com/f']).once();
      mock.verify('subscriptionEdit', ['edit', 'feed/123', 'user/-/label/tech', '', '自定义名']).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });

    it('falls back to the discovered title and the default group', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const a: Account = accountOf(AccountType.GOOGLE_READER);
      const fakeApi: GoogleReaderApi = new GoogleReaderApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const dto: QuickAddDto = { streamId: 'feed/456', streamName: '发现名' };
      const quickMock = mock.mockFunc(fakeApi, fakeApi.quickAdd);
      when(quickMock)('https://e.com/f2').afterReturn(Promise.resolve(dto));
      const editMock = mock.mockFunc(fakeApi, fakeApi.subscriptionEdit);
      when(editMock)('edit', 'feed/456', categoryStreamId(DEFAULT_GROUP_SUFFIX), '', '发现名')
        .afterReturn(Promise.resolve('OK'));
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const feed = await svc.subscribe(a, 'https://e.com/f2');
      expect(feed.id).assertEqual(dbId('1', '456'));
      expect(feed.title).assertEqual('发现名');
      expect(feed.groupId).assertEqual(dbId('1', DEFAULT_GROUP_SUFFIX));
      const idx: number = findExec(store.execs, 'INSERT OR REPLACE INTO feed ');
      expect(idx >= 0).assertTrue();
      expect(store.execArgs[idx][4]).assertEqual(dbId('1', DEFAULT_GROUP_SUFFIX));
      mock.verify('subscriptionEdit', ['edit', 'feed/456', categoryStreamId(DEFAULT_GROUP_SUFFIX), '', '发现名']).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });
  });

  describe('MinifluxSyncService subscribe', () => {
    it('uses the given category and renames in a second request', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: MinifluxSyncService = new MinifluxSyncService();
      const a: Account = accountOf(AccountType.MINIFLUX);
      const fakeApi: MinifluxApi = new MinifluxApi('https://x', 'token', '');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const numbersFn = mock.mockPrivateFunc(svc, 'remoteNumber');
      when(numbersFn)(dbId('1', '5')).afterReturn(5);
      const createMock = mock.mockFunc(fakeApi, fakeApi.createFeed);
      when(createMock)('https://e.com/f', 5).afterReturn(Promise.resolve(42));
      const updateMock = mock.mockFunc(fakeApi, fakeApi.updateFeed);
      when(updateMock)(42, '自定义名').afterReturn(Promise.resolve());
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const feed = await svc.subscribe(a, 'https://e.com/f', '自定义名', dbId('1', '5'));
      expect(feed.id).assertEqual(dbId('1', '42'));
      expect(feed.title).assertEqual('自定义名');
      expect(feed.groupId).assertEqual(dbId('1', '5'));
      const idx: number = findExec(store.execs, 'INSERT OR REPLACE INTO feed ');
      expect(idx >= 0).assertTrue();
      expect(store.execArgs[idx][0]).assertEqual(dbId('1', '42'));
      expect(store.execArgs[idx][4]).assertEqual(dbId('1', '5'));
      mock.verify('createFeed', ['https://e.com/f', 5]).once();
      mock.verify('updateFeed', [42, '自定义名']).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });

    it('reuses the first existing category and keeps the URL as title', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: MinifluxSyncService = new MinifluxSyncService();
      const a: Account = accountOf(AccountType.MINIFLUX);
      const fakeApi: MinifluxApi = new MinifluxApi('https://x', 'token', '');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const categories: MinifluxCategory[] = [{ id: 7, title: 'General' }];
      const listMock = mock.mockFunc(fakeApi, fakeApi.getCategories);
      when(listMock)().afterReturn(Promise.resolve(categories));
      const createMock = mock.mockFunc(fakeApi, fakeApi.createFeed);
      when(createMock)('https://e.com/f', 7).afterReturn(Promise.resolve(9));
      mock.mockFunc(fakeApi, fakeApi.updateFeed);
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const feed = await svc.subscribe(a, 'https://e.com/f');
      expect(feed.id).assertEqual(dbId('1', '9'));
      expect(feed.title).assertEqual('https://e.com/f');
      expect(feed.groupId).assertEqual(dbId('1', '7'));
      mock.verify('createCategory', ['Defaults']).never();
      mock.verify('updateFeed', [9, '自定义名']).never();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });

    it('creates the default category when none exists', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: MinifluxSyncService = new MinifluxSyncService();
      const a: Account = accountOf(AccountType.MINIFLUX);
      const fakeApi: MinifluxApi = new MinifluxApi('https://x', 'token', '');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const listMock = mock.mockFunc(fakeApi, fakeApi.getCategories);
      when(listMock)().afterReturn(Promise.resolve([] as MinifluxCategory[]));
      const categoryMock = mock.mockFunc(fakeApi, fakeApi.createCategory);
      when(categoryMock)('Defaults').afterReturn(Promise.resolve(3));
      const createMock = mock.mockFunc(fakeApi, fakeApi.createFeed);
      when(createMock)('https://e.com/f', 3).afterReturn(Promise.resolve(9));
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const feed = await svc.subscribe(a, 'https://e.com/f');
      expect(feed.groupId).assertEqual(dbId('1', '3'));
      mock.verify('createCategory', ['Defaults']).once();
      mock.verify('createFeed', ['https://e.com/f', 3]).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });

    it('addGroup maps the created category id into the db id', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: MinifluxSyncService = new MinifluxSyncService();
      const a: Account = accountOf(AccountType.MINIFLUX);
      const fakeApi: MinifluxApi = new MinifluxApi('https://x', 'token', '');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const categoryMock = mock.mockFunc(fakeApi, fakeApi.createCategory);
      when(categoryMock)('tech').afterReturn(Promise.resolve(5));
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const group = await svc.addGroup(a, 'tech');
      expect(group.id).assertEqual(dbId('1', '5'));
      expect(group.name).assertEqual('tech');
      const idx: number = findExec(store.execs, 'INSERT OR REPLACE INTO feed_group');
      expect(idx >= 0).assertTrue();
      expect(store.execArgs[idx][0]).assertEqual(dbId('1', '5'));
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });
  });

  describe('LocalSyncService subscribe', () => {
    it('parses the fetched XML, applies title/group and inserts articles', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: LocalSyncService = new LocalSyncService();
      const a: Account = accountOf(AccountType.LOCAL);
      const url: string = 'https://example.com/feed.xml';
      const byUrlMock = mock.mockFunc(database, database.getFeedByUrl);
      when(byUrlMock)(a.id, url).afterReturn(Promise.resolve(undefined));
      const fetchFn = mock.mockPrivateFunc(svc, 'fetch');
      when(fetchFn)(url).afterReturn(Promise.resolve(SUB_XML));
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const feed = await svc.subscribe(a, url, '自定义名', dbId('1', 'g1'));
      expect(feed.title).assertEqual('自定义名');
      expect(feed.groupId).assertEqual(dbId('1', 'g1'));
      expect(feed.unreadCount).assertEqual(1);
      expect(feed.url).assertEqual(url);
      const feedIdx: number = findExec(store.execs, 'INSERT OR REPLACE INTO feed ');
      expect(feedIdx >= 0).assertTrue();
      expect(store.execArgs[feedIdx][2]).assertEqual('自定义名');
      expect(store.execArgs[feedIdx][4]).assertEqual(dbId('1', 'g1'));
      // Local subscribe must not overwrite existing rows: INSERT OR IGNORE.
      const articleIdx: number = findExec(store.execs, 'INSERT OR IGNORE INTO article');
      expect(articleIdx >= 0).assertTrue();
      expect(store.execArgs[articleIdx][4]).assertEqual('文章一');
      mock.verify('getFeedByUrl', [a.id, url]).once();
      mock.clear(database);
      mock.clear(svc);
    });

    it('returns the existing row without fetching when the URL is already subscribed', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: LocalSyncService = new LocalSyncService();
      const a: Account = accountOf(AccountType.LOCAL);
      const url: string = 'https://example.com/feed.xml';
      const existing: Feed = feedOf(dbId('1', 'dup'), 'g');
      const byUrlMock = mock.mockFunc(database, database.getFeedByUrl);
      when(byUrlMock)(a.id, url).afterReturn(Promise.resolve(existing));
      mock.mockPrivateFunc(svc, 'fetch');
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const feed = await svc.subscribe(a, url);
      expect(feed.id).assertEqual(dbId('1', 'dup'));
      expect(store.execs.length).assertEqual(0);
      mock.verify('fetch', [url]).never();
      mock.clear(database);
      mock.clear(svc);
    });
  });

  describe('FeverSyncService local subscribe fallback', () => {
    it('fetches, parses and inserts locally like the local protocol', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: FeverSyncService = new FeverSyncService();
      const a: Account = accountOf(AccountType.FEVER);
      const url: string = 'https://example.com/fever.xml';
      const byUrlMock = mock.mockFunc(database, database.getFeedByUrl);
      when(byUrlMock)(a.id, url).afterReturn(Promise.resolve(undefined));
      const fetchFn = mock.mockPrivateFunc(svc, 'fetch');
      when(fetchFn)(url).afterReturn(Promise.resolve(SUB_XML));
      const store: CaptureStore = new CaptureStore();
      const dbFn = mock.mockPrivateFunc(database, 'db');
      when(dbFn)().afterReturn(store as object as relationalStore.RdbStore);

      const feed = await svc.subscribe(a, url, '自定义名', dbId('1', 'fg'));
      expect(feed.title).assertEqual('自定义名');
      expect(feed.groupId).assertEqual(dbId('1', 'fg'));
      expect(feed.unreadCount).assertEqual(1);
      expect(feed.url).assertEqual(url);
      const articleIdx: number = findExec(store.execs, 'INSERT OR IGNORE INTO article');
      expect(articleIdx >= 0).assertTrue();
      expect(store.execArgs[articleIdx][4]).assertEqual('文章一');
      mock.verify('getFeedByUrl', [a.id, url]).once();
      mock.clear(database);
      mock.clear(svc);
    });
  });
}
