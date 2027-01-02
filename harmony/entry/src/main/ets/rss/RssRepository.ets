import { Account, AccountType, accountPrefixOf, dbId } from '../account/AccountModels';
import { t } from '../common/I18n';
import { errorWithCode, ERROR_CODE_NO_ACCOUNT } from '../common/AppError';
import { accountRepository } from '../account/AccountRepository';
import { database, ArticleCounts, ArticleContentUpdate, ArticleCursor, FilterApplyCounts } from '../data/Database';
import { Article, ArticleNeighbors, Feed, FeedGroup, FilterRule } from '../model/Models';
import { saveFeedSecrets, removeFeedSecrets } from './FeedAuth';
import { FeedSyncService, SyncResult } from './SyncService';
import { syncServiceFor } from './SyncServiceFactory';
import { Logger } from '../common/Logger';
import { FullContentFetcher, FULL_CONTENT_VERSION_MARKER } from './FullContentFetcher';
import { readStatusStore } from './ReadStatusStore';
import { StatusCommitter } from './StatusCommitter';
import { articleBodyInFlight, fullContentInFlight } from './SyncRuntime';
import { notifySyncFinal } from './SyncProgress';
import { clearFeedSyncState } from './FeedSyncStatus';
import { bumpTick } from '../common/AppTicks';
import { backgroundSyncAborted } from './BackgroundSyncSession';
import { keepArchivedCutoff } from './BackgroundScheduleRules';
import { isAccountDeleted } from '../account/AccountTombstones';

// `syncActive` is a boolean UI gate, but syncs are keyed per account and can
// genuinely overlap (pull-to-refresh on A, switch to B, B's first sync starts).
// Counting them keeps the gate true until the LAST sync finishes: the old
// unconditional `false` in finally let the first one clear the flag while the
// other was still committing (spinner vanished, loadMore/reload gating broke).
// The per-account map lets the empty state ask "is THIS account syncing?"
// instead of showing "刷新中…" because some other account is.
let activeSyncCount: number = 0;
const syncingByAccount: Map<string, number> = new Map<string, number>();

/** True while the given account has its own sync in flight. */
export function isAccountSyncing(accountId: string): boolean {
  return accountId.length > 0 && syncingByAccount.has(accountId);
}

function beginActiveSync(accountId: string): void {
  activeSyncCount += 1;
  syncingByAccount.set(accountId, (syncingByAccount.get(accountId) ?? 0) + 1);
  try {
    AppStorage.setOrCreate<boolean>('syncActive', true);
  } catch (error) {
    // Background extension process has no UI store; the counter still tracks it.
  }
  bumpTick('syncActiveTick');
}

function endActiveSync(accountId: string): void {
  activeSyncCount = Math.max(0, activeSyncCount - 1);
  const remaining: number = (syncingByAccount.get(accountId) ?? 0) - 1;
  if (remaining <= 0) {
    syncingByAccount.delete(accountId);
  } else {
    syncingByAccount.set(accountId, remaining);
  }
  try {
    AppStorage.setOrCreate<boolean>('syncActive', activeSyncCount > 0);
  } catch (error) {
    // No UI store in the extension process.
  }
  bumpTick('syncActiveTick');
}

interface SyncRequest {
  account: Account;
  background: boolean;
}

function emptySyncResult(): SyncResult {
  const result: SyncResult = { succeeded: 0, failed: 0, newArticles: 0, unreadArticles: 0 };
  return result;
}

/** Facade used by the UI; always operates on the active account. */
class FeedRepository implements StatusCommitter {

  constructor() {
    // Break the ReadStatusStore ↔ RssRepository import cycle: inject the write
    // surface so the store depends on the StatusCommitter interface, not on
    // this singleton. Module load order guarantees the store singleton exists
    // before this constructor runs (ReadStatusStore no longer imports us).
    readStatusStore.setCommitter(this);
  }

  async activeAccount(): Promise<Account> {
    const account: Account | undefined = await accountRepository.active();
    if (!account) {
      throw errorWithCode(ERROR_CODE_NO_ACCOUNT, t('error_no_account'));
    }
    return account;
  }

  listAccounts() {
    return accountRepository.list();
  }

  async switchAccount(id: string): Promise<void> {
    await accountRepository.switchTo(id);
  }

  validCredentials(account: Account): Promise<boolean> {
    return syncServiceFor(account).validCredentials(account);
  }

  canAddSubscription(account: Account): boolean {
    return syncServiceFor(account).canAddSubscription;
  }

  canDeleteSubscription(account: Account): boolean {
    return syncServiceFor(account).canDeleteSubscription;
  }

  /** Some servers (e.g. Miniflux) emit icon URLs pointing at "localhost". */
  private fixIconUrl(iconUrl: string, serverUrl: string): string {
    if (iconUrl.length === 0 || iconUrl.indexOf('://localhost') < 0) {
      return iconUrl;
    }
    const match: Array<string> | null = serverUrl.match(/^(https?:\/\/[^\/]+)/i);
    if (!match || match.length < 2) {
      return iconUrl;
    }
    return iconUrl.replace(/^(https?:\/\/)[^\/]+/i, match[1]);
  }

  async listFeeds(): Promise<Feed[]> {
    const account: Account = await this.activeAccount();
    const feeds: Feed[] = await database.listFeeds(account.id);
    const serverUrl: string = accountRepository.credentials(account).serverUrl;
    for (const feed of feeds) {
      feed.iconUrl = this.fixIconUrl(feed.iconUrl, serverUrl);
    }
    return feeds;
  }

  async listGroups(): Promise<FeedGroup[]> {
    const account: Account = await this.activeAccount();
    return database.listGroups(account.id);
  }

  async listArticles(
    feedId: string, filter: string, limit: number,
    groupId?: string, sortAscending?: boolean, searchContent?: string,
    lightweight: boolean = false, cursor?: ArticleCursor
  ): Promise<Article[]> {
    const account: Account = await this.activeAccount();
    // Include pending local read/star changes in the WHERE clause so a just
    // starred article shows up in the starred tab before the delayed DB commit.
    return database.listArticles(
      account.id, feedId, filter, limit, groupId, sortAscending, searchContent, lightweight,
      readStatusStore.pendingFilterIds(), cursor
    );
  }

  /** Android prefetchArticleId: previous/next article in the visible list.
   *  Uses the scope captured when the article was opened (feed/group/filter/
   *  search), so "全部" spans every feed instead of staying in one source.
   *  Takes the already-loaded article so no extra full-body read is needed. */
  async neighborIds(
    article: Article,
    feedId: string = '', filter: string = '', groupId: string = '', searchText: string = ''
  ): Promise<ArticleNeighbors> {
    const empty: ArticleNeighbors = { previous: '', next: '' };
    if (!article || article.id.length === 0) {
      return empty;
    }
    const account: Account = await this.activeAccount();
    return database.neighborArticleIds(
      account.id, article.id, article.publishedAt, feedId, filter, groupId, searchText
    );
  }

  /** Source icon for one feed; avoids listing every feed to find one row. */
  async feedIconUrl(feedId: string): Promise<string> {
    const feed: Feed | undefined = await database.getFeedById(feedId);
    if (!feed) {
      return '';
    }
    const account: Account = await this.activeAccount();
    const serverUrl: string = accountRepository.credentials(account).serverUrl;
    return this.fixIconUrl(feed.iconUrl, serverUrl);
  }

  getArticle(id: string): Promise<Article | undefined> {
    return database.getArticle(id);
  }

  /** Metadata without the HTML bodies, for actions that only need title/link. */
  getArticleMeta(id: string): Promise<Article | undefined> {
    return database.getArticleMeta(id);
  }

  /** Lazily fetch the body for articles that were only stored as read-state ids. */
  async ensureArticleContent(articleId: string): Promise<Article | undefined> {
    let article: Article | undefined = await database.getArticle(articleId);
    if (!article || article.content.length > 0) {
      return article;
    }
    const account: Account = await this.activeAccount();
    const service: FeedSyncService = syncServiceFor(account);
    // Call through the service object: every implementation dereferences
    // `this` (api/remoteNumber), so detaching the method would throw.
    const hasFetchBody: boolean = service.fetchContent !== undefined;
    if (!hasFetchBody) {
      return article;
    }
    try {
      // Sync, the prefetcher and the reader can all ask for the same body at
      // once; the shared in-flight map makes that a single server request.
      const content: string = await articleBodyInFlight.run(articleId, (): Promise<string> =>
        service.fetchContent!(account, article as Article)
      );
      if (content.length > 0) {
        await database.updateArticleContent(articleId, content);
        article.content = content;
      }
    } catch (error) {
      Logger.error(`Fetch content failed: ${(error as Error).message}`);
    }
    return article;
  }

  /** Batch body backfill for the prefetcher: one filtered query finds the ids
   *  whose body is missing (cached bodies are never marshalled), then the ids
   *  are grouped by account (dbId's `${accountId}$` prefix, via
   *  accountPrefixOf) and each account service's batch endpoint (GReader
   *  contents, Fever with_ids) fills dozens of bodies in a few requests.
   *  Services without fetchContents() are left to the per-article
   *  ensureArticleContent fallback. */
  async ensureArticlesContents(ids: string[]): Promise<void> {
    if (ids.length === 0) {
      return;
    }
    const missing: string[] = await database.listIdsMissingContent(ids);
    if (missing.length === 0) {
      return;
    }
    const accounts: Account[] = await accountRepository.list();
    for (const account of accounts) {
      const accountIds: string[] = missing.filter((id: string): boolean =>
        accountPrefixOf(id) === account.id);
      if (accountIds.length === 0) {
        continue;
      }
      const service: FeedSyncService = syncServiceFor(account);
      if (service.fetchContents === undefined) {
        continue; // protocol has no multi-id endpoint; per-article path covers it
      }
      let contents: Map<string, string>;
      try {
        // Call through the service object, not a detached reference: the
        // implementations dereference `this` (this.api / settingsStore), so a
        // detached call throws a TypeError that the catch below would swallow,
        // silently disabling the batch path forever. Same rule as
        // ensureArticleContent above.
        contents = await service.fetchContents(account, accountIds);
      } catch (error) {
        Logger.warn(`Batch body backfill failed for account ${account.id}: ${(error as Error).message}`);
        continue;
      }
      const updates: ArticleContentUpdate[] = [];
      contents.forEach((html: string, articleId: string): void => {
        if (html.length > 0) {
          updates.push({ id: articleId, content: html });
        }
      });
      await database.updateArticleContents(updates);
    }
  }

  /** Startup cleanup so the database does not grow without bound. Each
   *  account's own keepArchived is authoritative (Android parity); 0 means
   *  "forever". Unread and starred articles are never removed, so a fully
   *  unread account still grows — see Database.deleteArticlesBefore. */
  async cleanExpiredArticlesForAll(): Promise<number> {
    let removed: number = 0;
    for (const account of await accountRepository.list()) {
      removed += await database.deleteArticlesBefore(
        keepArchivedCutoff(account.keepArchived, Date.now()), account.id
      );
    }
    if (removed > 0) {
      Logger.info(`Cleaned ${removed} expired articles (per-account retention)`);
      bumpTick('feedDataTick');
    }
    return removed;
  }

  /** Cleanup for one account (used by the background extension after sync). */
  async cleanExpiredArticlesForAccount(accountId: string): Promise<number> {
    const account: Account | undefined = await database.getAccount(accountId);
    if (account === undefined) {
      return 0;
    }
    const cutoff: number = keepArchivedCutoff(account.keepArchived, Date.now());
    if (cutoff <= 0) {
      return 0;
    }
    return database.deleteArticlesBefore(cutoff, accountId);
  }



  async clearFullContentCache(): Promise<void> {
    const account: Account = await this.activeAccount();
    await database.clearFullContent(account.id);
  }

  /** Debug only: wipe all local articles, reset sync cursors and pending marks
   *  so the next pull-to-refresh re-downloads everything from scratch. */
  async debugClearAllArticles(): Promise<number> {
    const account: Account = await this.activeAccount();
    const count: number = await database.debugClearAllArticles(account.id);
    readStatusStore.resetForDebugAccount(account.id);
    bumpTick('feedDataTick');
    bumpTick('articleListClearTick');
    return count;
  }

  /** True only for a body produced by the current extraction algorithm. */
  hasCurrentFullContent(article: Article): boolean {
    return article.fullContent.startsWith(FULL_CONTENT_VERSION_MARKER);
  }

  async ensureFullContent(articleId: string): Promise<Article | undefined> {
    const article: Article | undefined = await database.getArticle(articleId);
    return this.ensureFullContentFor(article);
  }

  /** Fetch + persist full text once per article id, shared across concurrent
   *  callers (prefetch window and the opened reader). */
  private fetchAndStoreFullContent(article: Article): Promise<string> {
    const id: string = article.id;
    // Shared registry de-dupes the prefetcher and the opened reader; on failure
    // the entry is removed so a later explicit re-fetch can start afresh.
    return fullContentInFlight.run(id, async (): Promise<string> => {
      const content: string = await FullContentFetcher.fetch(article.link, article.title);
      if (content.length > 0) {
        await database.updateArticleFullContent(id, content);
      }
      return content;
    });
  }

  /** Ensure full text for an already-loaded article, avoiding a second DB read.
   *  Used by the prefetcher, whose list rows carry only summary fields. */
  async ensureFullContentFor(article?: Article): Promise<Article | undefined> {
    // Re-fetch when the cached body came from an older extraction algorithm.
    if (!article || article.link.length === 0 || this.hasCurrentFullContent(article)) {
      return article;
    }
    const content: string = await this.fetchAndStoreFullContent(article);
    if (content.length > 0) {
      article.fullContent = content;
    }
    return article;
  }

  async unreadCount(feedId?: string, groupId?: string): Promise<number> {
    const account: Account = await this.activeAccount();
    return database.countUnread(account.id, feedId, groupId);
  }

  /** Account-wide unread count including optimistic marks that are still only
   *  in memory (the launcher badge must update on the SAME background
   *  transition the user leaves the app; DB alone lags until the debounced
   *  flush commits, which was the "badge updates one backgrounding late" bug). */
  async unreadCountWithPending(): Promise<number> {
    const account: Account = await this.activeAccount();
    const base: number = await database.countUnread(account.id);
    return Math.max(0, base + readStatusStore.unreadDeltaForAccount(account.id));
  }

  async articleCount(filter: string, feedId?: string, groupId?: string): Promise<number> {
    const account: Account = await this.activeAccount();
    return database.countArticles(account.id, filter, feedId, groupId);
  }

  /** Unread + starred + total in one query (three COUNT queries before). */
  async articleCounts(feedId?: string, groupId?: string): Promise<ArticleCounts> {
    const account: Account = await this.activeAccount();
    return database.articleCounts(account.id, feedId, groupId);
  }

  // A single in-flight sync PER ACCOUNT serves all callers. Multiple pages
  // (and the first-launch sync) can request a sync at once; sharing the
  // promise avoids duplicate network requests against the server. Keyed by
  // account id (not one global slot): deleting an account while its sync is
  // still running must NOT make the next account's first sync reuse the dead
  // account's promise — that silently skipped the new account's initial sync
  // and left its list empty until a manual pull.
  private syncInFlight: Map<string, Promise<SyncResult>> = new Map<string, Promise<SyncResult>>();

  async syncAll(): Promise<SyncResult> {
    const account: Account = await this.activeAccount();
    return this.enqueueSync(account, false);
  }

  /** Sync one account by id, used by the background WorkScheduler extension
   *  (which has no notion of an "active" account). `background` selects how
   *  long to wait for the cross-process DB lease: the background run skips if
   *  the UI is syncing, the UI waits briefly for a background run to abort. */
  async syncAccount(accountId: string, background: boolean = false): Promise<SyncResult> {
    if (accountId.length === 0 || isAccountDeleted(accountId)) {
      return emptySyncResult();
    }
    const account: Account | undefined = await database.getAccount(accountId);
    if (account === undefined) {
      return emptySyncResult();
    }
    return this.enqueueSync(account, background);
  }

  private async enqueueSync(account: Account, background: boolean): Promise<SyncResult> {
    const key: string = account.id;
    const inFlight: Promise<SyncResult> | undefined = this.syncInFlight.get(key);
    if (inFlight !== undefined) {
      return inFlight;
    }
    const request: SyncRequest = { account: account, background: background };
    const task: Promise<SyncResult> = this.doSync(request);
    this.syncInFlight.set(key, task);
    try {
      return await task;
    } finally {
      if (this.syncInFlight.get(key) === task) {
        this.syncInFlight.delete(key);
      }
    }
  }

  /** Guard the shared DB: UI and the WorkScheduler extension are separate
   *  processes, so an in-memory flag cannot serialize them. The lease row in
   *  SQLite can; it expires so a killed process cannot deadlock the other. */
  private async takeSyncLease(accountId: string, owner: string, background: boolean): Promise<boolean> {
    const deadline: number = background ? 0 : Date.now() + 6000;
    for (;;) {
      if (await database.acquireSyncLease(accountId, owner, 130000)) {
        return true;
      }
      if (background || Date.now() >= deadline) {
        return false;
      }
      await new Promise<void>((resolve: () => void): void => {
        setTimeout(resolve, 250);
      });
    }
  }

  private async doSync(request: SyncRequest): Promise<SyncResult> {
    const account: Account = request.account;
    const background: boolean = request.background;
    const owner: string = `${background ? 'bg' : 'ui'}:${Date.now().toString()}`;
    if (!(await this.takeSyncLease(account.id, owner, background))) {
      // The other process is syncing. A background run yields immediately; the
      // UI waits ~6s above for the background run to notice the foreground and
      // abort, then reports it instead of a fake "success".
      Logger.info(`[BgSync] Sync skipped: lease busy for account ${account.id}`);
      if (background) {
        return emptySyncResult();
      }
      throw new Error(t('error_sync_in_progress'));
    }
    let succeeded: boolean = false;
    let failedCount: number = 0;
    // Global sync signal: true while ANY sync (page pull or background) is
    // committing, so the list can gate loadMore / expand uniformly. Page-local
    // isSyncing only covers pull-to-refresh.
    beginActiveSync(account.id);
    try {
      // Push optimistic marks BEFORE reconciliation. Without this, the 10s
      // batcher debounce leaves a window where the server still has the old
      // state and sync's toUnread/toUnstar/toRead overwrite what the user just
      // changed. flush() never throws (it retries).
      await readStatusStore.flush();
      if (backgroundSyncAborted()) {
        return emptySyncResult();
      }
      // Refresh the account row once per sync: background sync runs in another
      // process and advances updateAt/lastArticleId, so the cached active
      // account from hot UI reads may hold stale cursors.
      let syncAccount: Account = account;
      try {
        const fresh: Account | undefined = await database.getAccount(account.id);
        if (fresh !== undefined) {
          syncAccount = fresh;
        }
      } catch (error) {
        Logger.warn(`Sync account refresh failed: ${(error as Error).message}`);
      }
      // The service computes "inserted AND still unread" (first-screen delta +
      // main-pass notify map). A DB net delta here was wrong: reconciliation of
      // OLD rows (read↔unread) leaked into the "new articles" notification.
      const result: SyncResult = await syncServiceFor(syncAccount).sync(syncAccount);
      succeeded = result.failed === 0;
      failedCount = result.failed;
      // Remote protocols sync the whole account in one batch: stamp every
      // feed's persisted sync time / clear its error here. Local sync records
      // each feed individually inside LocalSyncService.
      if (syncAccount.type !== AccountType.LOCAL) {
        try {
          await database.markFeedsSynced(syncAccount.id, Date.now());
        } catch (error) {
          Logger.warn(`Persist sync time failed: ${(error as Error).message}`);
        }
      }
      // Per-feed retention (keep_limit) applies to every protocol: unread and
      // starred rows are never trimmed, only old read ones beyond the limit.
      try {
        await database.trimAccountFeedArticles(syncAccount.id);
      } catch (error) {
        Logger.warn(`Apply per-feed retention failed: ${(error as Error).message}`);
      }
      return result;
    } catch (error) {
      const message: string = (error as Error).message;
      Logger.error(`Sync failed: ${message}`);
      if (account.type !== AccountType.LOCAL) {
        try {
          await database.markFeedsSyncError(account.id, message);
        } catch (dbError) {
          Logger.warn(`Persist sync error failed: ${(dbError as Error).message}`);
        }
      }
      throw error as Error;
    } finally {
      // Single authoritative end signal for every protocol and every error
      // path. Services only signal first-batch readiness; the final reload and
    // toast belong here, after all batches and reconciliation are committed.
      endActiveSync(account.id);
      notifySyncFinal(succeeded, failedCount, account.id);
      await database.releaseSyncLease(account.id, owner);
    }
  }

  /** Subscribe to `url` under the active account. `title` overrides the
   *  discovered feed name; `groupId` places the feed in a chosen group (both
   *  optional — protocol defaults apply). Every protocol implements this. */
  async subscribe(url: string, title?: string, groupId?: string): Promise<Feed> {
    const account: Account = await this.activeAccount();
    const service: FeedSyncService = syncServiceFor(account);
    if (!service.canAddSubscription) {
      throw new Error('Unsupported');
    }
    return service.subscribe(account, url, title, groupId);
  }

  async removeFeed(id: string): Promise<void> {
    const account: Account = await this.activeAccount();
    const service: FeedSyncService = syncServiceFor(account);
    if (!service.canDeleteSubscription) {
      throw new Error('Unsupported');
    }
    await service.deleteFeed(account, id);
    // Drop the row's runtime fetch state (local sync spinner/error mark): the
    // feed is gone, and a Loading/Failed entry nothing ever settles would leak
    // in the state map until the whole account is deleted.
    clearFeedSyncState(id);
    // No vault secret may outlive the feed row it belonged to.
    removeFeedSecrets(id);
  }

  /** Persist per-feed advanced settings (local fetch controls + retention /
   *  notification preferences). Password and header block go through the
   *  credential vault; only their markers reach the feed row. */
  async updateFeedSettings(
    feedId: string, paused: boolean, quiet: boolean, keepLimit: number,
    httpUser: string, httpPassword: string, headersText: string
  ): Promise<void> {
    const feed: Feed | undefined = await database.getFeedById(feedId);
    if (!feed) {
      throw new Error(t('error_feed_not_found'));
    }
    const trimmedLimit: number = Math.max(0, Math.min(10000, Math.floor(keepLimit)));
    const markers: string[] = saveFeedSecrets(feedId, httpPassword, headersText);
    await database.updateFeedSettings(
      feedId, paused, quiet, trimmedLimit, httpUser.trim(), markers[0], markers[1]
    );
    bumpTick('feedDataTick');
  }

  // ------------------------------ filter rules -----------------------------

  async listFilterRules(): Promise<FilterRule[]> {
    const account: Account = await this.activeAccount();
    return database.listFilterRules(account.id);
  }

  async saveFilterRule(rule: FilterRule): Promise<FilterRule> {
    const account: Account = await this.activeAccount();
    const saved: FilterRule = {
      id: rule.id.length > 0
        ? rule.id
        : dbId(account.id, `rule-${Date.now().toString()}-${Math.floor(Math.random() * 1e9).toString()}`),
      feedId: rule.feedId,
      field: rule.field,
      matchMode: rule.matchMode,
      pattern: rule.pattern,
      action: rule.action,
      enabled: rule.enabled,
    };
    await database.upsertFilterRule(saved, account.id);
    return saved;
  }

  async deleteFilterRule(id: string): Promise<void> {
    await database.deleteFilterRule(id);
  }

  /** Re-run every enabled rule over already stored articles and report how
   *  many rows were marked read / starred / hidden. */
  async reapplyFilterRules(): Promise<FilterApplyCounts> {
    const account: Account = await this.activeAccount();
    const counts: FilterApplyCounts = await database.applyFilterRulesToExisting(account.id);
    if (counts.read > 0 || counts.starred > 0 || counts.hidden > 0) {
      bumpTick('feedDataTick');
    }
    return counts;
  }

  /** Rename and/or move a feed. When the protocol can do both in one request
   *  (Miniflux) that path is used; otherwise rename then move. The stored row
   *  is never mutated until the server accepts (a failed call leaves it clean). */
  async updateFeed(feedId: string, title: string, groupId: string): Promise<void> {
    const account: Account = await this.activeAccount();
    const service: FeedSyncService = syncServiceFor(account);
    if (!service.canUpdateSubscription) {
      throw new Error(t('error_protocol_edit_unsupported'));
    }
    const feed: Feed | undefined = await database.getFeedById(feedId);
    if (!feed) {
      throw new Error(t('error_feed_not_found'));
    }
    const trimmedTitle: string = title.trim();
    if (trimmedTitle.length === 0) {
      throw new Error(t('error_name_required'));
    }
    const originGroupId: string = feed.groupId;
    const rename: boolean = trimmedTitle !== feed.title;
    const move: boolean = groupId !== originGroupId;
    if (!rename && !move) {
      return;
    }
    // Atomic path (single request): the service builds the updated row itself.
    if (service.updateFeed !== undefined) {
      await service.updateFeed(account, feed, trimmedTitle, groupId);
      return;
    }
    // Generic two-step: operate on explicit copies so `feed` stays pristine.
    let working: Feed = this.editedFeed(feed, trimmedTitle, originGroupId);
    if (rename) {
      if (service.renameFeed === undefined) {
        throw new Error(t('error_rename_unsupported'));
      }
      await service.renameFeed(account, working);
    }
    if (move) {
      if (service.moveFeed === undefined) {
        throw new Error(t('error_move_unsupported'));
      }
      working = this.editedFeed(feed, trimmedTitle, groupId);
      await service.moveFeed(account, originGroupId, working);
    }
  }

  /** Explicit copy of a feed row with edited title/group (ArkTS-safe, no spread). */
  private editedFeed(feed: Feed, title: string, groupId: string): Feed {
    return {
      id: feed.id, title: title, url: feed.url, groupId: groupId,
      iconUrl: feed.iconUrl, sortOrder: feed.sortOrder,
      unreadCount: feed.unreadCount, starredCount: feed.starredCount,
      // Keep the last source title so local sync can tell a derived title from
      // a user-renamed (custom) one after an edit/move.
      sourceTitle: feed.sourceTitle ?? '',
    };
  }

  /** Create a group on the server (local protocol: DB-only) and return it.
   *  The caller then moves feeds into it via updateFeed. Read-only protocols
   *  (Fever) reject this, mirroring Android's addGroup flow. `destFeed` is the
   *  feed being edited — GReader builds the request from it. */
  async addGroup(name: string, destFeed?: Feed): Promise<FeedGroup> {
    const account: Account = await this.activeAccount();
    const service: FeedSyncService = syncServiceFor(account);
    const trimmed: string = name.trim();
    if (trimmed.length === 0) {
      throw new Error(t('error_name_required'));
    }
    if (service.addGroup === undefined) {
      throw new Error(t('error_add_group_unsupported'));
    }
    return await service.addGroup(account, trimmed, destFeed);
  }

  async markRead(id: string, read: boolean, before?: number): Promise<string[]> {
    const account: Account = await this.activeAccount();
    // Return the ids the server actually confirmed so the caller can queue a
    // retry for failures instead of silently trusting the optimistic UI.
    return syncServiceFor(account).markRead(account, [id], read, before);
  }

  async markReadBatch(ids: string[], read: boolean, before?: number): Promise<string[]> {
    if (ids.length === 0) {
      return [];
    }
    const account: Account = await this.activeAccount();
    return syncServiceFor(account).markRead(account, ids, read, before);
  }

  /** Account-explicit batch write used by ReadStatusStore.flush: pending marks
   *  are routed by the account id embedded in the article id, never by the
   *  currently active account (switching accounts with pending marks used to
   *  push account A's remote ids through account B's server connection).
   *  A deleted/missing account has nothing left to persist or push, so its ids
   *  are reported as handled and the store drops the stale diffs. */
  async markReadBatchForAccount(accountId: string, ids: string[], read: boolean): Promise<string[]> {
    if (ids.length === 0) {
      return [];
    }
    const account: Account | undefined = await database.getAccount(accountId);
    if (account === undefined || isAccountDeleted(accountId)) {
      return ids.slice();
    }
    return syncServiceFor(account).markRead(account, ids, read);
  }

  async markStarredBatchForAccount(accountId: string, ids: string[], starred: boolean): Promise<string[]> {
    if (ids.length === 0) {
      return [];
    }
    const account: Account | undefined = await database.getAccount(accountId);
    if (account === undefined || isAccountDeleted(accountId)) {
      return ids.slice();
    }
    return syncServiceFor(account).markStarredBatch(account, ids, starred);
  }

  /** No UI caller at the moment (the drawer's group actions go through
   *  markAllRead). Kept with the interface's other protocol-level methods. */
  async markReadGroup(groupId: string, read: boolean, before?: number): Promise<void> {
    const account: Account = await this.activeAccount();
    await syncServiceFor(account).markReadGroup(account, groupId, read, before);
  }

  async markStarred(articleId: string, starred: boolean): Promise<void> {
    const account: Account = await this.activeAccount();
    // Only the remote id is needed for the tag edit; avoid loading the body.
    const article: Article | undefined = await database.getArticleMeta(articleId);
    if (!article) {
      return;
    }
    await syncServiceFor(account).markStarred(account, article, starred);
  }

  async markStarredBatch(ids: string[], starred: boolean): Promise<string[]> {
    if (ids.length === 0) {
      return [];
    }
    const account: Account = await this.activeAccount();
    return syncServiceFor(account).markStarredBatch(account, ids, starred);
  }

  /** Mark all unread articles in the current scope (feed / group / all) as read.
   *  Only ids are read from the database: loading every unread article body just
   *  to collect ids could pull 100k full HTML documents into memory. */
  async markAllRead(feedId: string, groupId?: string): Promise<void> {
    const account: Account = await this.activeAccount();
    const service: FeedSyncService = syncServiceFor(account);
    // Prefer the protocol's bulk endpoint (one request per feed/stream) over
    // one request per article id — Fever/GReader implement it.
    if (service.markAllRead !== undefined) {
      await service.markAllRead(account, feedId, groupId ?? '', true);
      return;
    }
    const ids: string[] = await database.listArticleIds(account.id, 'unread', feedId, groupId);
    if (ids.length === 0) {
      return;
    }
    await service.markRead(account, ids, true);
  }

  /** Mark every unread article of one feed as read for a SPECIFIC account.
   *  Used by notification actions: the background sync that produced the
   *  notification may belong to an account other than the active one, so the
   *  active-account-only markAllRead would hit the wrong server. */
  async markAllReadForAccount(accountId: string, feedId: string): Promise<void> {
    if (accountId.length === 0 || feedId.length === 0) {
      return;
    }
    const account: Account | undefined = await database.getAccount(accountId);
    if (account === undefined || isAccountDeleted(accountId)) {
      return;
    }
    const service: FeedSyncService = syncServiceFor(account);
    if (service.markAllRead !== undefined) {
      await service.markAllRead(account, feedId, '', true);
      return;
    }
    const ids: string[] = await database.listArticleIds(accountId, 'unread', feedId, '');
    if (ids.length === 0) {
      return;
    }
    await service.markRead(account, ids, true);
  }

  /** Mark unread articles in scope that were published before `before` (ms).
   *  Mirrors Android's markAsReadFromListByDate for the 1/3/7-day bar options. */
  async markAllReadBefore(feedId: string, groupId: string | undefined, before: number): Promise<void> {
    const account: Account = await this.activeAccount();
    const service: FeedSyncService = syncServiceFor(account);
    if (service.markAllRead !== undefined) {
      await service.markAllRead(account, feedId, groupId ?? '', true, before);
      return;
    }
    const ids: string[] = await database.listArticleIds(account.id, 'unread', feedId, groupId, before);
    if (ids.length === 0) {
      return;
    }
    await service.markRead(account, ids, true, before);
  }
}

export const rssRepository: FeedRepository = new FeedRepository();
