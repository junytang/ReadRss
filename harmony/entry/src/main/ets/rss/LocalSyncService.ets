import { Account, dbId } from '../account/AccountModels';
import { database } from '../data/Database';
import { settingsStore } from '../data/SettingsStore';
import { Article, Feed, FeedGroup } from '../model/Models';
import { beginSync, notifySyncBatch, notifyContentReady } from './SyncProgress';
import { ParsedFeed, RssParser } from './RssParser';
import { FeedSyncService, SyncResult } from './SyncService';
import { Logger } from '../common/Logger';
import { forEachLimited, SYNC_CONCURRENCY } from './SyncRuntime';
import { FeedSyncState, setFeedSyncState, pruneFeedSyncStates } from './FeedSyncStatus';
import { isAccountDeleted } from '../account/AccountTombstones';
import { backgroundSyncAborted } from './BackgroundSyncSession';
import { normalizeFeedText } from '../model/FeedDisplay';
import {
  normalizeFeedUrl, fetchFeedText, resolveTitle, resolveGroupId,
} from './SubscribeSupport';

/** Direct RSS/Atom fetching. Equivalent to Android's LocalRssService. */
export class LocalSyncService implements FeedSyncService {
  readonly canImportSubscription: boolean = true;
  readonly canAddSubscription: boolean = true;
  readonly canMoveSubscription: boolean = true;
  readonly canDeleteSubscription: boolean = true;
  readonly canUpdateSubscription: boolean = true;

  private parser: RssParser = new RssParser();

  /** Thin seam over the shared fetch so tests can stub the network. */
  private fetch(url: string): Promise<string> {
    return fetchFeedText(url);
  }

  async subscribe(account: Account, rawUrl: string, title?: string, groupId?: string): Promise<Feed> {
    const url: string = normalizeFeedUrl(rawUrl);
    const existing: Feed | undefined = await database.getFeedByUrl(account.id, url);
    if (existing) {
      return existing;
    }
    const feedId: string = dbId(
      account.id,
      `${Date.now().toString()}-${Math.floor(Math.random() * 1e9).toString()}`
    );
    const parsed: ParsedFeed = this.parser.parse(await this.fetch(url), feedId, url);
    const feed: Feed = {
      id: feedId,
      title: resolveTitle(title, normalizeFeedText(parsed.title)),
      url: normalizeFeedText(url),
      groupId: resolveGroupId(groupId, ''),
      iconUrl: '',
      sortOrder: Date.now(),
      unreadCount: parsed.articles.length,
      starredCount: 0,
    };
    await database.upsertFeed(feed, account.id);
    await database.insertArticles(parsed.articles, account.id, true);
    return feed;
  }

  async sync(account: Account): Promise<SyncResult> {
    const feeds: Feed[] = await database.listFeeds(account.id);
    const result: SyncResult = { succeeded: 0, failed: 0, newArticles: 0, unreadArticles: 0 };
    const batchSize: number = settingsStore.get().fetchBatchSize;
    beginSync();
    // Two subscription rows can point at the same URL (duplicate add, or URLs
    // that normalise to the same form). Download each distinct URL once, then
    // parse per feed so each row keeps its own feedId and display title.
    const feedsByUrl: Map<string, Feed[]> = new Map<string, Feed[]>();
    const representatives: Feed[] = [];
    for (const feed of feeds) {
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
      let raw: string;
      try {
        raw = await this.fetch(representative.url);
      } catch (error) {
        // The account can be deleted while this fetch is in flight. remove()
        // already cleared its states; writing Failed here would re-add entries
        // that the end-of-sync prune cannot remove (these feeds are still in
        // the sync's snapshot) — a process-lifetime leak.
        if (isAccountDeleted(account.id) || backgroundSyncAborted()) {
          return;
        }
        result.failed += members.length;
        for (const feed of members) {
          setFeedSyncState(feed.id, FeedSyncState.Failed);
        }
        Logger.error(`Local sync failed for ${representative.url}: ${(error as Error).message}`);
        return;
      }
      for (const feed of members) {
        if (isAccountDeleted(account.id) || backgroundSyncAborted()) {
          return;
        }
        try {
          const parsed: ParsedFeed = this.parser.parse(raw, feed.id, feed.title);
          if (parsed.title.length > 0 && parsed.title !== feed.title) {
            feed.title = parsed.title;
            await database.upsertFeed(feed, account.id);
          }
          for (let start: number = 0; start < parsed.articles.length; start += batchSize) {
            const chunk: Article[] = parsed.articles.slice(start, start + batchSize);
            // Ignore existing rows: a re-sync must not reset read/starred state or
            // wipe cached full text (matches Android's insertListIfNotExist).
            const inserted: number = await database.insertArticles(chunk, account.id, true);
            result.newArticles += inserted;
            result.unreadArticles += inserted;
            notifySyncBatch();
          }
          result.succeeded += 1;
          setFeedSyncState(feed.id, FeedSyncState.Ok);
        } catch (error) {
          result.failed += 1;
          setFeedSyncState(feed.id, FeedSyncState.Failed);
          Logger.error(`Local sync failed for ${feed.url}: ${(error as Error).message}`);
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
    await database.deleteFeedById(feedId);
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
