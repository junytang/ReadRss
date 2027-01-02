import { describe, it, expect, MockKit, when, ArgumentMatchers } from '@ohos/hypium';
import { StatusDiffs } from '../main/ets/rss/StatusDiffs';
import { readStatusStore } from '../main/ets/rss/ReadStatusStore';
import { rssRepository } from '../main/ets/rss/RssRepository';

/**
 * Multi-account isolation for pending read/star marks.
 *
 * A flush used to route every account's pending ids through the currently
 * active account's service. These tests pin the account-partitioned routing:
 * prefixed ids go to their own account's batch call, and clearing/deleting an
 * account drops only that account's pending state.
 */
export default function accountIsolationTest(): void {
  describe('StatusDiffs account partitions', () => {
    it('partitions read ids by the account prefix', 0, () => {
      const d: StatusDiffs = new StatusDiffs();
      d.markRead('1$a', false, true, '1$f', '');
      d.markRead('1$b', true, false, '1$f', '');
      d.markRead('2$c', false, true, '2$f', '');
      const parts = d.readPartitionsByAccount();
      expect(parts.has('1')).assertTrue();
      expect(parts.has('2')).assertTrue();
      const p1 = parts.get('1');
      const p2 = parts.get('2');
      expect(p1 !== undefined).assertTrue();
      expect(p2 !== undefined).assertTrue();
      expect(p1!.readIds.length).assertEqual(1);
      expect(p1!.readIds[0]).assertEqual('1$a');
      expect(p1!.unreadIds.length).assertEqual(1);
      expect(p1!.unreadIds[0]).assertEqual('1$b');
      expect(p2!.readIds.length).assertEqual(1);
      expect(p2!.readIds[0]).assertEqual('2$c');
    });

    it('partitions star ids by the account prefix', 0, () => {
      const d: StatusDiffs = new StatusDiffs();
      d.markStarred('1$a', true, false, '1$f');
      d.markStarred('2$b', false, true, '2$f');
      const parts = d.starPartitionsByAccount();
      const p1 = parts.get('1');
      const p2 = parts.get('2');
      expect(p1 !== undefined).assertTrue();
      expect(p2 !== undefined).assertTrue();
      expect(p1!.starredIds[0]).assertEqual('1$a');
      expect(p2!.unstarredIds[0]).assertEqual('2$b');
    });

    it('unprefixed ids stay in the empty-account partition', 0, () => {
      const d: StatusDiffs = new StatusDiffs();
      d.markRead('plain-id', false, true, 'f', 'g');
      const parts = d.readPartitionsByAccount();
      expect(parts.has('')).assertTrue();
      const p = parts.get('');
      expect(p !== undefined).assertTrue();
      expect(p!.readIds[0]).assertEqual('plain-id');
    });
  });

  describe('ReadStatusStore per-account routing', () => {
    it('flush sends each account\'s pending ids to that account\'s batch call', 0, async () => {
      const mock: MockKit = new MockKit();
      const calledAccounts: string[] = [];
      const perAccountRead = mock.mockFunc(rssRepository, rssRepository.markReadBatchForAccount);
      when(perAccountRead)(ArgumentMatchers.any, ArgumentMatchers.any, ArgumentMatchers.any)
        .afterAction((accountId: string, ids: string[], _starred: boolean): Promise<string[]> => {
          calledAccounts.push(accountId);
          return Promise.resolve(ids);
        });
      const perAccountStar = mock.mockFunc(rssRepository, rssRepository.markStarredBatchForAccount);
      when(perAccountStar)(ArgumentMatchers.any, ArgumentMatchers.any, ArgumentMatchers.any)
        .afterAction((accountId: string, ids: string[], _starred: boolean): Promise<string[]> => {
          calledAccounts.push(`star:${accountId}`);
          return Promise.resolve(ids);
        });

      await readStatusStore.flush();
      readStatusStore.markRead('1$a1', false, true, '1$f', '');
      readStatusStore.markRead('2$a2', false, true, '2$f', '');
      readStatusStore.markStarred('1$a1', true, false, '1$f');
      await readStatusStore.flush();

      expect(calledAccounts.indexOf('1') >= 0).assertTrue();
      expect(calledAccounts.indexOf('2') >= 0).assertTrue();
      expect(calledAccounts.indexOf('star:1') >= 0).assertTrue();
      expect(readStatusStore.hasPending('1$a1')).assertFalse();
      expect(readStatusStore.hasPending('2$a2')).assertFalse();
      mock.clear(rssRepository);
    });

    it('a failed remote push on account 1 does not move account 2\'s ids', 0, async () => {
      const mock: MockKit = new MockKit();
      const perAccountRead = mock.mockFunc(rssRepository, rssRepository.markReadBatchForAccount);
      when(perAccountRead)(ArgumentMatchers.any, ArgumentMatchers.any, ArgumentMatchers.any)
        .afterAction((accountId: string, ids: string[], _read: boolean): Promise<string[]> => {
          return Promise.resolve(accountId === '1' ? [] : ids);
        });
      const perAccountStar = mock.mockFunc(rssRepository, rssRepository.markStarredBatchForAccount);
      when(perAccountStar)(ArgumentMatchers.any, ArgumentMatchers.any, ArgumentMatchers.any)
        .afterAction((_accountId: string, ids: string[], _flag: boolean): Promise<string[]> => Promise.resolve(ids));

      await readStatusStore.flush();
      readStatusStore.markRead('1$fail', false, true, '1$f', '');
      readStatusStore.markRead('2$ok', false, true, '2$f', '');
      await readStatusStore.flush();

      expect(readStatusStore.hasPending('1$fail')).assertFalse();
      expect(readStatusStore.hasPending('2$ok')).assertFalse();
      expect(readStatusStore.hasRemotePending('1$fail')).assertTrue();
      expect(readStatusStore.hasRemotePending('2$ok')).assertFalse();
      readStatusStore.clearConfirmed('1$fail');
      mock.clear(rssRepository);
    });

    it('clearAccount drops only the deleted account\'s pending state', 0, async () => {
      const mock: MockKit = new MockKit();
      const perAccountRead = mock.mockFunc(rssRepository, rssRepository.markReadBatchForAccount);
      when(perAccountRead)(ArgumentMatchers.any, ArgumentMatchers.any, ArgumentMatchers.any)
        .afterAction((_accountId: string, ids: string[], _flag: boolean): Promise<string[]> => Promise.resolve(ids));
      const perAccountStar = mock.mockFunc(rssRepository, rssRepository.markStarredBatchForAccount);
      when(perAccountStar)(ArgumentMatchers.any, ArgumentMatchers.any, ArgumentMatchers.any)
        .afterAction((_accountId: string, ids: string[], _flag: boolean): Promise<string[]> => Promise.resolve(ids));

      await readStatusStore.flush();
      readStatusStore.markRead('1$a', false, true, '1$f', '');
      readStatusStore.markRead('2$b', false, true, '2$f', '');
      readStatusStore.clearAccount('1');

      expect(readStatusStore.hasPending('1$a')).assertFalse();
      expect(readStatusStore.hasPending('2$b')).assertTrue();
      // The surviving account's mark still flushes normally.
      await readStatusStore.flush();
      expect(readStatusStore.hasPending('2$b')).assertFalse();
      mock.clear(rssRepository);
    });
  });
}
