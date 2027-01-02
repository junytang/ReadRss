import { Account } from '../account/AccountModels';
import { Article, Feed, FeedGroup } from '../model/Models';

export interface SyncResult {
  succeeded: number;
  failed: number;
  newArticles: number;
  /** Newly inserted articles that are still UNREAD. Notifications use this
   *  instead of newArticles: a fresh sync can import hundreds of already-read
   *  rows, which must not be announced as "new". */
  unreadArticles: number;
  /** Per-feed counts of newly inserted unread articles (quiet feeds already
   *  excluded). Used for per-feed notifications; absent for protocols that do
   *  not report it (the summary notification covers those). */
  newByFeed?: FeedNewCount[];
}

/** Newly inserted unread article count for one feed. */
export interface FeedNewCount {
  feedId: string;
  feedTitle: string;
  count: number;
}

/** Accumulate one feed's new-article count into the result (dedup by id). */
export function addNewByFeed(result: SyncResult, feedId: string, feedTitle: string, count: number): void {
  if (count <= 0 || feedId.length === 0) {
    return;
  }
  if (result.newByFeed === undefined) {
    result.newByFeed = [];
  }
  const list: FeedNewCount[] = result.newByFeed;
  for (const entry of list) {
    if (entry.feedId === feedId) {
      entry.count += count;
      return;
    }
  }
  list.push({ feedId: feedId, feedTitle: feedTitle, count: count });
}

/** Pending notification for one feed, coalesced across all sync batches. */
export interface FeedNotify {
  feedTitle: string;
  firstTitle: string;
  count: number;
}

/** Total unread articles collected for notifications (deduplicated per feed). */
export function unreadNotifyCount(entries: Map<string, FeedNotify>): number {
  let total: number = 0;
  entries.forEach((entry: FeedNotify): void => {
    total += entry.count;
  });
  return total;
}

/** Coalesce one unread article into the per-feed notification map, skipping
 *  read rows. Shared by all sync services (was three byte-identical copies). */
export function addFeedNotify(
  notifyByFeed: Map<string, FeedNotify>, article: Article
): void {
  if (article.isRead) {
    return;
  }
  const entry: FeedNotify | undefined = notifyByFeed.get(article.feedId);
  if (entry === undefined) {
    notifyByFeed.set(article.feedId, {
      feedTitle: article.feedTitle, firstTitle: article.title, count: 1,
    });
  } else {
    entry.count += 1;
  }
}

/** Contract shared by the local, Fever and Google Reader sync implementations. */
export interface FeedSyncService {
  readonly canImportSubscription: boolean;
  readonly canAddSubscription: boolean;
  readonly canMoveSubscription: boolean;
  readonly canDeleteSubscription: boolean;
  readonly canUpdateSubscription: boolean;

  sync(account: Account): Promise<SyncResult>;
  /** Subscribe to a feed. `title` overrides the discovered feed title when
   *  non-empty; `groupId` places the feed in a chosen group (both optional —
   *  the service falls back to its protocol default). All protocols implement
   *  this; Fever (read-only protocol) does a local fetch+parse. */
  subscribe(account: Account, url: string, title?: string, groupId?: string): Promise<Feed>;
  markRead(account: Account, articleIds: string[], read: boolean, before?: number): Promise<string[]>;
  /** Protocol-level bulk mark for a whole feed/group/all scope. When present,
   *  markAllRead() uses it instead of one request per article id. */
  markAllRead?(account: Account, feedId: string, groupId: string, read: boolean, before?: number): Promise<void>;
  // NOTE: markReadGroup / markReadFeed / deleteGroup are implemented by all
  // services but currently have no UI caller — kept intentionally, not cleaned.
  markReadGroup(account: Account, groupId: string, read: boolean, before?: number): Promise<void>;
  markReadFeed(account: Account, feedId: string, read: boolean, before?: number): Promise<void>;
  markStarred(account: Account, article: Article, starred: boolean): Promise<void>;
  /** Batch star toggle: one DB update + one network call where the protocol
   *  allows (GReader). Returns ids the server confirmed for retry purposes. */
  markStarredBatch(account: Account, articleIds: string[], starred: boolean): Promise<string[]>;
  deleteFeed(account: Account, feedId: string): Promise<void>;
  /** Import an OPML document into the account's server-side subscriptions.
   *  Implemented by GReader/FreshRSS (subscription/import) and Miniflux
   *  (/v1/import); absent where the protocol offers no such API (Fever). */
  importOpml?(account: Account, opmlXml: string): Promise<void>;
  /** Fetch full content on demand when a stored article has no body (read-only ids). */
  fetchContent?(account: Account, article: Article): Promise<string>;
  /** Batch body fetch for prefetching: returns article DB id -> body html.
   *  Takes ids only — the batch endpoints key on the remote id, so callers
   *  must not have to marshal full Article rows. Services whose protocol has
   *  a multi-id endpoint (GReader contents, Fever with_ids) implement this so
   *  the prefetcher can fill dozens of bodies in one request; everyone else
   *  leaves it undefined and callers fall back to per-article fetchContent. */
  fetchContents?(account: Account, ids: string[]): Promise<Map<string, string>>;
  /** Create a group. `destFeed` is the feed being edited when the call comes
   *  from the feed-options dialog; GReader expresses "create category" as a
   *  subscription/edit on that feed, so the param is required there to avoid
   *  an empty `s` (HTTP 400). Android's addGroup(destFeed, name) parity. */
  addGroup?(account: Account, name: string, destFeed?: Feed): Promise<FeedGroup>;
  renameGroup?(account: Account, group: FeedGroup): Promise<void>;
  renameFeed?(account: Account, feed: Feed): Promise<void>;
  moveFeed?(account: Account, originGroupId: string, feed: Feed): Promise<void>;
  /** Atomic rename+move in a single server request. When present the facade
   *  uses this instead of separate renameFeed/moveFeed calls (Miniflux can
   *  send title + category_id in one PUT). `feed` is the stored row; the
   *  new values are passed explicitly so a failure never mutates it. */
  updateFeed?(account: Account, feed: Feed, newTitle: string, newGroupId: string): Promise<void>;
  deleteGroup?(account: Account, group: FeedGroup): Promise<void>;
  validCredentials(account: Account): Promise<boolean>;
  clearAuthorization(): void;
}

export function emptySyncResult(): SyncResult {
  return { succeeded: 0, failed: 0, newArticles: 0, unreadArticles: 0 };
}
