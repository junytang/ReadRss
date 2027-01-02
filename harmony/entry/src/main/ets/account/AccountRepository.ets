import { database } from '../data/Database';
import { settingsStore } from '../data/SettingsStore';
import {
  Account,
  AccountType,
  EMPTY_SECURITY_KEY,
  RemoteCredentials,
  allocateAccountId,
  dbId,
  emptyCredentials,
} from './AccountModels';
import { CredentialVault } from './CredentialVault';
import { readStatusStore } from '../rss/ReadStatusStore';
import { Feed, FeedGroup } from '../model/Models';
import { Logger } from '../common/Logger';
import { gReaderTokenStore } from '../rss/GReaderTokenStore';
import { INOREADER_BASE_URL, inoreaderTokenIdentity } from '../rss/InoreaderOAuth';
import { markAccountDeleted } from './AccountTombstones';
import { clearFeedSyncStates } from '../rss/FeedSyncStatus';
import { removeFeedSecrets } from '../rss/FeedAuth';

export const DEFAULT_GROUP_SUFFIX: string = 'read_you_app_default_group';
const INITIAL_FEED_URL: string = 'https://github.com/ReadYouApp/ReadYou/releases.atom';

interface CachedCredentials {
  credentials: RemoteCredentials;
  expiresAt: number;
}

/** Owns account CRUD and the currently selected account, like Android's AccountService. */
class ReadYouAccountRepository {
  private static readonly MAX_CREDENTIAL_CACHE: number = 16;
  // Decoded credentials contain a plaintext password. Keep the decode cache
  // short-lived (and cleared on background) so hot badge refreshes avoid
  // repeated DES work without retaining secrets for the whole process lifetime.
  private static readonly CREDENTIAL_CACHE_TTL_MS: number = 30000;
  private ensureTask?: Promise<void>;
  private firstRun: boolean = false;
  // Hot UI reads (listFeeds/listGroups/listArticles/counts) all resolve the
  // active account. Caching it avoids a redundant getAccount DB round trip on
  // every repository call; sync refreshes its account from the DB separately
  // because another process may advance sync cursors.
  private activeCacheId: string = '';
  private activeCacheHit: boolean = false;
  private activeAccountCache?: Account;
  // Remote credential decoding is DES + JSON; listFeeds runs on every sync
  // badge tick, so reuse the decoded object until the security key changes.
  private credentialCache: Map<string, CachedCredentials> = new Map<string, CachedCredentials>();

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
    const id: string = settingsStore.get().activeAccountId;
    if (this.activeCacheHit && this.activeCacheId === id) {
      return this.activeAccountCache;
    }
    const account: Account | undefined = await database.getAccount(id);
    this.activeCacheId = id;
    this.activeCacheHit = true;
    this.activeAccountCache = account;
    return account;
  }

  private invalidateAccount(id: string): void {
    if (this.activeCacheId === id) {
      this.activeCacheHit = false;
      this.activeAccountCache = undefined;
    }
    const prefix: string = `${id}|`;
    for (const key of Array.from(this.credentialCache.keys())) {
      if (key.startsWith(prefix)) {
        this.credentialCache.delete(key);
      }
    }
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
        : CredentialVault.put(id, credentials),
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
    this.activeCacheId = id;
    this.activeCacheHit = true;
    this.activeAccountCache = account;
    return account;
  }

  async update(account: Account, credentials?: RemoteCredentials): Promise<void> {
    if (account.type === AccountType.LOCAL) {
      // Switching a remote account to the local type must not leave its old
      // secret orphaned in the vault.
      account.securityKey = EMPTY_SECURITY_KEY;
      CredentialVault.remove(account.id);
    } else if (credentials) {
      account.securityKey = CredentialVault.put(account.id, credentials);
    }
    await database.updateAccount(account);
    this.invalidateAccount(account.id);
  }

  /** Deletes an account. The last account may be removed too; the empty-state
   *  UI guides the user. The first-run navigation guide is NOT re-armed. */
  async remove(id: string): Promise<boolean> {
    // Mark BEFORE any await: a sync for this account may be between its feed
    // fetch and its DB inserts, and its writes must be rejected from now on
    // (otherwise it resurrects feed/article rows for a deleted account).
    markAccountDeleted(id);
    this.invalidateAccount(id);
    const wasActive: boolean = settingsStore.get().activeAccountId === id;
    // Read the account BEFORE deleting it: GReader/FreshRSS cache ClientLogin
    // tokens keyed by server+username, and those must go with the account —
    // otherwise the token outlives the account and would be silently reused
    // by a later account pointing at the same server (review fix 4.4).
    const account: Account | undefined = await database.getAccount(id);
    // Collect feed ids first: their vault-held per-feed secrets (HTTP password,
    // custom headers) must be wiped together with the feeds.
    let feedIds: string[] = [];
    try {
      feedIds = await database.listFeedIds(id);
    } catch (error) {
      Logger.warn(`Feed id scan for account removal failed: ${(error as Error).message}`);
    }
    await database.deleteAccount(id);
    for (const feedId of feedIds) {
      removeFeedSecrets(feedId);
    }
    // Discard pending read/star marks belonging to the deleted account so a
    // later flush cannot push them under another account's server connection.
    readStatusStore.clearAccount(id);
    // Drop the deleted account's runtime fetch states too: a stale Failed mark
    // would otherwise outlive the account (and never be cleared, since ids are
    // no longer reused it would just leak).
    clearFeedSyncStates(id);
    if (account !== undefined
      && (account.type === AccountType.GOOGLE_READER || account.type === AccountType.FRESH_RSS)) {
      try {
        // Read the credentials BEFORE removing the vault entry: token cleanup
        // needs the server URL and username.
        const credentials: RemoteCredentials = this.credentials(account);
        await gReaderTokenStore.clear(credentials.serverUrl, credentials.username);
      } catch (error) {
        // Best-effort cleanup: a credential-decode or storage failure must
        // never block the account deletion itself.
        Logger.warn(`GReader token cleanup failed: ${(error as Error).message}`);
      }
    } else if (account !== undefined && account.type === AccountType.INOREADER) {
      try {
        // OAuth access tokens are cached under the client-id-scoped identity;
        // the refresh token itself lives in the vault and is removed below.
        const credentials: RemoteCredentials = this.credentials(account);
        await gReaderTokenStore.clear(
          INOREADER_BASE_URL,
          inoreaderTokenIdentity(credentials.oauthClientId ?? '', credentials.username)
        );
      } catch (error) {
        Logger.warn(`Inoreader token cleanup failed: ${(error as Error).message}`);
      }
    }
    // Drop the secret from the OS vault as well: no orphaned credential can
    // outlive the account row.
    CredentialVault.remove(id);
    // Token cleanup above decoded credentials again; drop that transient
    // cache entry so a deleted account leaves no plaintext password in memory.
    this.invalidateAccount(id);
    const remaining: Account[] = await database.listAccounts();
    if (remaining.length === 0) {
      await settingsStore.setActiveAccountId('');
    } else if (wasActive || settingsStore.get().activeAccountId.length === 0) {
      await settingsStore.setActiveAccountId(remaining[0].id);
    }
    return true;
  }

  /** Persist a rotated Inoreader refresh token. Only the vault secret is
   *  rewritten: updating the whole account row here could clobber sync
   *  cursors or settings changed while the refresh was in flight. */
  async updateOAuthRefreshToken(account: Account, refreshToken: string): Promise<void> {
    if (account.type !== AccountType.INOREADER || refreshToken.length === 0) {
      return;
    }
    const current: RemoteCredentials = this.credentials(account);
    if ((current.oauthRefreshToken ?? '') === refreshToken) {
      return;
    }
    const updated: RemoteCredentials = {
      serverUrl: current.serverUrl,
      username: current.username,
      password: current.password,
      clientCertificateAlias: current.clientCertificateAlias,
      oauthClientId: current.oauthClientId ?? '',
      oauthClientSecret: current.oauthClientSecret ?? '',
      oauthRefreshToken: refreshToken,
      oauthRedirectUri: current.oauthRedirectUri ?? '',
    };
    const marker: string = CredentialVault.put(account.id, updated);
    if (marker !== account.securityKey) {
      await database.updateAccountSecurityKey(account.id, marker);
      account.securityKey = marker;
    }
    this.invalidateAccount(account.id);
  }

  switchTo(id: string): Promise<void> {
    return settingsStore.setActiveAccountId(id);
  }

  credentials(account: Account): RemoteCredentials {
    if (account.type === AccountType.LOCAL) {
      return emptyCredentials();
    }
    const key: string = `${account.id}|${account.securityKey}`;
    const now: number = Date.now();
    const cached: CachedCredentials | undefined = this.credentialCache.get(key);
    if (cached !== undefined && cached.expiresAt > now) {
      return cached.credentials;
    }
    if (cached !== undefined) {
      this.credentialCache.delete(key);
    }
    const decoded: RemoteCredentials = CredentialVault.get(account.id, account.securityKey);
    while (this.credentialCache.size >= ReadYouAccountRepository.MAX_CREDENTIAL_CACHE) {
      const oldest: string | undefined = this.credentialCache.keys().next().value;
      if (oldest === undefined) {
        break;
      }
      this.credentialCache.delete(oldest);
    }
    this.credentialCache.set(key, {
      credentials: decoded,
      expiresAt: now + ReadYouAccountRepository.CREDENTIAL_CACHE_TTL_MS,
    });
    return decoded;
  }

  /** Drop decrypted credentials from memory (called when the app backgrounds). */
  clearCredentialCache(): void {
    this.credentialCache.clear();
  }
}

export const accountRepository: ReadYouAccountRepository = new ReadYouAccountRepository();
