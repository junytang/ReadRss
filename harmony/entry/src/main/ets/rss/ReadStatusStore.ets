import { common } from '@kit.AbilityKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { buffer } from '@kit.ArkTS';
import { StatusCommitter } from './StatusCommitter';
import { pendingStatusRegistry } from './PendingStatusRegistry';
import { StatusDiffs, ReadDiff, StarDiff, ReadIdPartition, StarIdPartition, PendingFilterIds } from './StatusDiffs';
import { Article } from '../model/Models';
import { Logger } from '../common/Logger';
import { bumpTick } from '../common/AppTicks';

/**
 * Local-first read/star status holder (ArkTS port of Android's DiffMapHolder).
 *
 * The pure state machine lives in StatusDiffs (unit-testable, no side effects).
 * This class adds the platform concerns: persistence, AppStorage ticks, debounced
 * batching, retry backoff and the actual DB/server commits.
 */
class ReadStatusStore {
  private static readonly DEBOUNCE_MS: number = 5000;
  private static readonly MAX_ATTEMPTS: number = 5;
  private static readonly RETRY_BASE_MS: number = 5000;
  private static readonly RETRY_MAX_MS: number = 60000;
  private static readonly CACHE_WRITE_MS: number = 500;

  // Local changes not yet committed to the DB. This is the ONLY map that
  // drives read/star counts and row projection (Android's DiffMapHolder.diffMap).
  private diffs: StatusDiffs = new StatusDiffs();
  // Server-push retries, kept separate (Android's pendingSyncDiffs). The sync
  // services write to the DB for every id they receive but only confirm ids
  // whose remote tag edit succeeded. Keeping a failed id in `diffs` would make
  // unreadDelta subtract an already-committed change a second time, collapsing
  // the count to 0 while genuinely unread rows still render unread.
  private remoteReads: StatusDiffs = new StatusDiffs();
  private remoteStars: StatusDiffs = new StatusDiffs();
  // Ids whose effective read/star state changed since the last tick consumer
  // drained them. Lets the article list notify only those rows instead of
  // re-keying every loaded row on each optimistic mark / scroll-settle batch.
  private changedIds: Set<string> = new Set<string>();
  private timer: number = -1;
  private remoteTimer: number = -1;
  private cacheTimer: number = -1;
  private flushing: boolean = false;
  private retryingRemote: boolean = false;
  private cacheDirty: boolean = false;
  private context: common.Context | undefined = undefined;
  // Target state of every id currently submitted by an in-flight flush
  // (id -> unread/starred). While present, a new mark on that id must always
  // be recorded as a fresh diff instead of being baseline-deleted, and the
  // commit step must not clear a diff that changed after the snapshot.
  private flushReadTargets: Map<string, boolean> | undefined = undefined;
  private flushStarTargets: Map<string, boolean> | undefined = undefined;
  // Injected by RssRepository at construction (breaks the import cycle).
  private committer: StatusCommitter | undefined = undefined;

  /** Wire the write surface. Called once by the repository singleton. */
  setCommitter(committer: StatusCommitter): void {
    this.committer = committer;
  }

  private writes(): StatusCommitter {
    if (this.committer === undefined) {
      throw new Error('ReadStatusStore is not bound to a StatusCommitter');
    }
    return this.committer;
  }

  init(context: common.Context): void {
    this.context = context;
    this.loadFromCache();
    // Restored diffs from a previous crash still need to be pushed.
    if (this.diffs.readCount() > 0 || this.diffs.starCount() > 0) {
      this.schedule();
    }
  }

  /** Debug only: discard every pending/retry diff and its cache after the
   *  article table is wiped by the settings "clear all articles" action. */
  resetForDebug(): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    if (this.remoteTimer >= 0) {
      clearTimeout(this.remoteTimer);
      this.remoteTimer = -1;
    }
    if (this.cacheTimer >= 0) {
      clearTimeout(this.cacheTimer);
      this.cacheTimer = -1;
    }
    this.flushing = false;
    this.retryingRemote = false;
    this.cacheDirty = false;
    this.diffs.clearAll();
    this.remoteReads.clearAll();
    this.remoteStars.clearAll();
    this.changedIds.clear();
    pendingStatusRegistry.clear();
    if (this.context !== undefined) {
      try {
        fs.unlinkSync(this.cachePath());
      } catch (error) {
        // Cache file may not exist yet — nothing to clean up.
      }
    }
  }

  /** Account-scoped variant used by the settings "clear this account" action.
   *  Other accounts' pending marks, retry queues and cache entries stay intact. */
  resetForDebugAccount(accountId: string): void {
    this.clearAccount(accountId);
    this.changedIds.clear();
  }

  /** Drop every pending/retry mark owned by one account (account deleted or
   *  credentials removed). Without this, a deleted account's diffs linger in
   *  memory and in the cache file and are later retried against whatever
   *  account happens to be active. */
  clearAccount(accountId: string): void {
    if (accountId.length === 0) {
      return;
    }
    this.diffs.clearAccount(accountId);
    this.remoteReads.clearAccount(accountId);
    this.remoteStars.clearAccount(accountId);
    pendingStatusRegistry.clearAccount(accountId);
    const prefix: string = `${accountId}$`;
    for (const id of Array.from(this.changedIds)) {
      if (id.startsWith(prefix)) {
        this.changedIds.delete(id);
      }
    }
    this.markCacheDirty();
    this.flushCache();
  }

  // ------------------------------ persistence -----------------------------

  private cachePath(): string {
    return `${this.context!.cacheDir}/read_status_diffs.txt`;
  }

  private loadFromCache(): void {
    if (this.context === undefined) {
      return;
    }
    try {
      const path: string = this.cachePath();
      const file = fs.openSync(path, fs.OpenMode.READ_ONLY);
      try {
        const stat = fs.statSync(path);
        const buf: ArrayBuffer = new ArrayBuffer(stat.size);
        fs.readSync(file.fd, buf);
        const text: string = buffer.from(buf).toString('utf8');
        for (const line of text.split('\n')) {
          if (line.length === 0) {
            continue;
          }
          const parts: string[] = line.split('|');
          if (parts[0] === 'r' && parts.length >= 5) {
            this.diffs.setReadDiff(parts[1], {
              unread: parts[2] === '1', feedId: parts[3], groupId: parts[4],
            });
            pendingStatusRegistry.add(parts[1]);
          } else if (parts[0] === 's' && parts.length >= 3) {
            this.diffs.setStarDiff(parts[1], {
              starred: parts[2] === '1', feedId: parts.length >= 4 ? parts[3] : '',
            });
            pendingStatusRegistry.add(parts[1]);
          }
        }
      } finally {
        fs.closeSync(file);
      }
    } catch (error) {
      // No cache yet — normal on first launch.
    }
  }

  /** Mark the cache dirty; the write is coalesced to one per flush/batch. */
  private markCacheDirty(): void {
    this.cacheDirty = true;
    if (this.cacheTimer < 0) {
      this.cacheTimer = setTimeout((): void => {
        this.cacheTimer = -1;
        this.flushCache();
      }, ReadStatusStore.CACHE_WRITE_MS);
    }
  }

  flushCache(): void {
    if (this.cacheTimer >= 0) {
      clearTimeout(this.cacheTimer);
      this.cacheTimer = -1;
    }
    if (!this.cacheDirty || this.context === undefined) {
      return;
    }
    this.cacheDirty = false;
    try {
      const lines: string[] = [];
      this.diffs.forEachRead((d: ReadDiff, id: string): void => {
        lines.push(`r|${id}|${d.unread ? '1' : '0'}|${d.feedId}|${d.groupId}`);
      });
      this.diffs.forEachStar((s: StarDiff, id: string): void => {
        lines.push(`s|${id}|${s.starred ? '1' : '0'}|${s.feedId}`);
      });
      const file = fs.openSync(this.cachePath(), fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
      try {
        fs.truncateSync(file.fd, 0);
        fs.writeSync(file.fd, lines.join('\n'));
      } finally {
        fs.closeSync(file);
      }
    } catch (error) {
      Logger.warn(`Failed to persist status diffs: ${(error as Error).message}`);
    }
  }

  // --------------------------- state derivation --------------------------

  effectiveUnread(articleId: string, dbUnread: boolean): boolean {
    return this.diffs.effectiveUnread(articleId, dbUnread);
  }

  effectiveStarred(articleId: string, dbStarred: boolean): boolean {
    return this.diffs.effectiveStarred(articleId, dbStarred);
  }

  applyTo(articles: Article[]): void {
    // Most reloads have no pending local marks: avoid two Map lookups per row
    // (up to ~1000 loaded rows) when there is nothing to project.
    if (this.diffs.readCount() === 0 && this.diffs.starCount() === 0) {
      return;
    }
    for (const article of articles) {
      article.isRead = !this.effectiveUnread(article.id, !article.isRead);
      article.isStarred = this.effectiveStarred(article.id, article.isStarred);
    }
  }

  hasPending(articleId: string): boolean {
    return this.diffs.hasRead(articleId) || this.diffs.hasStar(articleId);
  }

  /** Pending local changes for the filtered article query. The DB still holds
   *  the old values until flush(), so the starred/unread WHERE clause must see
   *  these ids or a just-starred article is invisible until a manual refresh. */
  pendingFilterIds(): PendingFilterIds {
    const star: StarIdPartition = this.diffs.starIdsByState();
    const read: ReadIdPartition = this.diffs.readIdsByState();
    return {
      starredIds: star.starredIds,
      unstarredIds: star.unstarredIds,
      unreadIds: read.unreadIds,
      readIds: read.readIds,
    };
  }

  /** Number of ids waiting for a server-push retry (excluded from counts). */
  remotePendingCount(): number {
    return this.remoteReads.readCount() + this.remoteStars.starCount();
  }

  hasRemotePending(articleId: string): boolean {
    return this.remoteReads.hasRead(articleId) || this.remoteStars.hasStar(articleId);
  }

  clearConfirmed(articleId: string): void {
    this.clear(articleId);
  }

  /** Clear only the READ diff after a bulk read operation persisted to the DB;
   *  a pending star change on the same article must survive it. */
  clearReadConfirmed(articleId: string): void {
    this.diffs.clearRead(articleId);
    this.releaseRegistry(articleId);
    this.markCacheDirty();
  }

  unreadDelta(feedId: string, groupId: string, global: boolean): number {
    return this.diffs.unreadDelta(feedId, groupId, global);
  }

  starredDelta(feedId: string): number {
    return this.diffs.starredDelta(feedId);
  }

  /** Account-scoped global deltas, for the drawer banner after a switch. */
  unreadDeltaForAccount(accountId: string): number {
    return this.diffs.unreadDeltaForAccount(accountId);
  }

  starredDeltaForAccount(accountId: string): number {
    return this.diffs.starredDeltaForAccount(accountId);
  }

  // -------------------------------- marking ------------------------------

  markRead(
    articleId: string, unread: boolean, currentUnread: boolean, feedId: string, groupId: string,
    silent: boolean = false
  ): void {
    if (this.flushReadTargets !== undefined && this.flushReadTargets.has(articleId)) {
      // A flush for this id is mid-flight (its DB write already moved the row
      // to the submitted state): never baseline-delete the user's newer change.
      this.diffs.setReadDiff(articleId, { unread: unread, feedId: feedId, groupId: groupId });
      pendingStatusRegistry.add(articleId);
      this.changedIds.add(articleId);
    } else if (this.diffs.markRead(articleId, unread, currentUnread, feedId, groupId)) {
      pendingStatusRegistry.add(articleId);
      this.changedIds.add(articleId);
    }
    // A fresh local change supersedes any older server retry for this id.
    this.remoteReads.clear(articleId);
    this.publish(silent);
    this.schedule();
  }

  markReadLocal(
    articleId: string, unread: boolean, currentUnread: boolean, feedId: string, groupId: string,
    silent: boolean = false
  ): void {
    if (this.flushReadTargets !== undefined && this.flushReadTargets.has(articleId)) {
      this.diffs.setReadDiff(articleId, { unread: unread, feedId: feedId, groupId: groupId });
      pendingStatusRegistry.add(articleId);
      this.changedIds.add(articleId);
    } else if (this.diffs.markRead(articleId, unread, currentUnread, feedId, groupId)) {
      pendingStatusRegistry.add(articleId);
      this.changedIds.add(articleId);
    }
    this.remoteReads.clear(articleId);
    this.publish(silent);
  }

  markStarred(
    articleId: string, starred: boolean, currentStarred: boolean, feedId: string,
    silent: boolean = false
  ): void {
    if (this.flushStarTargets !== undefined && this.flushStarTargets.has(articleId)) {
      this.diffs.setStarDiff(articleId, { starred: starred, feedId: feedId });
      pendingStatusRegistry.add(articleId);
      this.changedIds.add(articleId);
    } else if (this.diffs.markStarred(articleId, starred, currentStarred, feedId)) {
      pendingStatusRegistry.add(articleId);
      this.changedIds.add(articleId);
    }
    this.remoteStars.clear(articleId);
    this.publish(silent);
    this.schedule();
  }

  /** Publish once after a batch of silent mark* calls. */
  notifyChanged(): void {
    this.publish(false);
  }

  /** IDs whose effective read/star state changed since the last call; the
   *  buffer is cleared. Consumers use it to notify only the affected rows. */
  drainChangedIds(): string[] {
    if (this.changedIds.size === 0) {
      return [];
    }
    const ids: string[] = [];
    this.changedIds.forEach((id: string): void => {
      ids.push(id);
    });
    this.changedIds.clear();
    return ids;
  }

  private publish(silent: boolean = false): void {
    this.markCacheDirty();
    if (!silent) {
      // Monotonic counter via the shared publisher: Date.now() can repeat
      // within a millisecond, and AppStorage/@Watch ignores equal values.
      bumpTick('readStatusTick');
    }
  }

  // ------------------------------ background merge -----------------------

  private schedule(delay: number = ReadStatusStore.DEBOUNCE_MS): void {
    if (this.timer >= 0) {
      clearTimeout(this.timer);
    }
    this.timer = setTimeout((): void => {
      this.timer = -1;
      this.flush();
    }, delay);
  }

  private flushTask?: Promise<void>;

  async flush(): Promise<void> {
    if (this.flushing) {
      // A sync must wait for an already-running flush instead of reconciling
      // against a stale server view while marks are still being pushed.
      if (this.flushTask !== undefined) {
        await this.flushTask;
      }
      return;
    }
    if (this.diffs.readCount() === 0 && this.diffs.starCount() === 0) {
      return;
    }
    this.flushing = true;
    let finishFlush: () => void = (): void => {};
    this.flushTask = new Promise<void>((resolve: () => void): void => { finishFlush = resolve; });
    if (this.timer >= 0) {
      clearTimeout(this.timer);
      this.timer = -1;
    }
    const readPartitions: Map<string, ReadIdPartition> = this.diffs.readPartitionsByAccount();
    const starPartitions: Map<string, StarIdPartition> = this.diffs.starPartitionsByAccount();
    const readTargets: Map<string, boolean> = new Map<string, boolean>();
    const starTargets: Map<string, boolean> = new Map<string, boolean>();
    readPartitions.forEach((part: ReadIdPartition): void => {
      for (const id of part.readIds) {
        readTargets.set(id, false);
      }
      for (const id of part.unreadIds) {
        readTargets.set(id, true);
      }
    });
    starPartitions.forEach((part: StarIdPartition): void => {
      for (const id of part.starredIds) {
        starTargets.set(id, true);
      }
      for (const id of part.unstarredIds) {
        starTargets.set(id, false);
      }
    });
    this.flushReadTargets = readTargets;
    this.flushStarTargets = starTargets;
    try {
      // markReadBatch/markStarredBatch write EVERY submitted id to the DB before
      // pushing to the server, and return only the ids whose remote edit
      // succeeded. Once the call resolves the local diff is committed, so it
      // must go even for a remote failure — otherwise unreadDelta would subtract
      // the same change twice (DB already updated) and the unread count would
      // collapse to 0 while genuinely unread rows still show unread.
      // Snapshots are partitioned per account: each account's ids are pushed
      // through that account's own service. Routing everything through the
      // active account used to send account A's remote ids to account B's
      // server after a switch (or after A was deleted).
      const tasks: Promise<void>[] = [];
      let flushError: string | undefined = undefined;
      const addTask = (work: Promise<void>): void => {
        // Wait for ALL partitions before handling a failure. Otherwise a fast
        // failure would run the retry handler while other partitions are still
        // committing, incrementing attempts for diffs that actually succeeded.
        tasks.push(work.catch((error: Error) => {
          if (flushError === undefined) {
            flushError = error.message;
          }
        }));
      };
      const submitRead = (accountId: string, ids: string[], read: boolean): void => {
        if (ids.length === 0) {
          return;
        }
        const work: Promise<string[]> = accountId.length > 0
          ? this.writes().markReadBatchForAccount(accountId, ids, read)
          : this.writes().markReadBatch(ids, read);
        addTask(work.then((done: string[]) => {
          this.commitRead(ids, done, !read);
        }));
      };
      const submitStar = (accountId: string, ids: string[], starred: boolean): void => {
        if (ids.length === 0) {
          return;
        }
        const work: Promise<string[]> = accountId.length > 0
          ? this.writes().markStarredBatchForAccount(accountId, ids, starred)
          : this.writes().markStarredBatch(ids, starred);
        addTask(work.then((done: string[]) => {
          this.commitStar(ids, done, starred);
        }));
      };
      readPartitions.forEach((part: ReadIdPartition, accountId: string): void => {
        submitRead(accountId, part.readIds, true);
        submitRead(accountId, part.unreadIds, false);
      });
      starPartitions.forEach((part: StarIdPartition, accountId: string): void => {
        submitStar(accountId, part.starredIds, true);
        submitStar(accountId, part.unstarredIds, false);
      });
      await Promise.all(tasks);
      if (flushError !== undefined) {
        throw new Error(flushError);
      }

      // Commit only broadcasts the authoritative refresh (not readStatusTick):
      // local diffs are cleared (delta=0) while views still hold old DB baselines.
      this.markCacheDirty();
      // Monotonic counter via the shared publisher: two flushes in the same
      // millisecond would otherwise produce equal values and stale badges.
      bumpTick('readStatusFlushedTick');
      this.scheduleRemoteIfPending();
    } catch (error) {
      // The DB write itself failed: keep the local diffs and retry them (they
      // are still the only representation of the change).
      Logger.error(`Read status flush failed: ${String(error)}`);
      let highest: number = 0;
      for (const id of this.diffs.allIds()) {
        const attempt: number = this.fail(id);
        if (attempt > highest) {
          highest = attempt;
        }
      }
      if (highest > 0) {
        this.schedule(this.backoffFor(highest));
      }
      // A sibling partition may have committed a DB change whose remote push
      // failed; make sure that retry is scheduled even on this error path.
      this.scheduleRemoteIfPending();
    } finally {
      this.flushReadTargets = undefined;
      this.flushStarTargets = undefined;
      this.flushing = false;
      finishFlush();
      this.flushTask = undefined;
      this.flushCache();
    }
  }

  /** Drop the local diffs committed to the DB; failed remote pushes move to the
   *  independent retry queue and no longer affect counts/rows. A diff whose
   *  target changed while the batch was in flight belongs to the user's newer
   *  action and is kept for the next flush (lost-update guard). */
  private commitRead(ids: string[], done: string[], submittedUnread: boolean): void {
    const ok: Set<string> = new Set<string>(done);
    for (const id of ids) {
      const diff: ReadDiff | undefined = this.diffs.readDiffOf(id);
      if (diff === undefined) {
        continue;
      }
      if (diff.unread !== submittedUnread) {
        // Newer local state arrived during the request: leave it pending and
        // make sure another flush runs even if no timer was armed.
        this.schedule();
        continue;
      }
      this.diffs.clearRead(id);
      if (ok.has(id)) {
        this.releaseRegistry(id);
      } else {
        // The server view is stale: keep protecting this id during sync while
        // retrying only the remote push.
        this.remoteReads.setReadDiff(id, diff);
      }
    }
  }

  private commitStar(ids: string[], done: string[], submittedStarred: boolean): void {
    const ok: Set<string> = new Set<string>(done);
    for (const id of ids) {
      const diff: StarDiff | undefined = this.diffs.starDiffOf(id);
      if (diff === undefined) {
        continue;
      }
      if (diff.starred !== submittedStarred) {
        this.schedule();
        continue;
      }
      this.diffs.clearStar(id);
      if (ok.has(id)) {
        this.releaseRegistry(id);
      } else {
        this.remoteStars.setStarDiff(id, diff);
      }
    }
  }

  /** Keep an id protected from stale server reconciliation until every local
   *  and remote change for it has been accounted for. */
  private releaseRegistry(id: string): void {
    if (!this.diffs.hasRead(id) && !this.diffs.hasStar(id)
      && !this.remoteReads.hasRead(id) && !this.remoteStars.hasStar(id)) {
      pendingStatusRegistry.remove(id);
    }
  }

  private scheduleRemoteIfPending(): void {
    if (this.remoteReads.readCount() === 0 && this.remoteStars.starCount() === 0) {
      return;
    }
    this.scheduleRemote(ReadStatusStore.RETRY_BASE_MS);
  }

  private scheduleRemote(delay: number): void {
    if (this.remoteTimer >= 0) {
      clearTimeout(this.remoteTimer);
    }
    this.remoteTimer = setTimeout((): void => {
      this.remoteTimer = -1;
      this.retryRemote();
    }, delay);
  }

  /** Retry only the server push for changes already committed to the DB. */
  private async retryRemote(): Promise<void> {
    if (this.retryingRemote
      || (this.remoteReads.readCount() === 0 && this.remoteStars.starCount() === 0)) {
      return;
    }
    this.retryingRemote = true;
    let highest: number = 0;
    try {
      const readParts: Map<string, ReadIdPartition> = this.remoteReads.readPartitionsByAccount();
      const starParts: Map<string, StarIdPartition> = this.remoteStars.starPartitionsByAccount();
      let retryError: string | undefined = undefined;
      const retryRead = async (accountId: string, ids: string[], read: boolean): Promise<void> => {
        if (ids.length === 0 || retryError !== undefined) {
          return;
        }
        try {
          const done: string[] = accountId.length > 0
            ? await this.writes().markReadBatchForAccount(accountId, ids, read)
            : await this.writes().markReadBatch(ids, read);
          highest = Math.max(highest, this.remoteReads.resolve(ids, done, ReadStatusStore.MAX_ATTEMPTS));
          for (const id of done) {
            this.releaseRegistry(id);
          }
        } catch (error) {
          retryError = (error as Error).message;
        }
      };
      const retryStar = async (accountId: string, ids: string[], starred: boolean): Promise<void> => {
        if (ids.length === 0 || retryError !== undefined) {
          return;
        }
        try {
          const done: string[] = accountId.length > 0
            ? await this.writes().markStarredBatchForAccount(accountId, ids, starred)
            : await this.writes().markStarredBatch(ids, starred);
          highest = Math.max(highest, this.remoteStars.resolve(ids, done, ReadStatusStore.MAX_ATTEMPTS));
          for (const id of done) {
            this.releaseRegistry(id);
          }
        } catch (error) {
          retryError = (error as Error).message;
        }
      };
      const readAccounts: string[] = Array.from(readParts.keys());
      for (const accountId of readAccounts) {
        const part: ReadIdPartition | undefined = readParts.get(accountId);
        if (part !== undefined) {
          await retryRead(accountId, part.readIds, true);
          await retryRead(accountId, part.unreadIds, false);
        }
      }
      const starAccounts: string[] = Array.from(starParts.keys());
      for (const accountId of starAccounts) {
        const part: StarIdPartition | undefined = starParts.get(accountId);
        if (part !== undefined) {
          await retryStar(accountId, part.starredIds, true);
          await retryStar(accountId, part.unstarredIds, false);
        }
      }
      if (retryError !== undefined) {
        throw new Error(retryError);
      }
    } catch (error) {
      Logger.error(`Remote status retry failed: ${(error as Error).message}`);
      for (const id of this.remoteReads.allIds()) {
        const attempt: number = this.remoteReads.fail(id, ReadStatusStore.MAX_ATTEMPTS);
        if (attempt > highest) { highest = attempt; }
        else if (attempt < 0) { this.releaseRegistry(id); }
      }
      for (const id of this.remoteStars.allIds()) {
        const attempt: number = this.remoteStars.fail(id, ReadStatusStore.MAX_ATTEMPTS);
        if (attempt > highest) { highest = attempt; }
        else if (attempt < 0) { this.releaseRegistry(id); }
      }
    } finally {
      this.retryingRemote = false;
    }
    if (highest > 0) {
      this.scheduleRemote(this.backoffFor(highest));
    }
  }

  private clear(id: string): void {
    this.diffs.clear(id);
    this.remoteReads.clear(id);
    this.remoteStars.clear(id);
    pendingStatusRegistry.remove(id);
    this.markCacheDirty();
  }

  private fail(id: string): number {
    const next: number = this.diffs.fail(id, ReadStatusStore.MAX_ATTEMPTS);
    if (next < 0) {
      pendingStatusRegistry.remove(id);
      Logger.warn(`Gave up syncing status for ${id} after ${ReadStatusStore.MAX_ATTEMPTS} attempts`);
      return 0;
    }
    return next;
  }

  private backoffFor(highestAttempt: number): number {
    return Math.min(
      ReadStatusStore.RETRY_BASE_MS * Math.pow(2, Math.max(0, highestAttempt - 1)),
      ReadStatusStore.RETRY_MAX_MS
    );
  }
}

export const readStatusStore: ReadStatusStore = new ReadStatusStore();
