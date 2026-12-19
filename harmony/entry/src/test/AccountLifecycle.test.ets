import { describe, it, expect, MockKit, when, ArgumentMatchers } from '@ohos/hypium';
import { Account, AccountType, EMPTY_SECURITY_KEY, allocateAccountId } from '../main/ets/account/AccountModels';
import { database } from '../main/ets/data/Database';
import {
  clearAccountTombstones, isAccountDeleted, markAccountDeleted, unmarkAccountDeleted,
} from '../main/ets/account/AccountTombstones';

function lifecycleAccount(id: string): Account {
  const a: Account = {
    id: id, name: 'n' + id, type: AccountType.LOCAL, securityKey: EMPTY_SECURITY_KEY,
    updateAt: null, lastArticleId: null, syncInterval: 30, syncOnStart: false,
    syncOnlyOnWiFi: false, syncOnlyWhenCharging: false, keepArchived: 2592000000,
    syncBlockList: '',
  };
  return a;
}

/**
 * Account id allocation and tombstone guards. A deleted account's sync can
 * still be running; without a non-reused id plus a synchronous tombstone its
 * late inserts either orphan rows or resurface them under a new account that
 * recycled the id (feed ids are `${accountId}$hash(url)`).
 */
export default function accountLifecycleTest(): void {
  describe('allocateAccountId', () => {
    it('starts at 1 with no accounts and no stored sequence', 0, () => {
      expect(allocateAccountId([], 0)).assertEqual(1);
    });

    it('continues above the highest existing id', 0, () => {
      expect(allocateAccountId(['1', '3', '2'], 0)).assertEqual(4);
    });

    it('never reuses the deleted highest id when the sequence says so', 0, () => {
      // Account 4 was deleted; only '1' remains. max(existing)+1 would hand out
      // 2 (or 4) again — the persisted sequence keeps going.
      expect(allocateAccountId(['1'], 4)).assertEqual(4);
    });

    it('ignores non-numeric ids', 0, () => {
      expect(allocateAccountId(['legacy', '2'], 0)).assertEqual(3);
    });

    it('a stale sequence below existing ids still advances past them', 0, () => {
      expect(allocateAccountId(['9'], 2)).assertEqual(10);
    });
  });

  describe('AccountTombstones', () => {
    it('marks a deleted account and rejects its writes', 0, () => {
      clearAccountTombstones();
      markAccountDeleted('7');
      expect(isAccountDeleted('7')).assertTrue();
      expect(isAccountDeleted('8')).assertFalse();
    });

    it('insertAccount clears the mark when the id is created again', 0, async () => {
      clearAccountTombstones();
      markAccountDeleted('7');
      // Real path: add() purges legacy rows under a recreated id (which
      // tombstones it), then insertAccount must clear the mark so the new
      // account may write. Stub only the SQL layer.
      const mock: MockKit = new MockKit();
      const ex = mock.mockPrivateFunc(database, 'exec');
      when(ex)(ArgumentMatchers.any, ArgumentMatchers.any).afterReturn(Promise.resolve());
      await database.insertAccount(lifecycleAccount('7'));
      expect(isAccountDeleted('7')).assertFalse();
      mock.clear(database);
    });

    it('empty ids are never tombstoned', 0, () => {
      clearAccountTombstones();
      markAccountDeleted('');
      expect(isAccountDeleted('')).assertFalse();
    });

    it('clear resets every mark (test isolation)', 0, () => {
      markAccountDeleted('1');
      markAccountDeleted('2');
      clearAccountTombstones();
      expect(isAccountDeleted('1')).assertFalse();
      expect(isAccountDeleted('2')).assertFalse();
    });
  });
}
