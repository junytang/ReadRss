import { describe, it, expect, MockKit, when, afterAll, ArgumentMatchers } from '@ohos/hypium';
import { accountRepository, DEFAULT_GROUP_SUFFIX } from '../main/ets/account/AccountRepository';
import { database } from '../main/ets/data/Database';
import { Account, AccountType, CredentialCodec, EMPTY_SECURITY_KEY, RemoteCredentials, dbId } from '../main/ets/account/AccountModels';
import { gReaderTokenStore } from '../main/ets/rss/GReaderTokenStore';
import { clearAccountTombstones } from '../main/ets/account/AccountTombstones';
import { settingsStore } from '../main/ets/data/SettingsStore';

function acc(id: string, type: AccountType): Account {
  const a: Account = {
    id: id, name: 'n' + id, type: type, securityKey: EMPTY_SECURITY_KEY,
    updateAt: null, lastArticleId: null, syncInterval: 30, syncOnStart: false,
    syncOnlyOnWiFi: false, syncOnlyWhenCharging: false, keepArchived: 2592000000,
    syncBlockList: '',
  };
  return a;
}

export default function accountRepositoryTest(): void {
  describe('AccountRepository.remove', () => {
    // remove() tombstones the id process-wide (by design). Clear the marks once
    // this suite finishes so later suites can still write rows for these ids.
    afterAll(() => {
      clearAccountTombstones();
    });

    it('allows removing the last account', 0, async () => {
      const mock: MockKit = new MockKit();
      const la = mock.mockFunc(database, database.listAccounts);
      // After deletion there are no accounts left: clear the active id but do
      // NOT re-arm the first-run navigation guide.
      when(la)().afterReturn(Promise.resolve([]));
      const da = mock.mockFunc(database, database.deleteAccount);
      when(da)('1').afterReturn(Promise.resolve());
      // remove() reads the account first (token cleanup, review fix 4.4); a
      // LOCAL account needs no GReader token handling.
      const ga = mock.mockFunc(database, database.getAccount);
      when(ga)('1').afterReturn(Promise.resolve(acc('1', AccountType.LOCAL)));
      AppStorage.setOrCreate<number>('firstRunTick', 0);
      const result: boolean = await accountRepository.remove('1');
      expect(result).assertTrue();
      mock.verify('deleteAccount', ['1']).once();
      expect(AppStorage.get<string>('activeAccountId') ?? 'x').assertEqual('');
      expect(AppStorage.get<number>('firstRunTick') ?? -1).assertEqual(0);
      mock.clear(database);
    });

    it('deletes and switches active when multiple accounts', 0, async () => {
      const mock: MockKit = new MockKit();
      const la = mock.mockFunc(database, database.listAccounts);
      const accounts: Account[] = [acc('1', AccountType.LOCAL), acc('2', AccountType.FEVER)];
      when(la)().afterReturn(Promise.resolve(accounts));
      const da = mock.mockFunc(database, database.deleteAccount);
      when(da)('1').afterReturn(Promise.resolve());
      const ga = mock.mockFunc(database, database.getAccount);
      when(ga)('1').afterReturn(Promise.resolve(acc('1', AccountType.LOCAL)));
      const result: boolean = await accountRepository.remove('1');
      expect(result).assertTrue();
      mock.verify('deleteAccount', ['1']).once();
      mock.clear(database);
    });

    it('GReader removal clears the cached token before listing remaining', 0, async () => {
      const mock: MockKit = new MockKit();
      const ga = mock.mockFunc(database, database.getAccount);
      const gAccount: Account = acc('1', AccountType.GOOGLE_READER);
      when(ga)('1').afterReturn(Promise.resolve(gAccount));
      const da = mock.mockFunc(database, database.deleteAccount);
      when(da)('1').afterReturn(Promise.resolve());
      const la = mock.mockFunc(database, database.listAccounts);
      when(la)().afterReturn(Promise.resolve([]));
      // cryptoFramework is unavailable in the test VM: stub the credential
      // decode so the token-cleanup path can be observed.
      const codecFn = mock.mockFunc(CredentialCodec, CredentialCodec.decodeCredentials);
      const creds: RemoteCredentials = {
        serverUrl: 'https://reader.example', username: 'alice',
        password: 'pw', clientCertificateAlias: '',
      };
      when(codecFn)('CvJ1PKM8EW8=').afterReturn(creds);
      const clearFn = mock.mockFunc(gReaderTokenStore, gReaderTokenStore.clear);
      when(clearFn)('https://reader.example', 'alice').afterReturn(Promise.resolve());

      const result: boolean = await accountRepository.remove('1');
      expect(result).assertTrue();
      mock.verify('deleteAccount', ['1']).once();
      mock.verify('clear', ['https://reader.example', 'alice']).once();
      mock.clear(database);
      mock.clear(gReaderTokenStore);
      mock.clear(CredentialCodec);
    });

    it('FRESH_RSS removal also clears the token', 0, async () => {
      const mock: MockKit = new MockKit();
      const ga = mock.mockFunc(database, database.getAccount);
      when(ga)('2').afterReturn(Promise.resolve(acc('2', AccountType.FRESH_RSS)));
      const da = mock.mockFunc(database, database.deleteAccount);
      when(da)('2').afterReturn(Promise.resolve());
      const la = mock.mockFunc(database, database.listAccounts);
      when(la)().afterReturn(Promise.resolve([]));
      const codecFn = mock.mockFunc(CredentialCodec, CredentialCodec.decodeCredentials);
      const creds: RemoteCredentials = {
        serverUrl: 'https://fresh.example', username: 'bob',
        password: 'pw', clientCertificateAlias: '',
      };
      when(codecFn)('CvJ1PKM8EW8=').afterReturn(creds);
      const clearFn = mock.mockFunc(gReaderTokenStore, gReaderTokenStore.clear);
      when(clearFn)('https://fresh.example', 'bob').afterReturn(Promise.resolve());

      const result: boolean = await accountRepository.remove('2');
      expect(result).assertTrue();
      mock.verify('clear', ['https://fresh.example', 'bob']).once();
      mock.clear(database);
      mock.clear(gReaderTokenStore);
      mock.clear(CredentialCodec);
    });

    it('token-cleanup failure never blocks the deletion', 0, async () => {
      const mock: MockKit = new MockKit();
      const ga = mock.mockFunc(database, database.getAccount);
      when(ga)('1').afterReturn(Promise.resolve(acc('1', AccountType.GOOGLE_READER)));
      const da = mock.mockFunc(database, database.deleteAccount);
      when(da)('1').afterReturn(Promise.resolve());
      const la = mock.mockFunc(database, database.listAccounts);
      when(la)().afterReturn(Promise.resolve([]));
      // Decode throws (crypto unavailable): remove() must still succeed.
      const codecFn = mock.mockFunc(CredentialCodec, CredentialCodec.decodeCredentials);
      when(codecFn)('CvJ1PKM8EW8=').afterThrow('crypto unavailable');

      const result: boolean = await accountRepository.remove('1');
      expect(result).assertTrue();
      mock.verify('deleteAccount', ['1']).once();
      mock.clear(database);
      mock.clear(CredentialCodec);
    });
  });

  describe('AccountRepository.credentials', () => {
    it('local account returns empty credentials', 0, () => {
      const c = accountRepository.credentials(acc('1', AccountType.LOCAL));
      expect(c.serverUrl).assertEqual('');
      expect(c.username).assertEqual('');
      expect(c.password).assertEqual('');
    });
  });

  describe('AccountRepository credential cache', () => {
    it('reuses decoded credentials for the same account/securityKey', 0, () => {
      const mock: MockKit = new MockKit();
      let decodes: number = 0;
      const creds: RemoteCredentials = {
        serverUrl: 'https://cached.example', username: 'u', password: 'p', clientCertificateAlias: '',
      };
      const codecFn = mock.mockFunc(CredentialCodec, CredentialCodec.decodeCredentials);
      when(codecFn)('CACHE_KEY_1').afterAction((): RemoteCredentials => {
        decodes++;
        return creds;
      });
      const a: Account = acc('cache-account', AccountType.GOOGLE_READER);
      a.securityKey = 'CACHE_KEY_1';
      const first: RemoteCredentials = accountRepository.credentials(a);
      const second: RemoteCredentials = accountRepository.credentials(a);
      expect(decodes).assertEqual(1);
      expect(first === second).assertTrue();
      expect(first.serverUrl).assertEqual('https://cached.example');
      // Explicit clear (also called on background) must drop decrypted secrets.
      accountRepository.clearCredentialCache();
      accountRepository.credentials(a);
      expect(decodes).assertEqual(2);
      accountRepository.clearCredentialCache();
      mock.clear(CredentialCodec);
    });

    it('remove clears cached credentials for the deleted account', 0, async () => {
      const mock: MockKit = new MockKit();
      let decodes: number = 0;
      const creds: RemoteCredentials = {
        serverUrl: 'https://rm.example', username: 'u', password: 'p', clientCertificateAlias: '',
      };
      const codecFn = mock.mockFunc(CredentialCodec, CredentialCodec.decodeCredentials);
      when(codecFn)('RM_KEY_1').afterAction((): RemoteCredentials => {
        decodes++;
        return creds;
      });
      const target: Account = acc('cache-rm-account', AccountType.GOOGLE_READER);
      target.securityKey = 'RM_KEY_1';
      accountRepository.credentials(target);
      expect(decodes).assertEqual(1);

      const ga = mock.mockFunc(database, database.getAccount);
      when(ga)(target.id).afterReturn(Promise.resolve(target));
      const da = mock.mockFunc(database, database.deleteAccount);
      when(da)(target.id).afterReturn(Promise.resolve());
      const la = mock.mockFunc(database, database.listAccounts);
      when(la)().afterReturn(Promise.resolve([]));
      const clearFn = mock.mockFunc(gReaderTokenStore, gReaderTokenStore.clear);
      when(clearFn)('https://rm.example', 'u').afterReturn(Promise.resolve());
      await accountRepository.remove(target.id);
      // remove() invalidated before token cleanup (so cleanup decoded again),
      // then invalidated once more afterwards: no deleted-account cache entry.
      expect(decodes).assertEqual(2);
      accountRepository.credentials(target);
      expect(decodes).assertEqual(3);
      accountRepository.clearCredentialCache();
      clearAccountTombstones();
      mock.clear(database);
      mock.clear(gReaderTokenStore);
      mock.clear(CredentialCodec);
    });
  });

  describe('AccountRepository.active cache', () => {
    it('reuses active account and invalidates on switch/update', 0, async () => {
      const mock: MockKit = new MockKit();
      const a1: Account = acc('cache-active-1', AccountType.LOCAL);
      const a2: Account = acc('cache-active-2', AccountType.LOCAL);
      const la = mock.mockFunc(database, database.listAccounts);
      when(la)().afterReturn(Promise.resolve([a1, a2]));
      let get1: number = 0;
      let get2: number = 0;
      const ga = mock.mockFunc(database, database.getAccount);
      when(ga)(a1.id).afterAction((): Promise<Account> => {
        get1++;
        return Promise.resolve(a1);
      });
      when(ga)(a2.id).afterAction((): Promise<Account> => {
        get2++;
        return Promise.resolve(a2);
      });
      await settingsStore.setActiveAccountId(a1.id);
      const first: Account | undefined = await accountRepository.active();
      const second: Account | undefined = await accountRepository.active();
      expect(first?.id).assertEqual(a1.id);
      expect(second?.id).assertEqual(a1.id);
      expect(get1).assertEqual(1);

      await accountRepository.switchTo(a2.id);
      await accountRepository.active();
      await accountRepository.active();
      expect(get2).assertEqual(1);

      // update() must invalidate the cached row for the same account id.
      const ua = mock.mockFunc(database, database.updateAccount);
      when(ua)(ArgumentMatchers.any).afterReturn(Promise.resolve());
      await accountRepository.update(a2);
      await accountRepository.active();
      expect(get2).assertEqual(2);

      mock.clear(database);
      await settingsStore.setActiveAccountId(a1.id);
    });
  });

  describe('AccountRepository default group id', () => {
    it('DEFAULT_GROUP_SUFFIX produces a stable dbId', 0, () => {
      expect(dbId('1', DEFAULT_GROUP_SUFFIX)).assertEqual('1$' + DEFAULT_GROUP_SUFFIX);
    });
  });
}
