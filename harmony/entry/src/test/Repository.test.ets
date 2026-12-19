import { describe, it, expect, MockKit, when, ArgumentMatchers } from '@ohos/hypium';
import { rssRepository } from '../main/ets/rss/RssRepository';
import { SyncResult, emptySyncResult } from '../main/ets/rss/SyncService';
import { Account, AccountType, EMPTY_SECURITY_KEY } from '../main/ets/account/AccountModels';

function acc(id: string): Account {
  const a: Account = {
    id: id, name: 'n' + id, type: AccountType.LOCAL, securityKey: EMPTY_SECURITY_KEY,
    updateAt: null, lastArticleId: null, syncInterval: 30, syncOnStart: false,
    syncOnlyOnWiFi: false, syncOnlyWhenCharging: false, keepArchived: 2592000000,
    syncBlockList: '',
  };
  return a;
}

/**
 * Repository tests using MockKit: verify the in-flight sync coalescing and
 * delegation without touching DB/network.
 */
export default function repositoryTest(): void {
  describe('RssRepository.syncAll in-flight coalescing', () => {
    it('concurrent syncAll calls share one doSync execution', 0, async () => {
      const mock: MockKit = new MockKit();
      let calls: number = 0;
      const aa = mock.mockFunc(rssRepository, rssRepository.activeAccount);
      when(aa)().afterReturn(Promise.resolve(acc('1')));
      // Mock the private doSync to count invocations and resolve asynchronously.
      const ds = mock.mockPrivateFunc(rssRepository, 'doSync');
      when(ds)(ArgumentMatchers.any).afterAction((): Promise<SyncResult> => {
        calls++;
        return new Promise<SyncResult>((resolve: (r: SyncResult) => void): void => {
          setTimeout((): void => {
            const r: SyncResult = emptySyncResult();
            r.succeeded = 1;
            resolve(r);
          }, 30);
        });
      });

      const p1: Promise<SyncResult> = rssRepository.syncAll();
      const p2: Promise<SyncResult> = rssRepository.syncAll();
      const r1: SyncResult = await p1;
      const r2: SyncResult = await p2;

      // Only one underlying doSync ran for two concurrent callers.
      expect(calls).assertEqual(1);
      expect(r1.succeeded).assertEqual(1);
      expect(r2.succeeded).assertEqual(1);
      mock.clear(rssRepository);
    });

    it('sequential syncAll after completion starts a fresh doSync', 0, async () => {
      const mock: MockKit = new MockKit();
      let calls: number = 0;
      const aa = mock.mockFunc(rssRepository, rssRepository.activeAccount);
      when(aa)().afterReturn(Promise.resolve(acc('1')));
      const ds = mock.mockPrivateFunc(rssRepository, 'doSync');
      when(ds)(ArgumentMatchers.any).afterAction((): Promise<SyncResult> => {
        calls++;
        return Promise.resolve(emptySyncResult());
      });

      await rssRepository.syncAll();
      await rssRepository.syncAll();
      expect(calls).assertEqual(2);
      mock.clear(rssRepository);
    });

    it('a new account does not join the deleted account\'s in-flight sync', 0, async () => {
      const mock: MockKit = new MockKit();
      let calls: number = 0;
      let current: string = '1';
      const aa = mock.mockFunc(rssRepository, rssRepository.activeAccount);
      when(aa)().afterAction((): Promise<Account> => Promise.resolve(acc(current)));
      const ds = mock.mockPrivateFunc(rssRepository, 'doSync');
      when(ds)(ArgumentMatchers.any).afterAction((): Promise<SyncResult> => {
        calls++;
        return new Promise<SyncResult>((resolve: (r: SyncResult) => void): void => {
          setTimeout((): void => { resolve(emptySyncResult()); }, 30);
        });
      });

      // Account 1 syncs; while it is still running the user deletes it and
      // creates account 2 (id never reused), whose first sync must actually run
      // instead of silently reusing account 1's pending promise.
      const p1: Promise<SyncResult> = rssRepository.syncAll();
      current = '2';
      const p2: Promise<SyncResult> = rssRepository.syncAll();
      await p1;
      await p2;
      expect(calls).assertEqual(2);
      mock.clear(rssRepository);
    });
  });
}
