import { database } from '../data/Database';
import { settingsStore } from '../data/SettingsStore';
import {
  Account,
  AccountType,
  CredentialCodec,
  EMPTY_SECURITY_KEY,
  RemoteCredentials,
  allocateAccountId,
  dbId,
  emptyCredentials,
} from './AccountModels';
import { Feed, FeedGroup } from '../model/Models';
import { Logger } from '../common/Logger';
import { gReaderTokenStore } from '../rss/GReaderTokenStore';
import { markAccountDeleted } from './AccountTombstones';
import { clearFeedSyncStates } from '../rss/FeedSyncStatus';

export const DEFAULT_GROUP_SUFFIX: string = 'read_you_app_default_group';
const INITIAL_FEED_URL: string = 'https://github.com/ReadYouApp/ReadYou/releases.atom';

/** Owns account CRUD and the currently selected account, like Android's AccountService. */
class ReadYouAccountRepository {
  private ensureTask?: Promise<void>;
  private firstRun: boolean = false;

  async ensureDefault(): Promise<void> {
    if (!this.ensureTask) {
      this.ensureTask = this.doEnsureDefault();
    }
    return this.ensureTask;
  }

  /** AccountService.initWithDefaultAccount() creates account + default group + starter feed. */
  private async doEnsureDefault(): Promise<void> {
    const accounts: Account[] = await database.listAccounts();
    if (accounts.length === 0) {
      this.firstRun = true;
      // 首装不再自动创建本地账号（保留原代码，仅注释），由引导页让用户添加远程账号。
      // const local: Account = {
      //   id: '1',
      //   name: 'Read You',
      //   type: AccountType.LOCAL,
      //   securityKey: EMPTY_SECURITY_KEY,
      //   updateAt: null,
      //   lastArticleId: null,
      //   syncInterval: 30,
      //   syncOnStart: false,
      //   syncOnlyOnWiFi: false,
      //   syncOnlyWhenCharging: false,
      //   keepArchived: 2592000000,
      //   syncBlockList: '',
      // };
      // await database.insertAccount(local);
      // await this.createDefaultGroup('1');
      // const initialFeed: Feed = {
      //   id: dbId('1', `initial-${Date.now().toString()}`),
      //   title: 'ReadYou Releases',
      //   url: INITIAL_FEED_URL,
      //   groupId: dbId('1', DEFAULT_GROUP_SUFFIX),
      //   iconUrl: '',
      //   sortOrder: 0,
      //   unreadCount: 0,
      //   starredCount: 0,
      // };
      // await database.upsertFeed(initialFeed, '1');
      // Logger.info('Created default account, group and starter feed');
      return;
    }
    const active: string = settingsStore.get().activeAccountId;
    if (!accounts.some((account: Account) => account.id === active)) {
      await settingsStore.setActiveAccountId(accounts[0].id);
    }
  }

  isFirstRun(): boolean {
    return this.firstRun;
  }

  private async createDefaultGroup(accountId: string): Promise<void> {
    const group: FeedGroup = {
      id: dbId(accountId, DEFAULT_GROUP_SUFFIX),
      name: 'Defaults',
      sortOrder: 0,
    };
    await database.upsertGroup(group, accountId);
  }

  async list(): Promise<Account[]> {
    await this.ensureDefault();
    return database.listAccounts();
  }

  async active(): Promise<Account | undefined> {
    await this.ensureDefault();
    return await database.getAccount(settingsStore.get().activeAccountId);
  }

  /** Creates an account; credentials are DES-encrypted before storage. */
  async add(type: AccountType, name: string, credentials: RemoteCredentials): Promise<Account> {
    const accounts: Account[] = await this.list();
    const existingIds: string[] = accounts.map((account: Account): string => account.id);
    // Never recycle an id (Android AUTOINCREMENT parity): allocate from the
    // persisted sequence so an in-flight sync of a just-deleted account cannot
    // write rows under an id a new account is about to take. Persist the new
    // sequence BEFORE creating the account: if the app dies mid-create the id
    // is burnt instead of being handed out twice.
    const next: number = allocateAccountId(existingIds, await settingsStore.accountIdSeq());
    const id: string = next.toString();
    await settingsStore.setAccountIdSeq(next + 1);
    const account: Account = {
      id: id,
      name: name,
      type: type,
      securityKey: type === AccountType.LOCAL
        ? EMPTY_SECURITY_KEY
        : CredentialCodec.encodeCredentials(credentials),
      updateAt: null,
      lastArticleId: null,
      // Product default: manual (no period background task).
      syncInterval: 0,
      syncOnStart: false,
      syncOnlyOnWiFi: false,
      syncOnlyWhenCharging: false,
      // Editor default (1 week) — the save flow applies the user's choice over
      // this immediately, so there is no hidden global default.
      keepArchived: 604800000,
      syncBlockList: '',
    };
    // Purge rows a pre-fix build may have left under this id (recycled ids used
    // to inherit them). insertAccount below clears the tombstone this sets.
    await database.deleteAccount(id);
    await database.insertAccount(account);
    if (type === AccountType.LOCAL) {
      await this.createDefaultGroup(id);
    }
    await settingsStore.setActiveAccountId(id);
    return account;
  }

  async update(account: Account, credentials?: RemoteCredentials): Promise<void> {
    if (credentials && account.type !== AccountType.LOCAL) {
      account.securityKey = CredentialCodec.encodeCredentials(credentials);
    }
    await database.updateAccount(account);
  }

  /** Deletes an account. The last account may be removed too; the empty-state
   *  UI guides the user. The first-run navigation guide is NOT re-armed. */
  async remove(id: string): Promise<boolean> {
    // Mark BEFORE any await: a sync for this account may be between its feed
    // fetch and its DB inserts, and its writes must be rejected from now on
    // (otherwise it resurrects feed/article rows for a deleted account).
    markAccountDeleted(id);
    const wasActive: boolean = settingsStore.get().activeAccountId === id;
    // Read the account BEFORE deleting it: GReader/FreshRSS cache ClientLogin
    // tokens keyed by server+username, and those must go with the account —
    // otherwise the token outlives the account and would be silently reused
    // by a later account pointing at the same server (review fix 4.4).
    const account: Account | undefined = await database.getAccount(id);
    await database.deleteAccount(id);
    // Drop the deleted account's runtime fetch states too: a stale Failed mark
    // would otherwise outlive the account (and never be cleared, since ids are
    // no longer reused it would just leak).
    clearFeedSyncStates(id);
    if (account !== undefined
      && (account.type === AccountType.GOOGLE_READER || account.type === AccountType.FRESH_RSS)) {
      try {
        const credentials: RemoteCredentials = this.credentials(account);
        await gReaderTokenStore.clear(credentials.serverUrl, credentials.username);
      } catch (error) {
        // Best-effort cleanup: a credential-decode or storage failure must
        // never block the account deletion itself.
        Logger.warn(`GReader token cleanup failed: ${(error as Error).message}`);
      }
    }
    const remaining: Account[] = await database.listAccounts();
    if (remaining.length === 0) {
      await settingsStore.setActiveAccountId('');
    } else if (wasActive || settingsStore.get().activeAccountId.length === 0) {
      await settingsStore.setActiveAccountId(remaining[0].id);
    }
    return true;
  }

  switchTo(id: string): Promise<void> {
    return settingsStore.setActiveAccountId(id);
  }

  credentials(account: Account): RemoteCredentials {
    if (account.type === AccountType.LOCAL) {
      return emptyCredentials();
    }
    return CredentialCodec.decodeCredentials(account.securityKey);
  }
}

export const accountRepository: ReadYouAccountRepository = new ReadYouAccountRepository();
