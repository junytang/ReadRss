import { Account, AccountType, dbId, remoteId } from '../account/AccountModels';
import { accountRepository } from '../account/AccountRepository';
import { database, ArticleState } from '../data/Database';
import { settingsStore } from '../data/SettingsStore';
import { Article, Feed, FeedGroup } from '../model/Models';
import { ARTICLE_SUMMARY_MAX_CHARS } from '../common/Constants';
import {
  beginSync, notifySyncBatch, notifyContentReady, UiReadySignal,
} from './SyncProgress';
import { forEachLimited, SYNC_CONCURRENCY, UI_WINDOW_SIZE } from './SyncRuntime';
import {
  FeverApi, FeverFeed, FeverGroupMapping, FeverItem, FeverStatus, ItemsBody,
  FeedsBody, GroupsBody, FaviconsBody,
} from './FeverApi';
import { FeedSyncService, FeedNotify, SyncResult, addFeedNotify , unreadNotifyCount } from './SyncService';
import { Logger } from '../common/Logger';
import { backgroundSyncAborted } from './BackgroundSyncSession';
import { pendingStatusRegistry } from './PendingStatusRegistry';
import { md5Hex } from '../common/Md5';
import { gReaderPublishedAt } from './EntryPublishedTime';
import { normalizeFeedText } from '../model/FeedDisplay';
import {
  shouldKeepFeverFirstSyncItem, FEVER_FRESH_MAX_PAGES,
} from './FeverFirstSync';
import { reconcileRemoteStates, LocalRowState } from './RemoteStateResolver';
import { HtmlText } from './HtmlText';
import { ParsedFeed, RssParser } from './RssParser';
import {
  normalizeFeedUrl, fetchFeedResponse, FeedFetchResult, resolveTitle, resolveGroupId,
} from './SubscribeSupport';
import { discoverFeed, DiscoveredFeed } from './FeedDiscovery';

const MAX_TIMESTAMP: number = 9223372036854775; // Date(Long.MAX_VALUE).time / 1000

/** Port of FeverRssService.kt. */
export class FeverSyncService implements FeedSyncService {
  readonly canImportSubscription: boolean = false;
  // The Fever protocol has no subscribe endpoint, but a user-initiated
  // subscribe still works locally (direct fetch + parse + insert, like the
  // local protocol). Articles arrive from the initial parse only; the
  // server-side id streams never cover locally-added feeds.
  readonly canAddSubscription: boolean = true;
  readonly canMoveSubscription: boolean = false;
  readonly canDeleteSubscription: boolean = false;
  readonly canUpdateSubscription: boolean = false;

  // Last unread/saved CSV signatures per account. The server sets remain
  // authoritative and are still requested every sync; this only skips the
  // local Set-building and full-table rewrite when nothing changed. Process
  // local on purpose: a restart causes one extra harmless rewrite.
  private stateSignatures: Map<string, string> = new Map<string, string>();

  /** Drop the cached signature when an account is removed so a re-created
   *  account with the same id cannot skip its first state rewrite. */
  clearAccount(accountId: string): void {
    this.stateSignatures.delete(accountId);
  }

  private api(account: Account): FeverApi {
    const credentials = accountRepository.credentials(account);
    return new FeverApi(credentials.serverUrl, credentials.username, credentials.password);
  }

  async validCredentials(account: Account): Promise<boolean> {
    return this.api(account).validCredentials();
  }

  clearAuthorization(): void {
    // No shared token cache in this port.
  }

  /** Local-only subscribe: the Fever protocol cannot push a feed to the
   *  server, so fetch the URL directly, parse it and insert the feed plus its
   *  current articles (same flow as the local protocol). */
  private parser: RssParser = new RssParser();

  /** Thin seam over the shared fetch so tests can stub the network. */
  private fetch(url: string): Promise<FeedFetchResult> {
    return fetchFeedResponse(url, {
      allowPrivateHost: settingsStore.get().allowPrivateFeedHosts,
      timeoutMs: 10000,
    });
  }

  async subscribe(account: Account, rawUrl: string, title?: string, groupId?: string): Promise<Feed> {
    const url: string = normalizeFeedUrl(rawUrl);
    const existing: Feed | undefined = await database.getFeedByUrl(account.id, url);
    if (existing) {
      return existing;
    }
    // Same discovery path as the local protocol: accept a site home page and
    // resolve the advertised RSS/Atom/JSON feed URL.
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
      sourceTitle: parsed.title,
    };
    await database.upsertFeed(feed, account.id);
    for (const article of parsed.articles) {
      article.feedTitle = feed.title;
    }
    await database.insertArticles(parsed.articles, account.id, true);
    try {
      await database.updateFeedFetchSuccess(feedId, discovered.etag, discovered.lastModified,
        md5Hex(discovered.text), Date.now());
    } catch (error) {
      Logger.warn(`Persist subscribe checkpoint failed: ${(error as Error).message}`);
    }
    return feed;
  }

  async sync(account: Account): Promise<SyncResult> {
    if (account.type !== AccountType.FEVER) {
      throw new Error('account type is invalid');
    }
    const preTime: number = Date.now();
    const api: FeverApi = this.api(account);
    const result: SyncResult = { succeeded: 0, failed: 0, newArticles: 0, unreadArticles: 0 };
    beginSync();
    const uiReady: UiReadySignal = new UiReadySignal(preTime);

    try {
      // First-screen fast path: commit one small window with cached feed titles
      // BEFORE group/feed/icon metadata, so the list appears immediately.
      // - Fresh: newest items, restricted to unread/starred when the ID
      //   endpoints exist (like GReader).
      // - Incremental: items after the cursor, inserted with INSERT OR IGNORE
      //   so cached full text and local marks survive. fastIds makes the main
      //   loop (which restarts from the same cursor) skip these rows.
      let newArticles: number = 0;
      const fastIds: Set<string> = new Set<string>();
      // Handed from the first-screen window to the main loop's first iteration.
      let firstBodyCache: ItemsBody | undefined = undefined;
      const freshSync: boolean = !account.lastArticleId || account.lastArticleId.length === 0;
      // Fresh installs store bodies only for unread/starred articles, like GReader.
      // `undefined` means the server has no ID endpoint: fall back to importing
      // everything so nothing is silently lost on older Fever servers.
      let freshUnreadIds: Set<string> = new Set<string>();
      let freshStarredIds: Set<string> = new Set<string>();
      let limitFresh: boolean = false;
      // Raw CSV arrays from the probe, reused by the reconciliation below so a
      // fresh install does not request unread_item_ids/saved_item_ids twice.
      let freshUnreadRaw: string[] | undefined = undefined;
      let freshSavedRaw: string[] | undefined = undefined;
      if (freshSync) {
        try {
          const unread: string[] | undefined = await api.getUnreadIds();
          if (unread !== undefined) {
            freshUnreadRaw = unread;
            freshUnreadIds = new Set<string>(unread);
            freshSavedRaw = await api.getSavedIds();
            freshStarredIds = new Set<string>(freshSavedRaw);
            limitFresh = true;
          }
        } catch (error) {
          Logger.warn(`Fever state ids unavailable, importing full history: ${(error as Error).message}`);
        }
      }
      {
        const cachedFeeds: Feed[] = await database.listFeeds(account.id);
        const firstTitles: Map<string, string> = new Map<string, string>();
        for (const feed of cachedFeeds) {
          firstTitles.set(feed.id, feed.title);
        }
        const firstSince: string = freshSync ? '' : remoteId(account.lastArticleId ?? '');
        const firstBody: ItemsBody = await api.getItemsSince(firstSince);
        // The main loop restarts from the same cursor, so its first request
        // would repeat this one exactly; hand the body over instead (one saved
        // round trip per sync — on a fresh install the first page is 50 items).
        firstBodyCache = firstBody;
        const firstItems: FeverItem[] = (firstBody.items ?? []).slice(0, UI_WINDOW_SIZE);
        const keep: ((id: string) => boolean) | undefined = limitFresh
          ? (id: string): boolean =>
            shouldKeepFeverFirstSyncItem(id, freshUnreadIds, freshStarredIds)
          : undefined;
        const firstArticles: Article[] = this.articlesFromItems(
          firstItems, account, firstTitles, preTime, keep
        );
        for (const article of firstArticles) {
          fastIds.add(remoteId(article.id));
        }
        const firstUnreadBefore: number = await database.countUnread(account.id);
        newArticles += await this.commitFirstWindow(firstArticles, account);
        result.unreadArticles += Math.max(0, (await database.countUnread(account.id)) - firstUnreadBefore);
        // Nothing new still means the UI is ready — don't wait for full sync.
        uiReady.fire();
        Logger.info(`Fever first-screen window (${freshSync ? 'fresh' : 'incremental'}): ${firstArticles.length} articles`);
      }

      const meta: [GroupsBody, FeedsBody, FaviconsBody] = await Promise.all([
        api.getGroups(), api.getFeeds(), api.getFavicons(),
      ]);
      const groupsBody = meta[0];
      const feedsBody = meta[1];
      const faviconsBody = meta[2];

      const mappings: FeverGroupMapping[] = [];
      if (groupsBody.feeds_groups) {
        mappings.push(...groupsBody.feeds_groups);
      }
      if (feedsBody.feeds_groups) {
        mappings.push(...feedsBody.feeds_groups);
      }
      const feedToGroup: Map<number, number> = new Map<number, number>();
      for (const mapping of mappings) {
        for (const rawId of (mapping.feed_ids ?? '').split(',')) {
          // Android does not trim CSV entries.
          const id: number = Number.parseInt(rawId, 10);
          if (!Number.isNaN(id)) {
            feedToGroup.set(id, mapping.group_id);
          }
        }
      }

      const keepGroupIds: string[] = [];
      const groupsToUpsert: FeedGroup[] = [];
      const remoteGroups = groupsBody.groups ?? [];
      for (let i = 0; i < remoteGroups.length; i++) {
        const group = remoteGroups[i];
        if (group.id === undefined || group.id === null) {
          throw new Error('Fever group missing id');
        }
        const groupId: string = dbId(account.id, group.id.toString());
        const item: FeedGroup = {
          id: groupId,
          name: group.title ?? 'Empty',
          sortOrder: i,
        };
        groupsToUpsert.push(item);
        keepGroupIds.push(groupId);
      }
      await database.upsertGroups(groupsToUpsert, account.id);

      // Fever JSON may encode ids as numbers or strings; use string keys so
      // favicon_id lookups never miss because of a type mismatch.
      const iconMap: Map<string, string> = new Map<string, string>();
      for (const icon of faviconsBody.favicons ?? []) {
        if (icon.data !== undefined && icon.data !== null) {
          iconMap.set(String(icon.id), icon.data);
        }
      }
      const feedTitles: Map<string, string> = new Map<string, string>();
      // Read current rows once so an unchanged feed (including its favicon) is
      // not rewritten. INSERT OR REPLACE is destructive and would overwrite
      // locally-held feed flags; Android's FeedDao.insertOrUpdate also skips
      // writes when the row is unchanged.
      const existingFeeds: Map<string, Feed> = new Map<string, Feed>();
      for (const feed of await database.listFeeds(account.id)) {
        existingFeeds.set(feed.id, feed);
      }

      const remoteFeeds: FeverFeed[] = feedsBody.feeds ?? [];
      const feedsToUpsert: Feed[] = [];
      for (let i = 0; i < remoteFeeds.length; i++) {
        const feed: FeverFeed = remoteFeeds[i];
        if (feed.id === undefined || feed.id === null || !feed.url) {
          throw new Error('Fever feed missing required field');
        }
        const remoteGroup: number | undefined = feedToGroup.get(feed.id);
        if (remoteGroup === undefined) {
          throw new Error(`Missing Fever group mapping for feed ${feed.id}`);
        }
        const groupId: string = dbId(account.id, remoteGroup.toString());
        const title: string = normalizeFeedText(FeverApi.decodeHtml(feed.title)) || 'Empty';
        const favicon: string = feed.favicon_id !== undefined && feed.favicon_id !== null
          ? iconMap.get(String(feed.favicon_id)) ?? ''
          : '';
        const local: Feed = {
          id: dbId(account.id, feed.id.toString()),
          title: title,
          url: normalizeFeedText(feed.url),
          groupId: groupId,
          iconUrl: favicon,
          sortOrder: i,
          unreadCount: 0,
          starredCount: 0,
        };
        const old: Feed | undefined = existingFeeds.get(local.id);
        if (!old || old.title !== local.title || old.url !== local.url
          || old.groupId !== local.groupId || old.iconUrl !== local.iconUrl
          || old.sortOrder !== local.sortOrder) {
          feedsToUpsert.push(local);
        }
        feedTitles.set(local.id, local.title);
      }
      await database.upsertFeeds(feedsToUpsert, account.id);

      // lastArticleId is persisted in dbId form (account$id), but Fever's
      // since_id is a numeric remote id — strip the prefix like Android does.
      let lastSeenId: string = remoteId(account.lastArticleId ?? '');
      const batchSize: number = settingsStore.get().fetchBatchSize;
      // One notification per feed for the whole sync (Android behaviour), instead
      // of re-notifying and re-reading the feed table on every batch.
      const notifyByFeed: Map<string, FeedNotify> = new Map<string, FeedNotify>();
      const foundFresh: Set<string> = new Set<string>(fastIds);
      let freshPages: number = 0;
      for (;;) {
        if (backgroundSyncAborted()) {
          return result;
        }
        // First iteration reuses the first-screen window's body (same cursor);
        // after that the loop pages normally.
        const body: ItemsBody = firstBodyCache !== undefined
          ? firstBodyCache
          : await api.getItemsSince(lastSeenId);
        firstBodyCache = undefined;
        const items: FeverItem[] = body.items ?? [];
        freshPages++;
        const articles: Article[] = [];
        for (const item of items) {
          const id: string = String(item.id ?? '');
          if (fastIds.has(id)) {
            continue; // already committed by the first-screen fast path
          }
          // INSERT OR REPLACE must not clobber a locally pending mark.
          if (pendingStatusRegistry.has(dbId(account.id, id))) {
            continue;
          }
          if (limitFresh) {
            if (!shouldKeepFeverFirstSyncItem(id, freshUnreadIds, freshStarredIds)) {
              continue;
            }
            foundFresh.add(id);
          }
          if (item.id === undefined || item.id === null || item.feed_id === undefined || item.feed_id === null) {
            throw new Error('Fever item missing required field');
          }
          const feedKey: string = dbId(account.id, item.feed_id.toString());
          const published: number = gReaderPublishedAt(item.created_on_time, preTime);
          const html: string = item.html ?? '';
          articles.push({
            id: dbId(account.id, id),
            feedId: feedKey,
            feedTitle: normalizeFeedText(feedTitles.get(feedKey) ?? ''),
            title: FeverApi.decodeHtml(item.title) || 'Empty',
            author: item.author ?? '',
            link: item.url ?? '',
            summary: HtmlText.plainTextWithBreaks(html).substring(0, ARTICLE_SUMMARY_MAX_CHARS),
            content: html,
            imageUrl: HtmlText.firstImage(html),
            publishedAt: published,
            isRead: (item.is_read ?? 0) > 0,
            isStarred: (item.is_saved ?? 0) > 0,
            fullContent: '',
          });
        }
        // Insert in configured batches and notify the UI after each one so
        // unread counts update while the rest of the sync continues in background.
        for (let start: number = 0; start < articles.length; start += batchSize) {
          const chunk: Article[] = articles.slice(start, start + batchSize);
          newArticles += await database.insertArticles(chunk, account.id);
          notifySyncBatch();
          // First committed batch fills the visible window + buffer; the rest
          // of the pages continue silently with only badge refreshes.
          uiReady.fire();
          for (const article of chunk) {
            addFeedNotify(notifyByFeed, article);
          }
        }
        if (items.length === 0) {
          break;
        }
        lastSeenId = String(items[items.length - 1].id);
        if (items.length < 50) {
          break;
        }
        if (limitFresh) {
          // Stop once every unread/starred id has been observed, or after a
          // bounded page budget — never import the whole history on first install.
          if (foundFresh.size >= freshUnreadIds.size + freshStarredIds.size) {
            break;
          }
          if (freshPages >= FEVER_FRESH_MAX_PAGES) {
            Logger.warn('Fever fresh sync reached page budget; remaining history is on demand');
            break;
          }
        }
      }
      result.newArticles = newArticles;
      result.unreadArticles += unreadNotifyCount(notifyByFeed);
      // Content is committed; stop the spinner before the slower state reconciliation.
      notifyContentReady();

      // State CSVs: on a fresh install the probe at sync start already fetched
      // both and our sync never changes server state, so reuse them instead of
      // a second pair of requests. Incremental syncs still fetch fresh — other
      // clients may have changed state since our last sync. Only the local
      // Set-building and the reconciliation are skipped when the signature is
      // unchanged; newly inserted articles force one pass regardless.
      let unread: string[] | undefined;
      let savedRaw: string[];
      if (limitFresh && freshUnreadRaw !== undefined && freshSavedRaw !== undefined) {
        unread = freshUnreadRaw;
        savedRaw = freshSavedRaw;
      } else {
        // Independent ID lists — fetch concurrently (still under SYNC_CONCURRENCY).
        const stateIds: [string[] | undefined, string[]] = await Promise.all([
          api.getUnreadIds(), api.getSavedIds(),
        ]);
        unread = stateIds[0];
        savedRaw = stateIds[1];
      }
      // Hash the CSVs: joining 50k ids would build a ~1 MB string twice per
      // sync just to compare it with the previous one.
      const unreadSig: string = unread === undefined ? '__undef__' : unread.join(',');
      const signature: string = md5Hex(unreadSig + '||' + savedRaw.join(','));
      if (this.stateSignatures.get(account.id) !== signature || result.newArticles > 0) {
        const unreadSet: Set<string> = unread === undefined ? new Set<string>() : new Set<string>(unread);
        const saved: Set<string> = new Set<string>(savedRaw);
        // Differential reconciliation (GReader parity): scan local states once
        // and push only rows whose read/star state actually differs. The old
        // absolute loop rewrote every local row on every signature change.
        const localStates: ArticleState[] = await database.listArticleStates(account.id);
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
        // unread === undefined means the server has no unread-id endpoint:
        // without an authoritative set the read direction is skipped entirely
        // (the GReader truncated-stream rule) instead of marking the whole
        // account unread. The star direction always has its CSV.
        const diff = reconcileRemoteStates(
          rows, unreadSet, saved, pending, unread !== undefined, true
        );
        await database.applyStateGroups(
          diff.toRead, diff.toUnread, diff.toStar, diff.toUnstar
        );
        this.stateSignatures.set(account.id, signature);
      }

      // Android keeps feeds that have a group mapping, not merely feeds present in /feeds.
      const mappedIds: Set<number> = new Set<number>();
      feedToGroup.forEach((value: number, key: number) => {
        mappedIds.add(key);
      });
      for (const feed of await database.listFeeds(account.id)) {
        const remoteFeedId: number = Number.parseInt(remoteId(feed.id), 10);
        if (!mappedIds.has(remoteFeedId)) {
          await database.deleteFeedPreservingStarred(feed.id);
        }
      }
      await database.deleteGroupsExcept(account.id, keepGroupIds);

      // Cursor-only update avoids REPLACE-ing concurrent account edits.
      await database.updateAccountSyncState(
        account.id, preTime, lastSeenId.length > 0 ? dbId(account.id, lastSeenId) : null
      );
      result.succeeded = 1;
      // Fallback when no new item was committed.
      uiReady.fire();
    } catch (error) {
      Logger.error(`Fever sync failed: ${(error as Error).message}`);
      result.failed = 1;
      throw error as Error;
    }
    return result;
  }

  async markRead(
    account: Account, articleIds: string[], read: boolean,
    before: number = MAX_TIMESTAMP
  ): Promise<string[]> {
    const api: FeverApi = this.api(account);
    const status: FeverStatus = read ? FeverStatus.READ : FeverStatus.UNREAD;
    if (articleIds.length === 0) {
      // DEAD BRANCH: every caller (RssRepository's markAllRead id fallback)
      // filters empty id lists before calling, so this is unreachable today.
      // Kept for interface robustness; `before` is converted to the seconds
      // api.markFeed expects (see markAllRead's beforeSec for the pattern).
      const beforeSec: number = Math.floor(before / 1000);
      for (const feed of await database.listFeeds(account.id)) {
        // Android marks each local feed via markFeed, then updates locally.
        await database.setStatesByFeed(account.id, feed.id, read);
        await api.markFeed(status, remoteId(feed.id), beforeSec);
      }
      await database.setAllRead(account.id, read);
      return [];
    }
    // One batched UPDATE instead of one write per id. The per-item POST is kept:
    // Fever's documented API only accepts a single item id.
    await database.setStates(articleIds, read, undefined);
    const done: string[] = [];
    // Fever has no bulk mark-by-ids endpoint: one POST per item is required.
    // Run them with the shared concurrency cap instead of fully sequentially,
    // so a "mark all read" of hundreds of articles does not stall for minutes.
    await forEachLimited(articleIds, async (id: string): Promise<void> => {
      // Report only ids whose per-item POST succeeded. A failed item stays in
      // the batcher's pending set for a bounded retry; one failure must not
      // abort the remaining items or be mistaken for overall success.
      try {
        await api.markItem(status, remoteId(id));
        done.push(id);
      } catch (error) {
        Logger.error(`Fever markItem failed: ${(error as Error).message} id=${id}`);
      }
    }, SYNC_CONCURRENCY);
    return done;
  }

  async markAllRead(
    account: Account, feedId: string, groupId: string, read: boolean, before?: number
  ): Promise<void> {
    const api: FeverApi = this.api(account);
    const status: FeverStatus = read ? FeverStatus.READ : FeverStatus.UNREAD;
    const beforeSec: number = Math.floor((before ?? MAX_TIMESTAMP) / 1000);
    if (groupId.length > 0) {
      await database.setStatesByGroup(account.id, groupId, read, before);
      await api.markGroup(status, remoteId(groupId), beforeSec);
      return;
    }
    if (feedId.length > 0) {
      await database.setStatesByFeed(account.id, feedId, read, before);
      // FeverApi.markFeed expects SECONDS, while `before` from the UI is ms.
      await api.markFeed(status, remoteId(feedId), beforeSec);
      return;
    }
    // Whole account: one markFeed request per feed, not one per article.
    for (const feed of await database.listFeeds(account.id)) {
      await database.setStatesByFeed(account.id, feed.id, read, before);
      await api.markFeed(status, remoteId(feed.id), beforeSec);
    }
    await database.setAllRead(account.id, read, before);
  }

  // DEAD CODE (interface parity, see SyncService NOTE): no live caller — the
  // UI marks groups through markAllRead's bulk path. `before` arrives in ms
  // and is converted to the seconds api.markGroup expects.
  async markReadGroup(account: Account, groupId: string, read: boolean, before: number = MAX_TIMESTAMP): Promise<void> {
    const api: FeverApi = this.api(account);
    await api.markGroup(read ? FeverStatus.READ : FeverStatus.UNREAD, remoteId(groupId), Math.floor(before / 1000));
  }

  // DEAD CODE (interface parity, see SyncService NOTE): no live caller for
  // Fever — the UI marks feeds through markAllRead's bulk path. `before`
  // arrives in ms and is converted to the seconds api.markFeed expects.
  async markReadFeed(account: Account, feedId: string, read: boolean, before: number = MAX_TIMESTAMP): Promise<void> {
    const api: FeverApi = this.api(account);
    await database.setStatesByFeed(account.id, feedId, read);
    await api.markFeed(read ? FeverStatus.READ : FeverStatus.UNREAD, remoteId(feedId), Math.floor(before / 1000));
  }

  async markStarred(account: Account, article: Article, starred: boolean): Promise<void> {
    await this.markStarredBatch(account, [article.id], starred);
  }

  async markStarredBatch(account: Account, articleIds: string[], starred: boolean): Promise<string[]> {
    if (articleIds.length === 0) {
      return [];
    }
    // One batched DB UPDATE. Fever's API only accepts a single item id per call,
    // so the network requests stay per-item (unavoidable), but return only the
    // ids whose POST succeeded so the store can retry the rest.
    await database.setStates(articleIds, undefined, starred);
    const api: FeverApi = this.api(account);
    const status: FeverStatus = starred ? FeverStatus.SAVED : FeverStatus.UNSAVED;
    const done: string[] = [];
    for (const id of articleIds) {
      try {
        await api.markItem(status, remoteId(id));
        done.push(id);
      } catch (error) {
        Logger.error(`Fever star failed: ${(error as Error).message} id=${id}`);
      }
    }
    return done;
  }

  async fetchContent(account: Account, article: Article): Promise<string> {
    const body = await this.api(account).getItemsWith([remoteId(article.id)]);
    for (const item of body.items ?? []) {
      if (String(item.id ?? '') === remoteId(article.id)) {
        return item.html ?? '';
      }
    }
    return '';
  }

  async deleteFeed(account: Account, feedId: string): Promise<void> {
    throw new Error('Unsupported');
  }

  /** Commit a first-screen window. Whether the account is a fresh install is
   *  derived here from lastArticleId, so an incremental account always uses
   *  INSERT OR IGNORE and cannot lose cached full text or optimistic marks. */
  private async commitFirstWindow(articles: Article[], account: Account): Promise<number> {
    if (articles.length === 0) {
      return 0;
    }
    const fresh: boolean = !account.lastArticleId || account.lastArticleId.length === 0;
    const inserted: number = await database.insertArticles(articles, account.id, !fresh);
    notifySyncBatch();
    return inserted;
  }

  /**
   * Pure projection of Fever items into list rows, shared by the first-screen
   * window (fresh and incremental). Extracted so it can be tested with fake
   * server items without touching the network or the database.
   */
  articlesFromItems(
    items: FeverItem[], account: Account, titles: Map<string, string>, now: number,
    keep?: (id: string) => boolean
  ): Article[] {
    const articles: Article[] = [];
    for (const item of items) {
      if (item.id === undefined || item.id === null
        || item.feed_id === undefined || item.feed_id === null) {
        continue;
      }
      const id: string = String(item.id);
      // INSERT OR REPLACE must not clobber a locally pending mark.
      if (pendingStatusRegistry.has(dbId(account.id, id))) {
        continue;
      }
      if (keep !== undefined && !keep(id)) {
        continue;
      }
      const feedKey: string = dbId(account.id, item.feed_id.toString());
      const html: string = item.html ?? '';
      articles.push({
        id: dbId(account.id, id),
        feedId: feedKey,
        feedTitle: normalizeFeedText(titles.get(feedKey) ?? ''),
        title: FeverApi.decodeHtml(item.title) || 'Empty',
        author: item.author ?? '',
        link: item.url ?? '',
        summary: HtmlText.plainTextWithBreaks(html).substring(0, ARTICLE_SUMMARY_MAX_CHARS),
        content: html,
        imageUrl: HtmlText.firstImage(html),
        publishedAt: gReaderPublishedAt(item.created_on_time, now),
        isRead: (item.is_read ?? 0) > 0,
        isStarred: (item.is_saved ?? 0) > 0,
        fullContent: '',
      });
    }
    return articles;
  }

  /** Batch body fetch for the prefetcher: one getItemsWith request per <=50
   *  ids instead of one per article. Returns article DB id -> body html;
   *  missing/failed ids are simply absent from the map. */
  async fetchContents(account: Account, ids: string[]): Promise<Map<string, string>> {
    const result: Map<string, string> = new Map<string, string>();
    if (ids.length === 0) {
      return result;
    }
    const api: FeverApi = this.api(account);
    const remoteIds: string[] = [];
    for (const id of ids) {
      remoteIds.push(remoteId(id));
    }
    // getItemsWith rejects >50 ids; page over them.
    for (let start: number = 0; start < remoteIds.length; start += 50) {
      const ids: string[] = remoteIds.slice(start, start + 50);
      let body: ItemsBody;
      try {
        body = await api.getItemsWith(ids);
      } catch (error) {
        // A failed page must not fail the whole backfill; the per-article
        // fallback in ensureArticleContent still covers these on open.
        Logger.warn(`Fever batch body fetch failed: ${(error as Error).message}`);
        continue;
      }
      for (const item of body.items ?? []) {
        const html: string = item.html ?? '';
        if (html.length > 0 && item.id !== undefined && item.id !== null) {
          result.set(dbId(account.id, String(item.id)), html);
        }
      }
    }
    return result;
  }
}
