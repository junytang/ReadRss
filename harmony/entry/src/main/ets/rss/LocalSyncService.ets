import { Account, dbId } from '../account/AccountModels';
import { database } from '../data/Database';
import { settingsStore } from '../data/SettingsStore';
import { Article, Feed, FeedGroup } from '../model/Models';
import { beginSync, notifySyncBatch, notifyContentReady } from './SyncProgress';
import { ParsedFeed, RssParser } from './RssParser';
import { FeedSyncService, SyncResult, addNewByFeed } from './SyncService';
import { Logger } from '../common/Logger';
import { forEachLimited, SYNC_CONCURRENCY } from './SyncRuntime';
import { FeedSyncState, setFeedSyncState, pruneFeedSyncStates } from './FeedSyncStatus';
import { isAccountDeleted } from '../account/AccountTombstones';
import { backgroundSyncAborted } from './BackgroundSyncSession';
import { normalizeFeedText } from '../model/FeedDisplay';
import { md5Hex } from '../common/Md5';
import {
  normalizeFeedUrl, fetchFeedResponse, FeedFetchResult, resolveTitle, resolveGroupId,
} from './SubscribeSupport';
import { discoverFeed, DiscoveredFeed } from './FeedDiscovery';
import { feedRequestHeaders } from './FeedAuth';

/** Direct RSS/Atom/JSON Feed fetching. Equivalent to Android's LocalRssService. */
export class LocalSyncService implements FeedSyncService {
  readonly canImportSubscription: boolean = true;
  readonly canAddSubscription: boolean = true;
  readonly canMoveSubscription: boolean = true;
  readonly canDeleteSubscription: boolean = true;
  readonly canUpdateSubscription: boolean = true;

  private parser: RssParser = new RssParser();

  private allowPrivateHosts(): boolean {
    return settingsStore.get().allowPrivateFeedHosts;
  }

  /** Thin seam over the shared fetch so tests can stub the network. */
  private fetch(url: string): Promise<FeedFetchResult> {
    return fetchFeedResponse(url, {
      allowPrivateHost: this.allowPrivateHosts(),
      timeoutMs: 10000,
    });
  }

  private async recordSuccess(
    feedId: string, etag: string, lastModified: string, contentHash: string, syncedAt: number
  ): Promise<void> {
    try {
      await database.updateFeedFetchSuccess(feedId, etag, lastModified, contentHash, syncedAt);
    } catch (error) {
      Logger.warn(`Persist sync checkpoint failed: ${(error as Error).message}`);
    }
  }

  private async recordError(feedId: string, message: string): Promise<void> {
    try {
      await database.updateFeedSyncError(feedId, message);
    } catch (error) {
      Logger.warn(`Persist sync error failed: ${(error as Error).message}`);
    }
  }

  async subscribe(account: Account, rawUrl: string, title?: string, groupId?: string): Promise<Feed> {
    const url: string = normalizeFeedUrl(rawUrl);
    const existing: Feed | undefined = await database.getFeedByUrl(account.id, url);
    if (existing) {
      return existing;
    }
    // The pasted URL is often a site page rather than the feed itself: run
    // auto-discovery (link rel=alternate + well-known paths). The stored URL
    // is the discovered feed URL so later syncs hit the feed directly.
    const discovered: DiscoveredFeed = await discoverFeed(
      url, (candidate: string): Promise<FeedFetchResult> => this.fetch(candidate)
    );
    const feedUrl: string = normalizeFeedText(discovered.url);
    const duplicate: Feed | undefined = await database.getFeedByUrl(account.id, feedUrl);
    if (duplicate) {
      return duplicate;
    }
    const feedId: string = dbId(
      account.id,
      `${Date.now().toString()}-${Math.floor(Math.random() * 1e9).toString()}`
    );
    const parsed: ParsedFeed = this.parser.parse(discovered.text, feedId, feedUrl);
    const feed: Feed = {
      id: feedId,
      title: resolveTitle(title, normalizeFeedText(parsed.title)),
      url: feedUrl,
      groupId: resolveGroupId(groupId, ''),
      iconUrl: parsed.iconUrl,
      sortOrder: Date.now(),
      unreadCount: parsed.articles.length,
      starredCount: 0,
      // Remember what the feed calls itself; sync only updates the displayed
      // title while it still matches this value (i.e. was not customised).
      sourceTitle: parsed.title,
    };
    await database.upsertFeed(feed, account.id);
    for (const article of parsed.articles) {
      article.feedTitle = feed.title;
    }
    await database.insertArticles(parsed.articles, account.id, true);
    await this.recordSuccess(feedId, discovered.etag, discovered.lastModified,
      md5Hex(discovered.text), Date.now());
    return feed;
  }

  async sync(account: Account): Promise<SyncResult> {
    const feeds: Feed[] = await database.listFeeds(account.id);
    const result: SyncResult = {
      succeeded: 0, failed: 0, newArticles: 0, unreadArticles: 0, newByFeed: [],
    };
    const batchSize: number = settingsStore.get().fetchBatchSize;
    const allowPrivate: boolean = this.allowPrivateHosts();
    beginSync();
    // Two subscription rows can point at the same URL (duplicate add, or URLs
    // that normalise to the same form). Download each distinct URL once, then
    // parse per feed so each row keeps its own feedId and display title.
    const feedsByUrl: Map<string, Feed[]> = new Map<string, Feed[]>();
    const representatives: Feed[] = [];
    for (const feed of feeds) {
      if (feed.paused === true) {
        // Paused subscriptions are skipped: no fetch, no error, no status mark.
        continue;
      }
      setFeedSyncState(feed.id, FeedSyncState.Loading);
      const key: string = normalizeFeedText(feed.url);
      let members: Feed[] | undefined = feedsByUrl.get(key);
      if (members === undefined) {
        members = [];
        feedsByUrl.set(key, members);
        representatives.push(feed);
      }
      members.push(feed);
    }
    // Bounded concurrency: one slow feed must not block every other source.
    // Inserts remain serialized by Database.withTransaction.
    await forEachLimited(representatives, async (representative: Feed): Promise<void> => {
      // Account deleted while this sync was running: stop fetching and writing
      // (the DB layer also rejects the writes; this just saves the network).
      if (isAccountDeleted(account.id) || backgroundSyncAborted()) {
        return;
      }
      const members: Feed[] = feedsByUrl.get(normalizeFeedText(representative.url)) ?? [representative];
      let response: FeedFetchResult;
      try {
        response = await fetchFeedResponse(representative.url, {
          etag: representative.etag ?? '',
          lastModified: representative.lastModified ?? '',
          headers: feedRequestHeaders(representative),
          allowPrivateHost: allowPrivate,
        });
      } catch (error) {
        // The account can be deleted while this fetch is in flight. remove()
        // already cleared its states; writing Failed here would re-add entries
        // that the end-of-sync prune cannot remove (these feeds are still in
        // the sync's snapshot) — a process-lifetime leak.
        if (isAccountDeleted(account.id) || backgroundSyncAborted()) {
          return;
        }
        const message: string = (error as Error).message;
        result.failed += members.length;
        for (const feed of members) {
          setFeedSyncState(feed.id, FeedSyncState.Failed);
          await this.recordError(feed.id, message);
        }
        Logger.error(`Local sync failed for ${representative.url}: ${message}`);
        return;
      }
      const now: number = Date.now();
      if (response.status === 304) {
        // Conditional request: nothing changed on the server, skip parsing
        // and every DB write except the sync stamp.
        for (const feed of members) {
          if (isAccountDeleted(account.id) || backgroundSyncAborted()) {
            return;
          }
          await this.recordSuccess(feed.id, response.etag || (feed.etag ?? ''),
            response.lastModified || (feed.lastModified ?? ''), feed.contentHash ?? '', now);
          setFeedSyncState(feed.id, FeedSyncState.Ok);
          result.succeeded += 1;
        }
        return;
      }
      const raw: string = response.text;
      const contentHash: string = md5Hex(raw);
      for (const feed of members) {
        if (isAccountDeleted(account.id) || backgroundSyncAborted()) {
          return;
        }
        try {
          // Server ignores conditional headers (or sent no ETag): the content
          // hash still detects an unchanged document and skips parse + writes.
          if ((feed.contentHash ?? '').length > 0 && feed.contentHash === contentHash) {
            await this.recordSuccess(feed.id, response.etag, response.lastModified, contentHash, now);
            setFeedSyncState(feed.id, FeedSyncState.Ok);
            result.succeeded += 1;
            continue;
          }
          const parsed: ParsedFeed = this.parser.parse(raw, feed.id, feed.title);
          const parsedTitle: string = normalizeFeedText(parsed.title);
          const previousSource: string = feed.sourceTitle ?? '';
          // A title the user changed in the edit dialog is kept; an untouched
          // derived title follows the feed's current title.
          // An unknown previous source title (pre-upgrade row) is also treated
          // as custom so an existing user-visible name is never clobbered once.
          const customTitle: boolean = feed.title !== previousSource;
          const nextTitle: string = customTitle || parsedTitle.length === 0 ? feed.title : parsedTitle;
          const nextSourceTitle: string = parsedTitle.length > 0 ? parsedTitle : previousSource;
          const nextIcon: string = parsed.iconUrl.length > 0 ? parsed.iconUrl : feed.iconUrl;
          if (nextTitle !== feed.title || nextSourceTitle !== previousSource
            || nextIcon !== feed.iconUrl) {
            feed.title = nextTitle;
            feed.sourceTitle = nextSourceTitle;
            feed.iconUrl = nextIcon;
            await database.upsertFeed(feed, account.id);
          }
          for (let start: number = 0; start < parsed.articles.length; start += batchSize) {
            const chunk: Article[] = parsed.articles.slice(start, start + batchSize);
            // Resolve the feed title stored on each article to the current
            // (possibly user-customised) feed title.
            for (const article of chunk) {
              article.feedTitle = feed.title;
            }
            // Ignore existing rows: a re-sync must not reset read/starred state or
            // wipe cached full text (matches Android's insertListIfNotExist).
            const inserted: number = await database.insertArticles(chunk, account.id, true);
            result.newArticles += inserted;
            result.unreadArticles += inserted;
            if (inserted > 0 && feed.quiet !== true) {
              addNewByFeed(result, feed.id, feed.title, inserted);
            }
            // The feed corrected an existing article (title/body/date): refresh
            // those parsed fields without touching read/starred/full content.
            await database.updateLocalArticlesInPlace(chunk, account.id);
            notifySyncBatch();
          }
          if ((feed.keepLimit ?? 0) > 0) {
            await database.trimFeedArticles(feed.id, feed.keepLimit ?? 0);
          }
          await this.recordSuccess(feed.id, response.etag, response.lastModified, contentHash, now);
          result.succeeded += 1;
          setFeedSyncState(feed.id, FeedSyncState.Ok);
        } catch (error) {
          const message: string = (error as Error).message;
          result.failed += 1;
          setFeedSyncState(feed.id, FeedSyncState.Failed);
          await this.recordError(feed.id, message);
          Logger.error(`Local sync failed for ${feed.url}: ${message}`);
        }
      }
    }, SYNC_CONCURRENCY);
    // Forget states of feeds that are no longer in this account (removed while
    // the sync ran, or replaced after a URL change): nothing will ever settle
    // their Loading/Failed mark.
    const liveFeedIds: Set<string> = new Set<string>();
    for (const feed of feeds) {
      liveFeedIds.add(feed.id);
    }
    pruneFeedSyncStates(liveFeedIds, account.id);
    // All feed content is committed; stop the spinner here. The repository
    // emits the single syncFinishedTick at the real end of every sync.
    notifyContentReady();
    return result;
  }

  async markRead(account: Account, articleIds: string[], read: boolean, before?: number): Promise<string[]> {
    await database.setStates(articleIds, read, undefined);
    return articleIds.slice();
  }

  async markReadGroup(account: Account, groupId: string, read: boolean, before?: number): Promise<void> {
    // Local groups are not used as a sync scope in this MVP.
  }

  async markReadFeed(account: Account, feedId: string, read: boolean, before?: number): Promise<void> {
    await database.setStatesByFeed(account.id, feedId, read);
  }

  async markStarred(account: Account, article: Article, starred: boolean): Promise<void> {
    await this.markStarredBatch(account, [article.id], starred);
  }

  async markStarredBatch(account: Account, articleIds: string[], starred: boolean): Promise<string[]> {
    if (articleIds.length === 0) {
      return [];
    }
    await database.setStates(articleIds, undefined, starred);
    return articleIds;
  }

  async deleteFeed(account: Account, feedId: string): Promise<void> {
    // Unsubscribing must not throw away starred articles: remove the feed and
    // its unstarred rows, keep starred rows in the Starred tab.
    await database.deleteFeedKeepingStarred(feedId);
  }

  // Local feeds have no server state; rename/move are DB-only updates
  // (parity with Android's AbstractRssRepository defaults).
  async renameFeed(account: Account, feed: Feed): Promise<void> {
    await database.upsertFeed(feed, account.id);
  }

  async moveFeed(account: Account, originGroupId: string, feed: Feed): Promise<void> {
    await database.upsertFeed(feed, account.id);
  }

  // Local groups have no server state; DB-only insert with an account-scoped
  // random id (parity with Android's AbstractRssRepository.addGroup UUID id).
  async addGroup(account: Account, name: string, destFeed?: Feed): Promise<FeedGroup> {
    const groupId: string = dbId(
      account.id,
      `${Date.now().toString()}-${Math.floor(Math.random() * 1e9).toString()}`
    );
    const group: FeedGroup = { id: groupId, name: name, sortOrder: Date.now() };
    await database.upsertGroup(group, account.id);
    return group;
  }

  async validCredentials(account: Account): Promise<boolean> {
    return true;
  }

  clearAuthorization(): void {
    // Nothing to clear for direct feeds.
  }
}
