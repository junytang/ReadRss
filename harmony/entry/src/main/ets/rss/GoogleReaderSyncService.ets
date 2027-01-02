import { t } from '../common/I18n';
import {
  Account,
  AccountType,
  categoryIdFromStreamId,
  categoryStreamId,
  dbId,
  feedIdFromStreamId,
  feedStreamId,
  isValidItemId,
  remoteId,
  shortItemId,
} from '../account/AccountModels';
import { accountRepository, DEFAULT_GROUP_SUFFIX } from '../account/AccountRepository';
import { database, ArticleState } from '../data/Database';
import { settingsStore } from '../data/SettingsStore';
import { Article, Feed, FeedGroup } from '../model/Models';
import { ARTICLE_SUMMARY_MAX_CHARS } from '../common/Constants';
import {
  beginSync, notifySyncBatch, notifyContentReady, UiReadySignal,
} from './SyncProgress';
import { forEachLimited, SYNC_CONCURRENCY, UI_WINDOW_SIZE, chunk } from './SyncRuntime';
import {
  ApiParams,
  GReaderOAuthOptions,
  GReaderSubscription,
  GoogleReaderApi,
  ItemIdsDto,
  ItemsContentsResult,
  QuickAddDto,
} from './GoogleReaderApi';
import { INOREADER_BASE_URL } from './InoreaderOAuth';
import { XmlParser } from './XmlParser';
import { FeedSyncService, FeedNotify, SyncResult, addFeedNotify , unreadNotifyCount } from './SyncService';
import { Logger } from '../common/Logger';
import { backgroundSyncAborted } from './BackgroundSyncSession';
import { pendingStatusRegistry } from './PendingStatusRegistry';
import {
  resolveRemoteItemState, reconcileRemoteStates, LocalRowState, selectContentFetchIds,
} from './RemoteStateResolver';
import { gReaderPublishedAt } from './EntryPublishedTime';
import { normalizeFeedText } from '../model/FeedDisplay';
import { HtmlText } from './HtmlText';
import { resolveTitle, resolveGroupId } from './SubscribeSupport';

const READING_LIST_STREAM: string = 'user/-/state/com.google/reading-list';
const READ_TAG: string = 'user/-/state/com.google/read';
const STARRED_TAG: string = 'user/-/state/com.google/starred';

/**
 * Read IDs are only used for local state reconciliation, never for content fetching.
 * Capping them avoids tens of thousands of requests on a first sync. This is a
 * deliberate deviation from Android, which fetches every read-id page.
 */
/** ID streams are paged with a large page size to minimise network round-trips;
 *  the configured fetchBatchSize only governs content fetch + insert batches. */
export const ID_PAGE_SIZE: string = '1000';
export const READ_ID_PAGES: number = 3;
/** Unread/starred ID streams are authoritative for state. Cap them at 20 pages
 *  (20k ids) to protect self-hosted servers; if a stream is truncated we skip
 *  that direction of state reconciliation rather than marking the tail read. */
export const STATE_ID_PAGES: number = 20;

interface ItemIdPage {
  ids: string[];
  truncated: boolean;
}
/** Bounded parallelism for content batches, shared with every other protocol. */

/** Adaptive split floor for content batches: a failing chunk at or below this
 *  size is reported through onDeadEnd instead of being split further. The
 *  first-screen window proves ~20-id requests work on servers that reject
 *  larger ones, so 10 leaves a safety margin below that. */
export const CONTENT_SPLIT_MIN: number = 10;

/** Worker-start stagger for the content-batch loop. With batchCount <=
 *  SYNC_CONCURRENCY every batch is claimed at t=0 and equal-size requests
 *  finish in lockstep, so all inserts commit within a few hundred ms; the
 *  per-batch reload then always reads past the whole cluster and the unread
 *  count jumps 20 -> 300 instead of stepping 20 -> 120 -> 220 -> 300. Delaying
 *  worker entry by this much separates the commits; later queue claims stay
 *  immediate, so a large sync loses at most (SYNC_CONCURRENCY-1) periods. */
export const CONTENT_START_STAGGER_MS: number = 800;

/** Fetch one content batch, halving it on failure down to CONTENT_SPLIT_MIN.
 *  A whole-batch failure usually means the server rejects the REQUEST SIZE
 *  (an `i`-param cap, a response/body limit, or a read timeout on a multi-MB
 *  response), not every item in it: one user's GReader server failed every
 *  fetchBatchSize(100)-id batch while the 20-id first-screen window
 *  succeeded, so each pull landed only 20 articles and reported the rest as
 *  failed sources. Splitting keeps the sync moving; only a MIN-size chunk
 *  that still fails is counted (isolating a genuinely bad item to one
 *  chunk). Never throws — dead ends return an empty result. */
export async function fetchItemsContentsResilient(
  batch: string[],
  fetch: (ids: string[]) => Promise<ItemsContentsResult>,
  onDeadEnd: () => void
): Promise<ItemsContentsResult> {
  let contents: ItemsContentsResult;
  try {
    contents = await fetch(batch);
  } catch (error) {
    if (batch.length <= CONTENT_SPLIT_MIN) {
      Logger.warn(`GReader contents chunk failed (${batch.length} ids): ${(error as Error).message}`);
      onDeadEnd();
      return { items: [], updated: undefined };
    }
    const mid: number = Math.floor(batch.length / 2);
    const left: ItemsContentsResult =
      await fetchItemsContentsResilient(batch.slice(0, mid), fetch, onDeadEnd);
    const right: ItemsContentsResult =
      await fetchItemsContentsResilient(batch.slice(mid), fetch, onDeadEnd);
    return {
      items: left.items.concat(right.items),
      updated: left.updated !== undefined ? left.updated : right.updated,
    };
  }
  return contents;
}

/** Port of GoogleReaderRssService.kt (also handles FreshRSS). */
export class GoogleReaderSyncService implements FeedSyncService {
  readonly canImportSubscription: boolean = false;
  readonly canAddSubscription: boolean = true;
  readonly canMoveSubscription: boolean = true;
  readonly canDeleteSubscription: boolean = true;
  readonly canUpdateSubscription: boolean = true;
  private lastCredentialError: string = '';

  private api(account: Account): GoogleReaderApi {
    const credentials = accountRepository.credentials(account);
    if (account.type === AccountType.INOREADER) {
      // Inoreader is GReader-protocol compatible but authenticates with OAuth
      // 2.0 Bearer tokens; the refresh token lives in the credential vault.
      const oauth: GReaderOAuthOptions = {
        clientId: credentials.oauthClientId ?? '',
        clientSecret: credentials.oauthClientSecret ?? '',
        refreshToken: credentials.oauthRefreshToken ?? '',
        onRefreshToken: (token: string): void => {
          accountRepository.updateOAuthRefreshToken(account, token)
            .catch((error: Error): void => {
              Logger.warn(`Inoreader refresh token persist failed: ${error.message}`);
            });
        },
      };
      return new GoogleReaderApi(
        INOREADER_BASE_URL, credentials.username, '', oauth
      );
    }
    return new GoogleReaderApi(credentials.serverUrl, credentials.username, credentials.password);
  }

  /** Last credential-check failure, surfaced by the account editor instead of
   *  guessing "wrong password" for every error. */
  lastError(): string {
    return this.lastCredentialError;
  }

  async validCredentials(account: Account): Promise<boolean> {
    const api: GoogleReaderApi = this.api(account);
    // Do not overwrite the user-entered display name with the remote username:
    // the header should show the chosen name, falling back to username only
    // when no name was provided.
    const valid: boolean = await api.validCredentials();
    this.lastCredentialError = valid ? '' : api.lastError();
    return valid;
  }

  /** Bulk mark-all-as-read cutoff in the server's expected unit.
   *  Google Reader `ts` is in microseconds per the FreshRSS implementation
   *  (entry ids are seconds + 6-digit microseconds, compared as id <= ts);
   *  passing seconds made day-limited "mark all read" mark nothing server-side.
   *  Google Reader keeps the existing seconds conversion for compatibility. */
  private bulkCutoff(account: Account, before?: number): number | undefined {
    if (before === undefined) {
      return undefined;
    }
    return account.type === AccountType.FRESH_RSS
      ? Math.floor(before * 1000)
      : Math.floor(before / 1000);
  }

  clearAuthorization(): void {
    // Each sync creates a fresh API instance in this port.
  }

  /** Import an OPML document into the server account (FreshRSS / GReader). */
  async importOpml(account: Account, opmlXml: string): Promise<void> {
    const api: GoogleReaderApi = this.api(account);
    await api.importOpml(opmlXml);
  }

  async subscribe(account: Account, rawUrl: string, title?: string, groupId?: string): Promise<Feed> {
    const api: GoogleReaderApi = this.api(account);
    const added: QuickAddDto = await api.quickAdd(rawUrl);
    if (!added.streamId) {
      throw new Error(t('feed_unable_to_subscribe'));
    }
    const id: string = feedIdFromStreamId(added.streamId);
    const discoveredTitle: string = added.streamName && added.streamName.trim().length > 0
      ? added.streamName
      : id;
    const finalTitle: string = resolveTitle(title, discoveredTitle);
    const finalGroupId: string = resolveGroupId(
      groupId, dbId(account.id, DEFAULT_GROUP_SUFFIX)
    );
    const feed: Feed = {
      id: dbId(account.id, id),
      title: finalTitle,
      url: rawUrl,
      groupId: finalGroupId,
      iconUrl: '',
      sortOrder: Date.now(),
      unreadCount: 0,
      starredCount: 0,
    };
    await api.subscriptionEdit('edit', added.streamId, categoryStreamId(remoteId(finalGroupId)), '', finalTitle);
    await database.upsertFeed(feed, account.id);
    return feed;
  }

  async addGroup(account: Account, newGroupName: string, destFeed?: Feed): Promise<FeedGroup> {
    const api: GoogleReaderApi = this.api(account);
    // Plain name as the remote id — the same format sync uses when it stores
    // categories (categoryIdFromStreamId). Storing the full stream id here
    // made the follow-up moveFeed apply categoryStreamId twice, creating a
    // server category literally named "user/-/label/xxx".
    const groupId: string = dbId(account.id, newGroupName);
    const group: FeedGroup = { id: groupId, name: newGroupName, sortOrder: Date.now() };
    // GReader has no "create category" endpoint: creating a label is a
    // subscription/edit on the destination feed (Android parity). Without a
    // feed the request is skipped — the label materializes server-side on
    // first assignment anyway.
    if (destFeed) {
      await api.subscriptionEdit(
        'edit',
        feedStreamId(remoteId(destFeed.id)),
        categoryStreamId(newGroupName),
        '',
        ''
      );
    }
    await database.upsertGroup(group, account.id);
    return group;
  }

  async renameGroup(account: Account, group: FeedGroup): Promise<void> {
    const api: GoogleReaderApi = this.api(account);
    await api.renameTag(categoryStreamId(remoteId(group.id)), categoryStreamId(group.name));
    await database.upsertGroup(group, account.id);
  }

  async renameFeed(account: Account, feed: Feed): Promise<void> {
    const api: GoogleReaderApi = this.api(account);
    await api.subscriptionEdit('edit', feedStreamId(remoteId(feed.id)), '', '', feed.title);
    await database.upsertFeed(feed, account.id);
  }

  async moveFeed(account: Account, originGroupId: string, feed: Feed): Promise<void> {
    const api: GoogleReaderApi = this.api(account);
    await api.subscriptionEdit(
      'edit',
      feedStreamId(remoteId(feed.id)),
      categoryStreamId(remoteId(feed.groupId)),
      categoryStreamId(remoteId(originGroupId)),
      ''
    );
    await database.upsertFeed(feed, account.id);
  }

  async deleteGroup(account: Account, group: FeedGroup): Promise<void> {
    const api: GoogleReaderApi = this.api(account);
    for (const feed of await database.listFeeds(account.id)) {
      if (feed.groupId === group.id) {
        await this.deleteFeed(account, feed.id);
      }
    }
    await api.disableTag(categoryStreamId(remoteId(group.id)));
    // Keep every OTHER group; passing [group.id] would delete all groups but
    // the one just removed.
    const remaining: string[] = (await database.listGroups(account.id))
      .map((item: FeedGroup): string => item.id)
      .filter((id: string): boolean => id !== group.id);
    await database.deleteGroupsExcept(account.id, remaining);
  }

  // ------------------------------ ID stream helpers ------------------------

  private async allItemIds(
    api: GoogleReaderApi, base: ApiParams, maxPages: number = STATE_ID_PAGES
  ): Promise<ItemIdPage> {
    const ids: string[] = [];
    let continuation: string | undefined = undefined;
    let page: number = 0;
    for (;;) {
      if (page >= maxPages) {
        return { ids: ids, truncated: true };
      }
      page++;
      const params: ApiParams = {
        s: base.s, xt: base.xt, it: base.it, ot: base.ot, n: base.n, quickadd: base.quickadd,
      };
      if (continuation) {
        params.c = continuation;
      }
      // A partial ID set must never be treated as authoritative: reconciliation
      // marks articles read by absence from unreadSet. Fail the whole sync on a
      // page error so the user can retry instead of losing read/star states.
      const body: ItemIdsDto = await api.getItemIds(params);
      for (const ref of body.itemRefs ?? []) {
        if (ref.id) {
          ids.push(shortItemId(ref.id));
        }
      }
      continuation = body.continuation;
      if (!continuation) {
        break;
      }
    }
    return { ids: ids, truncated: false };
  }

  /** Kept as a thin wrapper so existing private-API tests can still exercise
   *  batching through the service; the implementation lives in SyncRuntime. */
  private async chunks<T>(items: T[], size: number): Promise<T[][]> {
    return chunk(items, size);
  }

  // --------------------------------- sync ---------------------------------

  async sync(account: Account): Promise<SyncResult> {
    const result: SyncResult = { succeeded: 0, failed: 0, newArticles: 0, unreadArticles: 0 };
    if (account.type !== AccountType.GOOGLE_READER && account.type !== AccountType.FRESH_RSS
      && account.type !== AccountType.INOREADER) {
      throw new Error('account type is invalid');
    }
    const api: GoogleReaderApi = this.api(account);
    const now: number = Date.now();
    let phaseTime: number = now;
    beginSync();
    const uiReady: UiReadySignal = new UiReadySignal(now);
    try {
      // Use cached tokens for sync and let 401 recovery re-authenticate; a
      // fresh ClientLogin on every refresh is unnecessary and can be throttled
      // by FreshRSS. Credential validity is checked when the account is added.
      await api.ensureAuthIfNeeded();

      // First-screen fast path: one unread ID page + one contents request,
      // committed before the full ID/metadata work so the list appears in ~1s.
      // Both fresh accounts and incremental refreshes use it. Incremental rows
      // are inserted with INSERT OR IGNORE so an existing full text or a local
      // pending mark is never overwritten; the main pass later reconciles state
      // from the authoritative ID sets and skips these already-stored ids.
      const firstUnreadBefore: number = await database.countUnread(account.id);
      result.newArticles += await this.runFirstScreenWindow(api, account, now, uiReady);
      result.unreadArticles += Math.max(0, (await database.countUnread(account.id)) - firstUnreadBefore);

      const isFreshRss: boolean = account.type === AccountType.FRESH_RSS;
      const batchSize: number = settingsStore.get().fetchBatchSize;
      // Incremental read-ID reconciliation uses `ot=<上次同步时间>` as a lower
      // bound; on a fresh account fall back to a 30-day window. This stream is
      // only used to mark local articles READ, so a partial set is safe.
      // Unread/starred ID streams stay COMPLETE (no `ot`): they are the
      // authoritative state sets, and a partial set would wrongly revert old
      // stars/unreads during reconciliation. Their `c` continuation cursors
      // already make paging stable even when new items arrive mid-sync.
      const lastSync: number = account.updateAt ?? 0;
      const sinceSec: number = Math.floor(
        (lastSync > 0 ? lastSync : now - 30 * 24 * 3600 * 1000) / 1000
      );
      const since: string = sinceSec.toString();
      const readParams: ApiParams = isFreshRss
        ? { s: READING_LIST_STREAM, it: READ_TAG, ot: since, n: ID_PAGE_SIZE }
        : { s: READ_TAG, ot: since, n: ID_PAGE_SIZE };
      const unreadParams: ApiParams = { s: READING_LIST_STREAM, xt: READ_TAG, n: ID_PAGE_SIZE };
      const starredParams: ApiParams = { s: STARRED_TAG, n: ID_PAGE_SIZE };

      // Content IDs: unread + starred (authoritative state sets) plus recently
      // read (ot=<上次同步时间>) so an article another client read after our last
      // sync still gets its body stored. Build sets directly: keeping both id
      // arrays and sets held two full copies of every id for the whole sync
      // (tens of MB on a large account). Set iteration order equals the original
      // array order, so downstream toFetch order and dedupe are unchanged.
      // The two authoritative ID streams are independent — fetch them
      // concurrently. On a first sync this was 3 sequential round-trips before
      // any article could be shown; now it costs one (bounded by
      // SYNC_CONCURRENCY = 3).
      // Subscriptions are independent of the ID streams: fetch them in the
      // same bounded parallel window instead of adding a sequential round trip.
      const idAndSubs: [ItemIdPage, ItemIdPage, GReaderSubscription[]] = await Promise.all([
        this.allItemIds(api, unreadParams, STATE_ID_PAGES),
        this.allItemIds(api, starredParams, STATE_ID_PAGES),
        api.getSubscriptionList(),
      ]);
      const idStreams: [ItemIdPage, ItemIdPage] = [idAndSubs[0], idAndSubs[1]];
      const subscriptions: GReaderSubscription[] = idAndSubs[2];
      const unreadSet: Set<string> = new Set<string>(idStreams[0].ids);
      const starredSet: Set<string> = new Set<string>(idStreams[1].ids);
      // A truncated authoritative stream must not be used to mark the tail
      // read/unstarred; skip that direction of reconciliation instead.
      const reconcileReadState: boolean = !idStreams[0].truncated;
      const reconcileStarState: boolean = !idStreams[1].truncated;
      // Recently-read IDs (ot=<上次同步时间>) are ONLY a fallback for placing
      // read state on items when the unread stream was truncated — bodies are
      // fetched for unread + starred only, and state otherwise comes from the
      // complete unreadSet. Fetch the ot stream lazily just for that case
      // instead of on every sync (it cost READ_ID_PAGES requests per sync).
      let recentReadSet: Set<string> = new Set<string>();
      if (!reconcileReadState) {
        const recentReadPage: ItemIdPage = await this.allItemIds(api, readParams, READ_ID_PAGES);
        recentReadSet = new Set<string>(recentReadPage.ids);
      }
      if (!reconcileReadState || !reconcileStarState) {
        Logger.warn('GReader ID stream truncated; skipping affected state reconciliation');
      }
      Logger.info(`GReader sync auth+ids: ${Date.now() - phaseTime}ms`);
      phaseTime = Date.now();

      const keepGroupIds: string[] = [];
      const keepFeedIds: string[] = [];
      const defaultGroupId: string = dbId(account.id, DEFAULT_GROUP_SUFFIX);
      const groupsByName: Map<string, FeedGroup> = new Map<string, FeedGroup>();
      const groups: FeedGroup[] = [];
      const feedsToUpsert: Feed[] = [];

      for (const subscription of subscriptions) {
        if (!subscription.id) {
          throw new Error('feed id is null');
        }
        const feedUrl: string | undefined = subscription.url ?? subscription.htmlUrl;
        if (!feedUrl) {
          throw new Error('feed url is null');
        }
        const category = subscription.categories && subscription.categories.length > 0
          ? subscription.categories[0]
          : undefined;
        const groupName: string = category
          ? String(category.label)
          : t('feed_default_group');
        const groupId: string = category && category.id
          ? dbId(account.id, categoryIdFromStreamId(category.id))
          : defaultGroupId;
        if (!groupsByName.has(groupId)) {
          const group: FeedGroup = { id: groupId, name: groupName, sortOrder: 0 };
          groupsByName.set(groupId, group);
          groups.push(group);
          keepGroupIds.push(groupId);
        }
        const feed: Feed = {
          id: dbId(account.id, feedIdFromStreamId(subscription.id)),
          title: normalizeFeedText(XmlParser.decode(subscription.title)),
          url: normalizeFeedText(feedUrl),
          groupId: groupId,
          iconUrl: subscription.iconUrl ?? '',
          sortOrder: keepFeedIds.length,
          unreadCount: 0,
          starredCount: 0,
        };
        feedsToUpsert.push(feed);
        keepFeedIds.push(feed.id);
      }
      groups.sort((a: FeedGroup, b: FeedGroup) => a.name.localeCompare(b.name));
      for (let i = 0; i < groups.length; i++) {
        groups[i].sortOrder = i;
      }
      await database.upsertGroups(groups, account.id);
      await database.upsertFeeds(feedsToUpsert, account.id);

      // One state scan replaces three full-table id queries (all / read /
      // starred) plus the per-id indexOf scans used to dedupe fetches.
      const localRemoteIds: Set<string> = new Set<string>();
      const toRead: string[] = [];
      const toUnread: string[] = [];
      const toStar: string[] = [];
      const toUnstar: string[] = [];
      {
        // Scope the full ArticleState[] so it becomes collectible before the
        // long content-fetch loop (previously it stayed alive to end of sync).
        const localStates: ArticleState[] = await database.listArticleStates(account.id);
        for (const state of localStates) {
          localRemoteIds.add(remoteId(state.id));
        }
        // unreadSet is COMPLETE (no ot), so it is authoritative in both
        // directions. FreshRSS's ot filters on crawl time, not read time, so a
        // read-ID stream cannot detect old articles read by another client.
        // Pending local marks are skipped by the resolver below: the server
        // view is stale and must not revert a just-changed state.
        const rows: LocalRowState[] = localStates.map((state: ArticleState): LocalRowState => ({
          localId: state.id,
          remoteId: remoteId(state.id),
          isRead: state.isRead,
          isStarred: state.isStarred,
        }));
        const pending: Set<string> = new Set<string>();
        for (const state of localStates) {
          if (pendingStatusRegistry.has(state.id)) {
            pending.add(state.id);
          }
        }
        const diff = reconcileRemoteStates(
          rows, unreadSet, starredSet, pending, reconcileReadState, reconcileStarState
        );
        toRead.push(...diff.toRead);
        toUnread.push(...diff.toUnread);
        toStar.push(...diff.toStar);
        toUnstar.push(...diff.toUnstar);
      }
      await database.applyStateGroups(toRead, toUnread, toStar, toUnstar);

      // Fetch bodies ONLY for unread + starred (authoritative state sets).
      // Including the `ot` read stream here made a fresh sync store up to 3000
      // already-read articles at once — 全部 jumped to thousands and the sync
      // took minutes while the unread second batch never appeared in time.
      // The read-id argument stays empty by design (see selectContentFetchIds).
      const toFetch: string[] = selectContentFetchIds(
        localRemoteIds, Array.from(unreadSet), Array.from(starredSet), []
      );
      // Collect notification candidates per feed and publish once at the end:
      // notifying inside the batch loop sent the same feed's notification again
      // for every batch, and re-read the whole feed list each time.
      const notifyByFeed: Map<string, FeedNotify> = new Map<string, FeedNotify>();
      // Build only batch indexes, not a full 2D copy of every id: each worker
      // slices its own batch and drops it after the insert. Lower peak memory
      // on a first sync with tens of thousands of ids.
      const batchCount: number = Math.ceil(toFetch.length / batchSize);
      const batchIndexes: number[] = [];
      for (let i: number = 0; i < batchCount; i++) {
        batchIndexes.push(i);
      }
      // Shared bounded runner: at most SYNC_CONCURRENCY requests in flight.
      // Inserts are serialized by Database.withTransaction, so only network
      // work overlaps. The UI becomes ready after the FIRST committed batch;
      // every remaining batch then updates badges silently.
      await forEachLimited(batchIndexes, async (index: number): Promise<void> => {
        if (backgroundSyncAborted()) {
          return;
        }
        const batch: string[] = toFetch.slice(index * batchSize, (index + 1) * batchSize);
        // Adaptive: a failing batch is halved and retried down to
        // CONTENT_SPLIT_MIN instead of being dropped whole (server request
        // size caps / read timeouts on large batches).
        const contents: ItemsContentsResult = await fetchItemsContentsResilient(
          batch,
          (ids: string[]): Promise<ItemsContentsResult> => api.getItemsContents(ids),
          (): void => { result.failed++; }
        );
        const articles: Article[] = [];
        for (const item of contents.items) {
          if (!isValidItemId(item.id)) {
            continue;
          }
          const streamId: string | undefined = item.origin?.streamId;
          if (!streamId) {
            Logger.error(`GReader item ${item.id} has no origin.streamId; skipping`);
            continue;
          }
          const id: string = shortItemId(item.id);
          const published: number = gReaderPublishedAt(item.published, now);
          // State comes ONLY from the authoritative unread/star ID sets,
          // never from item.categories (Android parity). Several GReader
          // servers omit the read tag in categories, so trusting it inserted
          // articles another client had read as unread: the first refresh
          // showed a stale count and only the next one converged. When a
          // stream was truncated its set is partial, so fall back to tags /
          // positively observed recent-read ids instead of absence.
          const state = resolveRemoteItemState(
            { id: id, categories: item.categories },
            reconcileReadState, reconcileStarState,
            unreadSet, starredSet, recentReadSet, READ_TAG, STARRED_TAG
          );
          articles.push({
            id: dbId(account.id, id),
            feedId: dbId(account.id, feedIdFromStreamId(streamId)),
            feedTitle: normalizeFeedText(XmlParser.decode(item.origin?.title)),
            title: XmlParser.decode(item.title),
            author: item.author ?? '',
            link: item.canonical?.[0]?.href ?? item.alternate?.[0]?.href ?? item.origin?.htmlUrl ?? '',
            summary: HtmlText.plainTextDecoded(item.summary?.content ?? '').substring(0, ARTICLE_SUMMARY_MAX_CHARS),
            content: item.summary?.content ?? '',
            imageUrl: HtmlText.firstImage(item.summary?.content ?? ''),
            publishedAt: published,
            isRead: state.isRead,
            isStarred: state.isStarred,
            fullContent: '',
          });
        }
        if (articles.length === 0) {
          return;
        }
        result.newArticles += await database.insertArticles(articles, account.id);
        notifySyncBatch();
        uiReady.fire();
        for (const article of articles) {
          addFeedNotify(notifyByFeed, article);
        }
      }, SYNC_CONCURRENCY, CONTENT_START_STAGGER_MS);
      Logger.info(`GReader sync meta+db+contents: ${Date.now() - phaseTime}ms`);
      phaseTime = Date.now();
      result.unreadArticles += unreadNotifyCount(notifyByFeed);

      // All readable content is committed. Stop the spinner now even if there
      // were no new articles (toFetch empty), before the slow reconciliation.
      notifyContentReady();

      // Read-state reconciliation now happens in the single state scan above
      // using the complete unread ID set; the ot-based read stream is only for
      // fetching bodies of articles another client read since our last sync.

      await database.deleteFeedsExcept(account.id, keepFeedIds);
      await database.deleteGroupsExcept(account.id, keepGroupIds);
      // Update only the sync cursor: a full REPLACE would overwrite any account
      // settings the user changed while this sync was running.
      await database.updateAccountSyncState(account.id, now, account.lastArticleId);
      Logger.info(`GReader sync reconcile+prune: ${Date.now() - phaseTime}ms; total: ${Date.now() - now}ms`);
      result.succeeded = 1;
      // Fallback when toFetch was empty: nothing was committed, so no batch
      // fired the signal. One-shot guard makes this a no-op otherwise.
      uiReady.fire();
    } catch (error) {
      Logger.error(`GReader sync failed: ${(error as Error).message}`);
      result.failed = 1;
      throw error as Error;
    }
    return result;
  }

  // ----------------------------- write operations --------------------------

  async markRead(
    account: Account, articleIds: string[], read: boolean, before?: number
  ): Promise<string[]> {
    if (articleIds.length === 0) {
      return [];
    }
    const api: GoogleReaderApi = this.api(account);
    const done: string[] = [];
    for (const batch of chunk(articleIds, 500)) {
      // One batched UPDATE for the whole chunk instead of one write per id.
      await database.setStates(batch, read, undefined);
      try {
        const remote: string[] = batch.map((id: string) => remoteId(id));
        if (read) {
          await api.editTag(remote, READ_TAG, undefined);
        } else {
          await api.editTag(remote, undefined, READ_TAG);
        }
        // Only report ids whose remote tag edit actually succeeded. Failed
        // batches are kept by ReadStatusBatcher for a bounded background retry
        // (mirrors Android's pendingSyncDiffs -= synced).
        for (const id of batch) {
          done.push(id);
        }
      } catch (error) {
        Logger.error(`GReader editTag read failed: ${(error as Error).message}`);
      }
    }
    return done;
  }

  async markAllRead(
    account: Account, feedId: string, groupId: string, read: boolean, before?: number
  ): Promise<void> {
    if (!read) {
      // No bulk "mark all unread" endpoint: fall back to explicit ids.
      const ids: string[] = await database.listArticleIds(account.id, 'read', feedId, groupId, before);
      await this.markRead(account, ids, false, before);
      return;
    }
    const streamId: string = feedId.length > 0
      ? feedStreamId(remoteId(feedId))
      : groupId.length > 0 ? categoryStreamId(remoteId(groupId)) : READING_LIST_STREAM;
    const since: number | undefined = this.bulkCutoff(account, before);
    await this.api(account).markAllAsRead(streamId, since);
    if (feedId.length > 0) {
      await database.setStatesByFeed(account.id, feedId, true, before);
    } else if (groupId.length > 0) {
      await database.setStatesByGroup(account.id, groupId, true, before);
    } else {
      await database.setAllRead(account.id, true, before);
    }
  }

  async markReadGroup(account: Account, groupId: string, read: boolean, before?: number): Promise<void> {
    const api: GoogleReaderApi = this.api(account);
    try {
      await api.markAllAsRead(categoryStreamId(remoteId(groupId)), this.bulkCutoff(account, before));
    } catch (error) {
      Logger.error(`GReader markGroup failed: ${(error as Error).message}`);
    }
  }

  async markReadFeed(account: Account, feedId: string, read: boolean, before?: number): Promise<void> {
    await database.setStatesByFeed(account.id, feedId, read);
    const api: GoogleReaderApi = this.api(account);
    try {
      await api.markAllAsRead(feedStreamId(remoteId(feedId)), this.bulkCutoff(account, before));
    } catch (error) {
      Logger.error(`GReader markFeed failed: ${(error as Error).message}`);
    }
  }

  async markStarred(account: Account, article: Article, starred: boolean): Promise<void> {
    await this.markStarredBatch(account, [article.id], starred);
  }

  async markStarredBatch(account: Account, articleIds: string[], starred: boolean): Promise<string[]> {
    if (articleIds.length === 0) {
      return [];
    }
    // Same 500-id ceiling as markRead: a single huge editTag body can be
    // rejected by the server and then retried unchanged several times. Only
    // ids whose batch succeeded are reported as confirmed.
    const api: GoogleReaderApi = this.api(account);
    const done: string[] = [];
    for (const batch of chunk(articleIds, 500)) {
      await database.setStates(batch, undefined, starred);
      const remote: string[] = batch.map((id: string): string => remoteId(id));
      try {
        if (starred) {
          await api.editTag(remote, STARRED_TAG, undefined);
        } else {
          await api.editTag(remote, undefined, STARRED_TAG);
        }
        done.push(...batch);
      } catch (error) {
        Logger.error(`GReader batch star failed: ${(error as Error).message}`);
      }
    }
    return done;
  }

  async fetchContent(account: Account, article: Article): Promise<string> {
    const api: GoogleReaderApi = this.api(account);
    const contents: ItemsContentsResult = await api.getItemsContents([remoteId(article.id)]);
    for (const item of contents.items) {
      if (isValidItemId(item.id) && shortItemId(item.id) === remoteId(article.id)) {
        return item.summary?.content ?? '';
      }
    }
    return '';
  }

  async deleteFeed(account: Account, feedId: string): Promise<void> {
    const api: GoogleReaderApi = this.api(account);
    await api.subscriptionEdit('unsubscribe', feedStreamId(remoteId(feedId)), '', '', '');
    await database.deleteFeedPreservingStarred(feedId);
  }

  // -------------------------------- helpers --------------------------------

  /** First-screen window shared by fresh and incremental sync. The account's
   *  updateAt decides IGNORE vs REPLACE here (not at the call site), so a test
   *  that passes an incremental account exercises the real branch. */
  private async runFirstScreenWindow(
    api: GoogleReaderApi, account: Account, now: number, uiReady: UiReadySignal
  ): Promise<number> {
    const incremental: boolean = account.updateAt !== 0;
    const firstParams: ApiParams = {
      s: READING_LIST_STREAM, xt: READ_TAG, n: String(UI_WINDOW_SIZE),
    };
    const firstIds: string[] = (await this.allItemIds(api, firstParams, 1)).ids;
    if (firstIds.length === 0) {
      return 0;
    }
    const contents: ItemsContentsResult = await api.getItemsContents(firstIds);
    const firstArticles: Article[] = this.articlesFromContents(contents, account, now);
    const inserted: number = await this.commitFirstWindow(firstArticles, account);
    // No new articles is still "UI ready": the existing list is readable.
    uiReady.fire();
    Logger.info(`GReader first-screen window (${incremental ? 'incremental' : 'fresh'}): ${firstArticles.length} articles`);
    return inserted;
  }

  /** Commit a first-screen window. Freshness is derived from updateAt here so
   *  an incremental account always uses INSERT OR IGNORE, never REPLACE. */
  private async commitFirstWindow(articles: Article[], account: Account): Promise<number> {
    if (articles.length === 0) {
      return 0;
    }
    const incremental: boolean = account.updateAt !== 0;
    const inserted: number = await database.insertArticles(articles, account.id, incremental);
    notifySyncBatch();
    return inserted;
  }

  /**
   * Pure projection of a contents response into list rows, shared by the
   * first-screen window (fresh and incremental). Extracted so it can be tested
   * with fake API data without touching the network or the database.
   */
  articlesFromContents(
    contents: ItemsContentsResult, account: Account, now: number
  ): Article[] {
    const articles: Article[] = [];
    for (const item of contents.items) {
      if (!isValidItemId(item.id)) {
        continue;
      }
      const streamId: string | undefined = item.origin?.streamId;
      if (!streamId) {
        continue;
      }
      const id: string = shortItemId(item.id);
      const localId: string = dbId(account.id, id);
      // INSERT OR REPLACE must not clobber a locally pending mark.
      if (pendingStatusRegistry.has(localId)) {
        continue;
      }
      const published: number = gReaderPublishedAt(item.published, now);
      const html: string = item.summary?.content ?? '';
      articles.push({
        id: localId,
        feedId: dbId(account.id, feedIdFromStreamId(streamId)),
        feedTitle: normalizeFeedText(XmlParser.decode(item.origin?.title)),
        title: XmlParser.decode(item.title),
        author: item.author ?? '',
        link: item.canonical?.[0]?.href ?? item.alternate?.[0]?.href ?? item.origin?.htmlUrl ?? '',
        summary: HtmlText.plainTextDecoded(html).substring(0, ARTICLE_SUMMARY_MAX_CHARS),
        content: html,
        imageUrl: HtmlText.firstImage(html),
        publishedAt: published,
        // The unread stream contains only unread items; star state is corrected
        // by the later authoritative reconciliation.
        isRead: false,
        isStarred: false,
        fullContent: '',
      });
    }
    return articles;
  }

  /** Batch body fetch for the prefetcher: one getItemsContents request per
   *  fetchBatchSize ids instead of one per article. Returns article DB id ->
   *  body html; missing/failed ids are simply absent from the map. */
  async fetchContents(account: Account, ids: string[]): Promise<Map<string, string>> {
    const api: GoogleReaderApi = this.api(account);
    const result: Map<string, string> = new Map<string, string>();
    if (ids.length === 0) {
      return result;
    }
    const batchSize: number = settingsStore.get().fetchBatchSize;
    const byRemoteId: Map<string, string> = new Map<string, string>();
    const remoteIds: string[] = [];
    for (const id of ids) {
      const remote: string = remoteId(id);
      byRemoteId.set(remote, id);
      remoteIds.push(remote);
    }
    for (const batch of chunk(remoteIds, batchSize)) {
      // Same adaptive split as the sync's content phase: the prefetch backfill
      // must not lose a whole batch to a server request-size limit either.
      const contents: ItemsContentsResult = await fetchItemsContentsResilient(
        batch,
        (ids: string[]): Promise<ItemsContentsResult> => api.getItemsContents(ids),
        (): void => { }
      );
      for (const item of contents.items) {
        if (!isValidItemId(item.id)) {
          continue;
        }
        const html: string = item.summary?.content ?? '';
        const localId: string | undefined = byRemoteId.get(shortItemId(item.id));
        if (localId !== undefined && html.length > 0) {
          result.set(localId, html);
        }
      }
    }
    return result;
  }
}
