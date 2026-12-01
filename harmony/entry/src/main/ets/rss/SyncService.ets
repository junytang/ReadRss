import { Account } from '../account/AccountModels';
import { Article, Feed, FeedGroup } from '../model/Models';

export interface SyncResult {
  succeeded: number;
  failed: number;
  newArticles: number;
}

/** Pending notification for one feed, coalesced across all sync batches. */
export interface FeedNotify {
  feedTitle: string;
  firstTitle: string;
  count: number;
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
  subscribe(account: Account, url: string): Promise<Feed>;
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
  /** Fetch full content on demand when a stored article has no body (read-only ids). */
  fetchContent?(account: Account, article: Article): Promise<string>;
  /** Batch body fetch for prefetching: returns article DB id -> body html.
   *  Takes ids only — the batch endpoints key on the remote id, so callers
   *  must not have to marshal full Article rows. Services whose protocol has
   *  a multi-id endpoint (GReader contents, Fever with_ids) implement this so
   *  the prefetcher can fill dozens of bodies in one request; everyone else
   *  leaves it undefined and callers fall back to per-article fetchContent. */
  fetchContents?(account: Account, ids: string[]): Promise<Map<string, string>>;
  addGroup?(account: Account, name: string): Promise<FeedGroup>;
  renameGroup?(account: Account, group: FeedGroup): Promise<void>;
  renameFeed?(account: Account, feed: Feed): Promise<void>;
  moveFeed?(account: Account, originGroupId: string, feed: Feed): Promise<void>;
  deleteGroup?(account: Account, group: FeedGroup): Promise<void>;
  validCredentials(account: Account): Promise<boolean>;
  clearAuthorization(): void;
}

export function emptySyncResult(): SyncResult {
  return { succeeded: 0, failed: 0, newArticles: 0 };
}
