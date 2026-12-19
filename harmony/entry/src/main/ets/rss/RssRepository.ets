import { Account, accountPrefixOf } from '../account/AccountModels';
import { accountRepository } from '../account/AccountRepository';
import { database, ArticleCounts, ArticleCursor } from '../data/Database';
import { Article, ArticleNeighbors, Feed, FeedGroup } from '../model/Models';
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
  AppStorage.setOrCreate<boolean>('syncActive', true);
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
  AppStorage.setOrCreate<boolean>('syncActive', activeSyncCount > 0);
  bumpTick('syncActiveTick');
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
      throw new Error('没有可用账号');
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
      const updates: Array<Promise<void>> = [];
      contents.forEach((html: string, articleId: string): void => {
        if (html.length > 0) {
          updates.push(database.updateArticleContent(articleId, html));
        }
      });
      await Promise.all(updates);
    }
  }

  /** Startup cleanup so the database does not grow without bound. Uses the
   *  GLOBAL keepDays setting only; the per-account keepArchived field is NOT
   *  consulted yet (matching Android is tracked as future work). Unread and
   *  starred articles are never removed, so a fully unread account still
   *  grows — see Database.deleteArticlesBefore for the exact predicate. */
  async cleanExpiredArticles(keepDays: number = 30): Promise<number> {
    if (keepDays <= 0) {
      return 0; // 0 means keep forever
    }
    const now: number = Date.now();
    const cutoff: number = now - keepDays * 24 * 3600 * 1000;
    // Scope cleanup per account so one account's retention cannot affect another.
    let removed: number = 0;
    for (const account of await accountRepository.list()) {
      removed += await database.deleteArticlesBefore(cutoff, account.id);
    }
    if (removed > 0) {
      Logger.info(`Cleaned ${removed} expired articles (older than ${keepDays} days)`);
      bumpTick('feedDataTick');
    }
    return removed;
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
    const key: string = account.id;
    const inFlight: Promise<SyncResult> | undefined = this.syncInFlight.get(key);
    if (inFlight !== undefined) {
      return inFlight;
    }
    const task: Promise<SyncResult> = this.doSync(account);
    this.syncInFlight.set(key, task);
    try {
      return await task;
    } finally {
      if (this.syncInFlight.get(key) === task) {
        this.syncInFlight.delete(key);
      }
    }
  }

  private async doSync(account: Account): Promise<SyncResult> {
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
      const result: SyncResult = await syncServiceFor(account).sync(account);
      succeeded = result.failed === 0;
      failedCount = result.failed;
      return result;
    } catch (error) {
      Logger.error(`Sync failed: ${(error as Error).message}`);
      throw error as Error;
    } finally {
      // Single authoritative end signal for every protocol and every error
      // path. Services only signal first-batch readiness; the final reload and
    // toast belong here, after all batches and reconciliation are committed.
      endActiveSync(account.id);
      notifySyncFinal(succeeded, failedCount, account.id);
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
  }

  /** Rename and/or move a feed. When the protocol can do both in one request
   *  (Miniflux) that path is used; otherwise rename then move. The stored row
   *  is never mutated until the server accepts (a failed call leaves it clean). */
  async updateFeed(feedId: string, title: string, groupId: string): Promise<void> {
    const account: Account = await this.activeAccount();
    const service: FeedSyncService = syncServiceFor(account);
    if (!service.canUpdateSubscription) {
      throw new Error('当前账号协议不支持编辑订阅源');
    }
    const feed: Feed | undefined = await database.getFeedById(feedId);
    if (!feed) {
      throw new Error('订阅源不存在');
    }
    const trimmedTitle: string = title.trim();
    if (trimmedTitle.length === 0) {
      throw new Error('名称不能为空');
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
        throw new Error('当前账号协议不支持重命名');
      }
      await service.renameFeed(account, working);
    }
    if (move) {
      if (service.moveFeed === undefined) {
        throw new Error('当前账号协议不支持移动分组');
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
      throw new Error('名称不能为空');
    }
    if (service.addGroup === undefined) {
      throw new Error('当前账号协议不支持新建分组');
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
