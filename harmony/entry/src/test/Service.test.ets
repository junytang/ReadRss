import { describe, it, expect, MockKit, when, ArgumentMatchers } from '@ohos/hypium';
import { GoogleReaderSyncService } from '../main/ets/rss/GoogleReaderSyncService';
import { GoogleReaderApi } from '../main/ets/rss/GoogleReaderApi';
import { database } from '../main/ets/data/Database';
import { Account, AccountType, dbId, remoteId } from '../main/ets/account/AccountModels';
import { Article, Feed } from '../main/ets/model/Models';
import { FeverSyncService } from '../main/ets/rss/FeverSyncService';
import { FeverApi, FeverStatus } from '../main/ets/rss/FeverApi';

function account(): Account {
  const a: Account = {
    id: '1', name: 'a', type: AccountType.GOOGLE_READER, securityKey: '',
    updateAt: 0, lastArticleId: null, syncInterval: 30, syncOnStart: false,
    syncOnlyOnWiFi: false, syncOnlyWhenCharging: false, keepArchived: 2592000000,
    syncBlockList: '',
  };
  return a;
}

/**
 * Service-layer tests using MockKit with EXACT value matchers.
 *
 * IMPORTANT: in this hypium build ArgumentMatchers.any() returns undefined,
 * which breaks multi-argument stubs (the key degenerates to a single anonymous
 * key). Always stub with concrete expected argument values, as done below.
 */
export default function serviceTest(): void {
  describe('GoogleReaderSyncService fast paths', () => {
    it('markRead on empty ids returns []', 0, async () => {
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      expect((await svc.markRead(account(), [], true)).length).assertEqual(0);
    });

    it('markStarredBatch on empty ids returns []', 0, async () => {
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      expect((await svc.markStarredBatch(account(), [], true)).length).assertEqual(0);
    });
  });

  describe('bulk mark-all-read endpoints', () => {
    it('GReader uses one mark-all-as-read stream call with seconds and applies the cutoff locally', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const a: Account = account();
      const fakeApi: GoogleReaderApi = new GoogleReaderApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const markFn = mock.mockPrivateFunc(fakeApi, 'markAllAsRead');
      when(markFn)('user/-/state/com.google/reading-list', 6)
        .afterReturn(Promise.resolve('OK'));
      const dbFn = mock.mockFunc(database, database.setAllRead);
      when(dbFn)(a.id, true, 6000).afterReturn(Promise.resolve());

      await svc.markAllRead(a, '', '', true, 6000);
      mock.verify('markAllAsRead', ['user/-/state/com.google/reading-list', 6]).once();
      mock.verify('setAllRead', [a.id, true, 6000]).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });

    it('FreshRSS sends the cutoff in microseconds to mark-all-as-read', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const a: Account = account();
      a.type = AccountType.FRESH_RSS;
      const fakeApi: GoogleReaderApi = new GoogleReaderApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const markFn = mock.mockPrivateFunc(fakeApi, 'markAllAsRead');
      // FreshRSS compares ts against entry ids = seconds + 6-digit microseconds.
      when(markFn)('user/-/state/com.google/reading-list', 6000000)
        .afterReturn(Promise.resolve('OK'));
      const dbFn = mock.mockFunc(database, database.setAllRead);
      when(dbFn)(a.id, true, 6000).afterReturn(Promise.resolve());

      await svc.markAllRead(a, '', '', true, 6000);
      mock.verify('markAllAsRead', ['user/-/state/com.google/reading-list', 6000000]).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });

    it('Fever converts ms to seconds for markFeed and keeps the cutoff locally', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: FeverSyncService = new FeverSyncService();
      const a: Account = account();
      a.type = AccountType.FEVER;
      const fakeApi: FeverApi = new FeverApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const markFn = mock.mockFunc(fakeApi, fakeApi.markFeed);
      when(markFn)(FeverStatus.READ, remoteId('f1'), 6).afterReturn(Promise.resolve());
      const dbFn = mock.mockFunc(database, database.setStatesByFeed);
      when(dbFn)(a.id, 'f1', true, 6000).afterReturn(Promise.resolve());

      await svc.markAllRead(a, 'f1', '', true, 6000);
      mock.verify('markFeed', [FeverStatus.READ, remoteId('f1'), 6]).once();
      mock.verify('setStatesByFeed', [a.id, 'f1', true, 6000]).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });
  });

  describe('Fever dead-branch ms→sec conversions (review fix 4.1)', () => {
    it('markReadGroup converts ms before to seconds for api.markGroup', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: FeverSyncService = new FeverSyncService();
      const a: Account = account();
      a.type = AccountType.FEVER;
      const fakeApi: FeverApi = new FeverApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const markGroupFn = mock.mockFunc(fakeApi, fakeApi.markGroup);
      when(markGroupFn)(FeverStatus.READ, remoteId('g1'), 6).afterReturn(Promise.resolve());

      await svc.markReadGroup(a, 'g1', true, 6000);
      mock.verify('markGroup', [FeverStatus.READ, remoteId('g1'), 6]).once();
      mock.clear(fakeApi);
      mock.clear(svc);
    });

    it('markReadFeed converts ms before to seconds for api.markFeed', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: FeverSyncService = new FeverSyncService();
      const a: Account = account();
      a.type = AccountType.FEVER;
      const fakeApi: FeverApi = new FeverApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const markFn = mock.mockFunc(fakeApi, fakeApi.markFeed);
      when(markFn)(FeverStatus.READ, remoteId('f1'), 6).afterReturn(Promise.resolve());
      const dbFn = mock.mockFunc(database, database.setStatesByFeed);
      when(dbFn)(a.id, 'f1', true).afterReturn(Promise.resolve());

      await svc.markReadFeed(a, 'f1', true, 6000);
      mock.verify('markFeed', [FeverStatus.READ, remoteId('f1'), 6]).once();
      mock.verify('setStatesByFeed', [a.id, 'f1', true]).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });

    it('markRead empty-id branch converts ms before to seconds per feed', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: FeverSyncService = new FeverSyncService();
      const a: Account = account();
      a.type = AccountType.FEVER;
      const fakeApi: FeverApi = new FeverApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const feed: Feed = {
        id: 'f1', title: 't', url: 'u', groupId: '', iconUrl: '',
        sortOrder: 0, unreadCount: 0, starredCount: 0,
      };
      const listFn = mock.mockFunc(database, database.listFeeds);
      when(listFn)(a.id).afterReturn(Promise.resolve([feed]));
      const stateFn = mock.mockFunc(database, database.setStatesByFeed);
      when(stateFn)(a.id, 'f1', true).afterReturn(Promise.resolve());
      const markFn = mock.mockFunc(fakeApi, fakeApi.markFeed);
      when(markFn)(FeverStatus.READ, remoteId('f1'), 6).afterReturn(Promise.resolve());
      const allFn = mock.mockFunc(database, database.setAllRead);
      when(allFn)(a.id, true).afterReturn(Promise.resolve());

      const result: string[] = await svc.markRead(a, [], true, 6000);
      expect(result.length).assertEqual(0);
      mock.verify('markFeed', [FeverStatus.READ, remoteId('f1'), 6]).once();
      mock.verify('setStatesByFeed', [a.id, 'f1', true]).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });
  });

  describe('GoogleReaderSyncService.markRead with mocked DB/API', () => {
    it('confirms all ids when remote succeeds; writes DB with read=true', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const a: Account = account();
      const ids: string[] = [dbId('1', '1'), dbId('1', '2')];
      const remotes: string[] = [remoteId(ids[0]), remoteId(ids[1])];

      // Mock private api() with exact value (the account object).
      const fakeApi: GoogleReaderApi = new GoogleReaderApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const editTagMock = mock.mockFunc(fakeApi, fakeApi.editTag);
      when(editTagMock)(remotes, 'user/-/state/com.google/read', undefined)
        .afterReturn(Promise.resolve('ok'));
      // Mock DB setStates with exact args.
      const dbMock = mock.mockFunc(database, database.setStates);
      when(dbMock)(ids, true, undefined).afterAction((): Promise<void> => Promise.resolve());

      const result: string[] = await svc.markRead(a, ids, true);
      expect(result.length).assertEqual(2);
      expect(result[0]).assertEqual(ids[0]);
      mock.verify('setStates', [ids, true, undefined]).once();
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });

    it('returns [] when remote editTag throws (failed ids not confirmed)', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const a: Account = account();
      const ids: string[] = [dbId('1', '3')];
      const remotes: string[] = [remoteId(ids[0])];

      const fakeApi: GoogleReaderApi = new GoogleReaderApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const editTagMock = mock.mockFunc(fakeApi, fakeApi.editTag);
      when(editTagMock)(remotes, 'user/-/state/com.google/read', undefined)
        .afterThrow('network down');
      const dbMock = mock.mockFunc(database, database.setStates);
      when(dbMock)(ids, true, undefined).afterAction((): Promise<void> => Promise.resolve());

      const result: string[] = await svc.markRead(a, ids, true);
      expect(result.length).assertEqual(0);
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });
  });

  describe('GoogleReaderSyncService.markStarredBatch with mocks', () => {
    it('confirms ids on success; writes DB with starred=true', 0, async () => {
      const mock: MockKit = new MockKit();
      const svc: GoogleReaderSyncService = new GoogleReaderSyncService();
      const a: Account = account();
      const ids: string[] = [dbId('1', '7')];
      const remotes: string[] = [remoteId(ids[0])];

      const fakeApi: GoogleReaderApi = new GoogleReaderApi('https://x', 'u', 'p');
      const apiFn = mock.mockPrivateFunc(svc, 'api');
      when(apiFn)(a).afterReturn(fakeApi);
      const editTagMock = mock.mockFunc(fakeApi, fakeApi.editTag);
      when(editTagMock)(remotes, 'user/-/state/com.google/starred', undefined)
        .afterReturn(Promise.resolve('ok'));
      const dbMock = mock.mockFunc(database, database.setStates);
      when(dbMock)(ids, undefined, true).afterAction((): Promise<void> => Promise.resolve());

      const result: string[] = await svc.markStarredBatch(a, ids, true);
      expect(result.length).assertEqual(1);
      mock.clear(database);
      mock.clear(fakeApi);
      mock.clear(svc);
    });
  });
}
