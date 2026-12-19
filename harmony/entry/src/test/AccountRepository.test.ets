import { describe, it, expect, MockKit, when, afterAll } from '@ohos/hypium';
import { accountRepository, DEFAULT_GROUP_SUFFIX } from '../main/ets/account/AccountRepository';
import { database } from '../main/ets/data/Database';
import { Account, AccountType, CredentialCodec, EMPTY_SECURITY_KEY, RemoteCredentials, dbId } from '../main/ets/account/AccountModels';
import { gReaderTokenStore } from '../main/ets/rss/GReaderTokenStore';
import { clearAccountTombstones } from '../main/ets/account/AccountTombstones';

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

  describe('AccountRepository default group id', () => {
    it('DEFAULT_GROUP_SUFFIX produces a stable dbId', 0, () => {
      expect(dbId('1', DEFAULT_GROUP_SUFFIX)).assertEqual('1$' + DEFAULT_GROUP_SUFFIX);
    });
  });
}
