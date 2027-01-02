import { relationalStore } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { DB_NAME } from '../common/Constants';
import { Account, AccountType, EMPTY_SECURITY_KEY, isValidAccountType } from '../account/AccountModels';
import { Article, ArticleNeighbors, Feed, FeedGroup, FilterRule } from '../model/Models';
import { evaluateFilterRules, FilterOutcome } from '../rss/FilterRules';
import { Logger } from '../common/Logger';
import { PendingFilterIds } from '../rss/StatusDiffs';
import { isAccountDeleted, markAccountDeleted, unmarkAccountDeleted } from '../account/AccountTombstones';

/** Unread / starred / total counts for one scope, read in a single query. */
export interface ArticleCounts {
  unread: number;
  starred: number;
  total: number;
}

/** One article body update, batched inside a single transaction. */
export interface ArticleContentUpdate {
  id: string;
  content: string;
}

interface FeedLimitTarget {
  id: string;
  limit: number;
}

/** Result counts of applying filter rules to already stored articles. */
export interface FilterApplyCounts {
  read: number;
  starred: number;
  hidden: number;
}

/** Minimal read/star state of an article, used for remote reconciliation. */
export interface ArticleState {
  id: string;
  isRead: boolean;
  isStarred: boolean;
}

/** Column offsets resolved once per ResultSet instead of once per row. */
interface ArticleColumns {
  id: number;
  feedId: number;
  feedTitle: number;
  title: number;
  author: number;
  link: number;
  summary: number;
  content: number;
  fullContent: number;
  imageUrl: number;
  publishedAt: number;
  isRead: number;
  isStarred: number;
}

/** Max ids per `UPDATE ... WHERE id IN (...)`; SQLite's variable limit is 999. */
const STATE_UPDATE_CHUNK: number = 500;
/** Conservative bind-variable budget below SQLite's 999 limit. */
const SQLITE_BIND_BUDGET: number = 990;

/** Keyset cursor for article pagination: the last row of the previous page. */
export interface ArticleCursor {
  publishedAt: number;
  id: string;
}

/**
 * RDB-backed local store. Counterpart of Room's `Reader` database, extended
 * with accounts and groups for Fever / Google Reader sync.
 */
class ReadYouDatabase {
  /** Bump whenever the CREATE/ALTER block below changes: the fast path then
   *  re-runs the (idempotent) DDL once and records the new version. */
  private static readonly SCHEMA_VERSION: number = 5;
  private static readonly SCHEMA_META_TABLE: string =
    'CREATE TABLE IF NOT EXISTS schema_meta (key TEXT PRIMARY KEY, value TEXT NOT NULL)';

  private store?: relationalStore.RdbStore;
  private initTask?: Promise<void>;
  // Explicit transactions (beginTransaction) hold the store's single write
  // connection until commit. Serialize them so a user mark-read cannot overlap
  // a sync's batch insert (which would throw "already in transaction" or time
  // out waiting for the connection).
  private txChain: Promise<void> = Promise.resolve();

  /** Max rows per multi-row statement for a given column count. Keeps the
   *  statement under the bind-variable limit even if columns change later. */
  private chunkSizeFor(columnsPerRow: number): number {
    return Math.max(1, Math.floor(SQLITE_BIND_BUDGET / Math.max(1, columnsPerRow)));
  }

  /** Run `body` inside a serialized transaction. commit() runs outside the
   *  body's catch so a commit failure is never masked by rollBack(). */
  private async withTransaction<T>(body: () => Promise<T>): Promise<T> {
    const job: Promise<T> = this.txChain.then(async () => {
      const store: relationalStore.RdbStore = this.db();
      store.beginTransaction();
      let result: T;
      try {
        result = await body();
      } catch (error) {
        try { store.rollBack(); } catch (rbError) { /* keep original error */ }
        throw error as Error;
      }
      try {
        store.commit();
      } catch (error) {
        try { store.rollBack(); } catch (rbError) { /* keep commit error */ }
        throw error as Error;
      }
      return result;
    });
    // Keep the chain alive regardless of this job's outcome so later writes
    // still run; swallow the error here (the caller gets it from `job`).
    this.txChain = new Promise<void>((resolve: () => void) => {
      job.then(() => resolve(), () => resolve());
    });
    return job;
  }

  async init(context: common.Context): Promise<void> {
    if (this.store) {
      return;
    }
    if (!this.initTask) {
      this.initTask = this.create(context).catch((error: Error): never => {
        // A half-built schema must not be treated as ready on a retry.
        this.store = undefined;
        this.initTask = undefined;
        throw error;
      });
    }
    return this.initTask;
  }

  private async create(context: common.Context): Promise<void> {
    const config: relationalStore.StoreConfig = {
      name: DB_NAME,
      securityLevel: relationalStore.SecurityLevel.S1,
    };
    // getRdbStore is @throws; surface a clear failure instead of leaking a raw
    // platform exception from init().
    try {
      this.store = await relationalStore.getRdbStore(context, config);
    } catch (error) {
      Logger.error(`Open database failed: ${(error as Error).message}`);
      throw new Error(`Open database failed: ${(error as Error).message}`);
    }

    // Schema version fast path: every cold start used to run ~20 sequential
    // DDL statements before the first frame (loadContent is gated on
    // database.init). The version row lives in the DB itself, so deleting the
    // database resets it naturally; a crash mid-DDL leaves the row absent and
    // the next launch replays the idempotent statements.
    await this.exec(ReadYouDatabase.SCHEMA_META_TABLE);
    const storedVersion: number = await this.readSchemaVersion();
    if (storedVersion === ReadYouDatabase.SCHEMA_VERSION) {
      Logger.info('Database schema up to date');
      return;
    }

    // exec() wraps relationalStore's @throws executeSql API with logging and
    // rethrow, keeping schema setup consistent with all other DB writes.
    await this.exec(
      `CREATE TABLE IF NOT EXISTS account (
        id TEXT PRIMARY KEY,
        name TEXT NOT NULL,
        type INTEGER NOT NULL,
        security_key TEXT NOT NULL DEFAULT '${EMPTY_SECURITY_KEY}',
        update_at INTEGER DEFAULT NULL,
        last_article_id TEXT DEFAULT NULL,
        sync_interval INTEGER NOT NULL DEFAULT 30,
        sync_on_start INTEGER NOT NULL DEFAULT 0,
        sync_only_on_wifi INTEGER NOT NULL DEFAULT 0,
        sync_only_when_charging INTEGER NOT NULL DEFAULT 0,
        keep_archived INTEGER NOT NULL DEFAULT 2592000000,
        sync_block_list TEXT NOT NULL DEFAULT ''
      )`
    );
    await this.exec(
      `CREATE TABLE IF NOT EXISTS feed_group (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL,
        name TEXT NOT NULL,
        sort_order INTEGER NOT NULL DEFAULT 0
      )`
    );
    await this.exec(
      `CREATE TABLE IF NOT EXISTS feed (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL DEFAULT '1',
        title TEXT NOT NULL,
        url TEXT NOT NULL,
        group_id TEXT NOT NULL DEFAULT '',
        icon_url TEXT NOT NULL DEFAULT '',
        sort_order INTEGER NOT NULL DEFAULT 0,
        source_title TEXT NOT NULL DEFAULT '',
        paused INTEGER NOT NULL DEFAULT 0,
        quiet INTEGER NOT NULL DEFAULT 0,
        keep_limit INTEGER NOT NULL DEFAULT 0,
        http_user TEXT NOT NULL DEFAULT '',
        http_pass TEXT NOT NULL DEFAULT '',
        custom_headers TEXT NOT NULL DEFAULT '',
        last_error TEXT NOT NULL DEFAULT '',
        last_synced_at INTEGER NOT NULL DEFAULT 0,
        etag TEXT NOT NULL DEFAULT '',
        last_modified TEXT NOT NULL DEFAULT '',
        content_hash TEXT NOT NULL DEFAULT ''
      )`
    );
    await this.exec(
      `CREATE TABLE IF NOT EXISTS filter_rule (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL DEFAULT '1',
        feed_id TEXT NOT NULL DEFAULT '',
        field INTEGER NOT NULL DEFAULT 0,
        match_mode INTEGER NOT NULL DEFAULT 0,
        pattern TEXT NOT NULL DEFAULT '',
        action INTEGER NOT NULL DEFAULT 0,
        enabled INTEGER NOT NULL DEFAULT 1
      )`
    );
    await this.exec(
      `CREATE TABLE IF NOT EXISTS article (
        id TEXT PRIMARY KEY,
        account_id TEXT NOT NULL DEFAULT '1',
        feed_id TEXT NOT NULL,
        feed_title TEXT NOT NULL DEFAULT '',
        title TEXT NOT NULL,
        author TEXT NOT NULL DEFAULT '',
        link TEXT NOT NULL DEFAULT '',
        summary TEXT NOT NULL DEFAULT '',
        content TEXT NOT NULL DEFAULT '',
        full_content TEXT NOT NULL DEFAULT '',
        image_url TEXT NOT NULL DEFAULT '',
        published_at INTEGER NOT NULL DEFAULT 0,
        is_read INTEGER NOT NULL DEFAULT 0,
        is_starred INTEGER NOT NULL DEFAULT 0
      )`
    );
    await this.exec(
      'CREATE INDEX IF NOT EXISTS idx_article_feed ON article(feed_id, published_at DESC)'
    );

    // Forward-compatible upgrades from earlier MVP schemas.
    await this.tryExecute('ALTER TABLE feed ADD COLUMN account_id TEXT NOT NULL DEFAULT \'1\'');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN source_title TEXT NOT NULL DEFAULT \'\'');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN paused INTEGER NOT NULL DEFAULT 0');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN quiet INTEGER NOT NULL DEFAULT 0');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN keep_limit INTEGER NOT NULL DEFAULT 0');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN http_user TEXT NOT NULL DEFAULT \'\'');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN http_pass TEXT NOT NULL DEFAULT \'\'');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN custom_headers TEXT NOT NULL DEFAULT \'\'');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN last_error TEXT NOT NULL DEFAULT \'\'');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN last_synced_at INTEGER NOT NULL DEFAULT 0');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN etag TEXT NOT NULL DEFAULT \'\'');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN last_modified TEXT NOT NULL DEFAULT \'\'');
    await this.tryExecute('ALTER TABLE feed ADD COLUMN content_hash TEXT NOT NULL DEFAULT \'\'');
    await this.tryExecute('ALTER TABLE article ADD COLUMN account_id TEXT NOT NULL DEFAULT \'1\'');
    await this.tryExecute('ALTER TABLE article ADD COLUMN full_content TEXT NOT NULL DEFAULT \'\'');
    await this.tryExecute('ALTER TABLE account ADD COLUMN sync_interval INTEGER NOT NULL DEFAULT 30');
    await this.tryExecute('ALTER TABLE account ADD COLUMN sync_on_start INTEGER NOT NULL DEFAULT 0');
    await this.tryExecute('ALTER TABLE account ADD COLUMN sync_only_on_wifi INTEGER NOT NULL DEFAULT 0');
    await this.tryExecute('ALTER TABLE account ADD COLUMN sync_only_when_charging INTEGER NOT NULL DEFAULT 0');
    await this.tryExecute('ALTER TABLE account ADD COLUMN keep_archived INTEGER NOT NULL DEFAULT 2592000000');
    await this.tryExecute('ALTER TABLE account ADD COLUMN sync_block_list TEXT NOT NULL DEFAULT \'\'');
    await this.exec('CREATE INDEX IF NOT EXISTS idx_feed_account ON feed(account_id)');
    await this.exec('CREATE INDEX IF NOT EXISTS idx_filter_rule_account ON filter_rule(account_id)');
    await this.exec('CREATE INDEX IF NOT EXISTS idx_article_account ON article(account_id)');
    await this.exec('CREATE INDEX IF NOT EXISTS idx_group_account ON feed_group(account_id)');
    // Composite indexes covering the list queries: account scope + the
    // filter column + the secondary-sorted ORDER BY (published_at, id). Without
    // these, unread/starred listings and per-feed counts do a full scan + temp
    // sort on every badge refresh during sync.
    await this.exec(
      'CREATE INDEX IF NOT EXISTS idx_article_account_feed_pub ON article(account_id, feed_id, published_at DESC, id DESC)'
    );
    await this.exec(
      'CREATE INDEX IF NOT EXISTS idx_article_account_read_pub ON article(account_id, is_read, published_at DESC, id DESC)'
    );
    await this.exec(
      'CREATE INDEX IF NOT EXISTS idx_article_account_star_pub ON article(account_id, is_starred, published_at DESC, id DESC)'
    );
    // Covers listFeeds' per-feed unread/star sums without touching full text.
    await this.exec(
      'CREATE INDEX IF NOT EXISTS idx_article_feed_state ON article(feed_id, is_read, is_starred)'
    );
    // Both orders: some subqueries filter only group_id, others also account_id.
    await this.exec('CREATE INDEX IF NOT EXISTS idx_feed_group ON feed(account_id, group_id)');
    await this.exec('CREATE INDEX IF NOT EXISTS idx_feed_group_only ON feed(group_id)');
    // Covers the default "全部" ordering and keyset paging without a temp sort.
    await this.exec(
      'CREATE INDEX IF NOT EXISTS idx_article_account_pub_id ON article(account_id, published_at DESC, id DESC)'
    );
    // Covers the unread/starred/total aggregate (global + feed scoped) and
    // listFeeds' grouped sums without touching article content pages.
    await this.exec(
      'CREATE INDEX IF NOT EXISTS idx_article_account_feed_state ON article(account_id, feed_id, is_read, is_starred, published_at)'
    );
    // Superseded by the covering index above; drop once on schema upgrade.
    await this.exec('DROP INDEX IF EXISTS idx_article_account_state');
    // Cross-process sync lease. The UI process and the WorkScheduler extension
    // process share this DB; an expiring row lets both take turns instead of
    // syncing (and writing) at the same time. `expires_at` also recovers a
    // lease left behind by a killed process.
    await this.exec(
      `CREATE TABLE IF NOT EXISTS sync_lease (
        account_id TEXT PRIMARY KEY,
        owner TEXT NOT NULL DEFAULT '',
        expires_at INTEGER NOT NULL DEFAULT 0
      )`
    );
    Logger.info('Database schema ready (multi-account)');
    await this.writeSchemaVersion(ReadYouDatabase.SCHEMA_VERSION);
  }

  /** Current schema version, or -1 when the row/table does not exist yet. */
  private async readSchemaVersion(): Promise<number> {
    let rs: relationalStore.ResultSet | undefined = undefined;
    try {
      rs = await this.query("SELECT value FROM schema_meta WHERE key = 'version'");
      if (!this.nextRow(rs)) {
        return -1;
      }
      const raw: string = this.str(rs, this.colIndex(rs, 'value'));
      const parsed: number = Number.parseInt(raw, 10);
      return Number.isNaN(parsed) ? -1 : parsed;
    } catch (error) {
      // Treat an unreadable version as "needs the DDL pass".
      return -1;
    } finally {
      if (rs !== undefined) {
        this.closeRs(rs);
      }
    }
  }

  private async writeSchemaVersion(version: number): Promise<void> {
    await this.exec(
      "INSERT OR REPLACE INTO schema_meta(key, value) VALUES('version', ?)",
      [`${version}`]
    );
  }


  // Wrappers that contain the exceptions thrown by relationalStore's sync / async APIs.
  private colIndex(rs: relationalStore.ResultSet, column: string): number {
    try { return rs.getColumnIndex(column); }
    catch (error) { Logger.error(`DB getColumnIndex failed: ${(error as Error).message}`); return -1; }
  }

  private str(rs: relationalStore.ResultSet, index: number): string {
    try { return rs.getString(index); }
    catch (error) { Logger.error(`DB getString failed: ${(error as Error).message}`); return ''; }
  }

  private lng(rs: relationalStore.ResultSet, index: number): number {
    try { return rs.getLong(index); }
    catch (error) { Logger.error(`DB getLong failed: ${(error as Error).message}`); return 0; }
  }

  private nextRow(rs: relationalStore.ResultSet): boolean {
    try { return rs.goToNextRow(); }
    catch (error) { Logger.error(`DB goToNextRow failed: ${(error as Error).message}`); return false; }
  }

  private closeRs(rs: relationalStore.ResultSet): void {
    try { rs.close(); }
    catch (error) { Logger.error(`DB ResultSet.close failed: ${(error as Error).message}`); }
  }

  private async exec(
    sql: string, args: Array<relationalStore.ValueType> = [], silent: boolean = false
  ): Promise<void> {
    try { await this.db().executeSql(sql, args); }
    catch (error) {
      if (!silent) {
        Logger.error(`DB executeSql failed: ${(error as Error).message}`);
      }
      throw error as Error;
    }
  }

  private async query(sql: string, args: Array<relationalStore.ValueType> = []): Promise<relationalStore.ResultSet> {
    try { return await this.db().querySql(sql, args); }
    catch (error) { Logger.error(`DB querySql failed: ${(error as Error).message}`); throw error as Error; }
  }

  private async tryExecute(sql: string): Promise<void> {
    try {
      await this.exec(sql, [], true);
    } catch (error) {
      // Duplicate-column errors are expected when upgrading from the MVP schema.
    }
  }

  private db(): relationalStore.RdbStore {
    if (!this.store) {
      throw new Error('Database not initialised');
    }
    return this.store as relationalStore.RdbStore;
  }

  // ------------------------------ accounts --------------------------------

  async listAccounts(): Promise<Account[]> {
    const result: Account[] = [];
    const rs = await this.query('SELECT * FROM account ORDER BY CAST(id AS INTEGER) ASC');
    try {
      while (this.nextRow(rs)) {
        result.push(this.readAccount(rs));
      }
    } finally {
      this.closeRs(rs);
    }
    return result;
  }

  async getAccount(id: string): Promise<Account | undefined> {
    const rs = await this.query('SELECT * FROM account WHERE id = ? LIMIT 1', [id]);
    try {
      if (this.nextRow(rs)) {
        return this.readAccount(rs);
      }
    } finally {
      this.closeRs(rs);
    }
    return undefined;
  }

  private readLong(rs: relationalStore.ResultSet, column: string, fallback: number): number {
    const index: number = this.colIndex(rs, column);
    return index >= 0 ? this.lng(rs, index) : fallback;
  }

  private readText(rs: relationalStore.ResultSet, column: string, fallback: string): string {
    const index: number = this.colIndex(rs, column);
    return index >= 0 ? this.str(rs, index) : fallback;
  }

  private readAccount(rs: relationalStore.ResultSet): Account {
    const rawType: number = this.readLong(rs, 'type', AccountType.LOCAL);
    if (!isValidAccountType(rawType)) {
      throw new Error(`Invalid AccountType id: ${rawType}`);
    }
    return {
      id: this.readText(rs, 'id', ''),
      name: this.readText(rs, 'name', ''),
      type: rawType as AccountType,
      securityKey: this.readText(rs, 'security_key', EMPTY_SECURITY_KEY),
      updateAt: this.readLong(rs, 'update_at', 0),
      lastArticleId: this.readText(rs, 'last_article_id', ''),
      syncInterval: this.readLong(rs, 'sync_interval', 30),
      syncOnStart: this.readLong(rs, 'sync_on_start', 0) === 1,
      syncOnlyOnWiFi: this.readLong(rs, 'sync_only_on_wifi', 0) === 1,
      syncOnlyWhenCharging: this.readLong(rs, 'sync_only_when_charging', 0) === 1,
      keepArchived: this.readLong(rs, 'keep_archived', 2592000000),
      syncBlockList: this.readText(rs, 'sync_block_list', ''),
    };
  }

  async insertAccount(account: Account): Promise<void> {
    // A deleted id is never handed out again, but add() purges rows left under
    // the id by older builds right before inserting: that purge tombstones the
    // id, and this clears it so the new account may write.
    unmarkAccountDeleted(account.id);
    await this.exec(
      `INSERT OR REPLACE INTO account
       (id, name, type, security_key, update_at, last_article_id,
        sync_interval, sync_on_start, sync_only_on_wifi, sync_only_when_charging,
        keep_archived, sync_block_list)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      [
        account.id, account.name, account.type, account.securityKey,
        account.updateAt, account.lastArticleId,
        account.syncInterval, account.syncOnStart ? 1 : 0,
        account.syncOnlyOnWiFi ? 1 : 0, account.syncOnlyWhenCharging ? 1 : 0,
        account.keepArchived, account.syncBlockList,
      ]
    );
  }

  async updateAccount(account: Account): Promise<void> {
    await this.insertAccount(account);
  }

  /** Update only the credential marker column (legacy-DES → vault migration),
   *  so a migration cannot overwrite sync settings changed concurrently. */
  async updateAccountSecurityKey(id: string, securityKey: string): Promise<void> {
    await this.exec('UPDATE account SET security_key = ? WHERE id = ?', [securityKey, id]);
  }

  async updateAccountSyncState(id: string, updateAt: number, lastArticleId: string | null): Promise<void> {
    await this.exec(
      'UPDATE account SET update_at = ?, last_article_id = ? WHERE id = ?',
      [updateAt, lastArticleId, id]
    );
  }

  // ------------------------------ sync lease -------------------------------

  /** Try to take the cross-process sync lease for one account. An expired
   *  lease (killed process) or one already owned by `owner` is stealable.
   *  Returns true only when this process now holds it. */
  async acquireSyncLease(accountId: string, owner: string, ttlMs: number): Promise<boolean> {
    if (accountId.length === 0 || owner.length === 0) {
      return false;
    }
    const now: number = Date.now();
    // Ensure the row exists; INSERT OR IGNORE keeps a live row untouched.
    await this.exec(
      'INSERT OR IGNORE INTO sync_lease(account_id, owner, expires_at) VALUES (?, ?, ?)',
      [accountId, '', 0]
    );
    const values: relationalStore.ValuesBucket = {
      'owner': owner,
      'expires_at': now + ttlMs,
    };
    const predicates: relationalStore.RdbPredicates = new relationalStore.RdbPredicates('sync_lease');
    predicates.equalTo('account_id', accountId)
      .beginWrap()
      .lessThan('expires_at', now)
      .or()
      .equalTo('owner', owner)
      .endWrap();
    try {
      const changed: number = await this.db().update(values, predicates);
      return changed > 0;
    } catch (error) {
      Logger.warn(`Acquire sync lease failed: ${(error as Error).message}`);
      return false;
    }
  }

  /** Release the lease only when this owner still holds it. */
  async releaseSyncLease(accountId: string, owner: string): Promise<void> {
    if (accountId.length === 0 || owner.length === 0) {
      return;
    }
    try {
      await this.exec(
        'UPDATE sync_lease SET owner = \'\', expires_at = 0 WHERE account_id = ? AND owner = ?',
        [accountId, owner]
      );
    } catch (error) {
      Logger.warn(`Release sync lease failed: ${(error as Error).message}`);
    }
  }

  async deleteAccount(id: string): Promise<void> {
    // Tombstone synchronously, before the first await: an in-flight sync may be
    // one call away from writing rows for this account. Then delete in one
    // serialized transaction so the ordering against insertArticles is total:
    // batches queued BEFORE this transaction commit first and are removed here;
    // batches queued AFTER see the tombstone and write nothing.
    markAccountDeleted(id);
    await this.withTransaction(async () => {
      await this.exec('DELETE FROM article WHERE account_id = ?', [id]);
      await this.exec('DELETE FROM feed WHERE account_id = ?', [id]);
      await this.exec('DELETE FROM feed_group WHERE account_id = ?', [id]);
      await this.exec('DELETE FROM filter_rule WHERE account_id = ?', [id]);
      await this.exec('DELETE FROM account WHERE id = ?', [id]);
    });
  }

  // ------------------------------- groups ---------------------------------

  async listGroups(accountId: string): Promise<FeedGroup[]> {
    const result: FeedGroup[] = [];
    // Grouped join instead of one correlated MAX subquery per group.
    const rs = await this.query(
      `SELECT g.id, g.name, g.sort_order
       FROM feed_group g
       LEFT JOIN (
         SELECT f.group_id AS group_id, MAX(a.published_at) AS latest_at
         FROM feed f JOIN article a ON a.feed_id = f.id
         WHERE f.account_id = ? AND a.account_id = ?
         GROUP BY f.group_id
       ) agg ON agg.group_id = g.id
       WHERE g.account_id = ?
       ORDER BY COALESCE(agg.latest_at, 0) DESC, g.sort_order ASC, g.name ASC`,
      [accountId, accountId, accountId]
    );
    try {
      const idCol: number = this.colIndex(rs, 'id');
      const nameCol: number = this.colIndex(rs, 'name');
      const sortCol: number = this.colIndex(rs, 'sort_order');
      while (this.nextRow(rs)) {
        result.push({
          id: this.str(rs, idCol),
          name: this.str(rs, nameCol),
          sortOrder: this.lng(rs, sortCol),
        });
      }
    } finally {
      this.closeRs(rs);
    }
    return result;
  }

  async upsertGroup(group: FeedGroup, accountId: string): Promise<void> {
    if (isAccountDeleted(accountId)) {
      return;
    }
    await this.exec(
      `INSERT OR REPLACE INTO feed_group (id, account_id, name, sort_order) VALUES (?, ?, ?, ?)`,
      [group.id, accountId, group.name, group.sortOrder]
    );
  }

  async upsertGroups(groups: FeedGroup[], accountId: string): Promise<void> {
    if (groups.length === 0 || isAccountDeleted(accountId)) {
      return;
    }
    const chunkSize: number = this.chunkSizeFor(4);
    await this.withTransaction(async () => {
      if (isAccountDeleted(accountId)) {
        return;
      }
      for (let i: number = 0; i < groups.length; i += chunkSize) {
        const chunk: FeedGroup[] = groups.slice(i, i + chunkSize);
        const values: string = chunk.map((): string => '(?, ?, ?, ?)').join(', ');
        const args: Array<string | number> = [];
        for (const group of chunk) {
          args.push(group.id, accountId, group.name, group.sortOrder);
        }
        await this.exec(
          `INSERT OR REPLACE INTO feed_group (id, account_id, name, sort_order) VALUES ${values}`,
          args
        );
      }
    });
  }

  /** Prune groups using a lightweight id scan (never recompute group order).
   *  Scan + delete share one transaction so a concurrently restored id cannot
   *  slip into the removal snapshot. */
  async deleteGroupsExcept(accountId: string, keepIds: string[]): Promise<void> {
    const keep: Set<string> = new Set<string>(keepIds);
    await this.withTransaction(async () => {
      const rs = await this.query('SELECT id FROM feed_group WHERE account_id = ?', [accountId]);
      const removed: string[] = [];
      try {
        const idCol: number = this.colIndex(rs, 'id');
        while (this.nextRow(rs)) {
          const id: string = this.str(rs, idCol);
          if (!keep.has(id)) {
            removed.push(id);
          }
        }
      } finally {
        this.closeRs(rs);
      }
      for (const id of removed) {
        await this.exec('DELETE FROM feed_group WHERE id = ?', [id]);
      }
    });
  }

  // -------------------------------- feeds ---------------------------------

  async listFeeds(accountId: string): Promise<Feed[]> {
    // One grouped scan of `article` instead of three correlated subqueries per
    // feed: this runs on every sync batch tick, so the per-feed subqueries made
    // badge refreshes cost O(feeds × articles).
    const sql: string =
      `SELECT f.id, f.title, f.url, f.group_id, f.icon_url, f.sort_order, f.source_title,
              f.paused, f.quiet, f.keep_limit, f.http_user, f.http_pass, f.custom_headers,
              f.last_error, f.last_synced_at, f.etag, f.last_modified, f.content_hash,
              COALESCE(a.unread_count, 0) AS unread_count,
              COALESCE(a.starred_count, 0) AS starred_count
       FROM feed f
       LEFT JOIN (
         SELECT feed_id,
                SUM(CASE WHEN is_read = 0 THEN 1 ELSE 0 END) AS unread_count,
                SUM(CASE WHEN is_starred = 1 THEN 1 ELSE 0 END) AS starred_count,
                MAX(published_at) AS latest_at
         FROM article WHERE account_id = ? GROUP BY feed_id
       ) a ON a.feed_id = f.id
       WHERE f.account_id = ?
       ORDER BY a.latest_at DESC, f.sort_order ASC, f.title ASC`;
    const result: Feed[] = [];
    const rs = await this.query(sql, [accountId, accountId]);
    try {
      const idCol: number = this.colIndex(rs, 'id');
      const titleCol: number = this.colIndex(rs, 'title');
      const urlCol: number = this.colIndex(rs, 'url');
      const groupCol: number = this.colIndex(rs, 'group_id');
      const iconCol: number = this.colIndex(rs, 'icon_url');
      const sortCol: number = this.colIndex(rs, 'sort_order');
      const sourceTitleCol: number = this.colIndex(rs, 'source_title');
      const pausedCol: number = this.colIndex(rs, 'paused');
      const quietCol: number = this.colIndex(rs, 'quiet');
      const keepLimitCol: number = this.colIndex(rs, 'keep_limit');
      const httpUserCol: number = this.colIndex(rs, 'http_user');
      const httpPassCol: number = this.colIndex(rs, 'http_pass');
      const headersCol: number = this.colIndex(rs, 'custom_headers');
      const lastErrorCol: number = this.colIndex(rs, 'last_error');
      const lastSyncedCol: number = this.colIndex(rs, 'last_synced_at');
      const etagCol: number = this.colIndex(rs, 'etag');
      const lastModifiedCol: number = this.colIndex(rs, 'last_modified');
      const contentHashCol: number = this.colIndex(rs, 'content_hash');
      const unreadCol: number = this.colIndex(rs, 'unread_count');
      const starredCol: number = this.colIndex(rs, 'starred_count');
      while (this.nextRow(rs)) {
        result.push({
          id: this.str(rs, idCol),
          title: this.str(rs, titleCol),
          url: this.str(rs, urlCol),
          groupId: this.str(rs, groupCol),
          iconUrl: this.str(rs, iconCol),
          sortOrder: this.lng(rs, sortCol),
          unreadCount: this.lng(rs, unreadCol),
          starredCount: this.lng(rs, starredCol),
          sourceTitle: this.str(rs, sourceTitleCol),
          paused: this.lng(rs, pausedCol) === 1,
          quiet: this.lng(rs, quietCol) === 1,
          keepLimit: this.lng(rs, keepLimitCol),
          httpUser: this.str(rs, httpUserCol),
          httpPass: this.str(rs, httpPassCol),
          customHeaders: this.str(rs, headersCol),
          lastError: this.str(rs, lastErrorCol),
          lastSyncedAt: this.lng(rs, lastSyncedCol),
          etag: this.str(rs, etagCol),
          lastModified: this.str(rs, lastModifiedCol),
          contentHash: this.str(rs, contentHashCol),
        });
      }
    } finally {
      this.closeRs(rs);
    }
    return result;
  }

  /** Single feed row WITH its advanced settings and persisted sync state. */
  private readonly feedRowColumns: string =
    `id, title, url, group_id, icon_url, sort_order, source_title, paused, quiet, keep_limit,
     http_user, http_pass, custom_headers, last_error, last_synced_at, etag, last_modified,
     content_hash`;

  private readFeedRow(rs: relationalStore.ResultSet, unreadCount: number, starredCount: number): Feed {
    return {
      id: this.str(rs, this.colIndex(rs, 'id')),
      title: this.str(rs, this.colIndex(rs, 'title')),
      url: this.str(rs, this.colIndex(rs, 'url')),
      groupId: this.str(rs, this.colIndex(rs, 'group_id')),
      iconUrl: this.str(rs, this.colIndex(rs, 'icon_url')),
      sortOrder: this.lng(rs, this.colIndex(rs, 'sort_order')),
      unreadCount: unreadCount,
      starredCount: starredCount,
      sourceTitle: this.str(rs, this.colIndex(rs, 'source_title')),
      paused: this.lng(rs, this.colIndex(rs, 'paused')) === 1,
      quiet: this.lng(rs, this.colIndex(rs, 'quiet')) === 1,
      keepLimit: this.lng(rs, this.colIndex(rs, 'keep_limit')),
      httpUser: this.str(rs, this.colIndex(rs, 'http_user')),
      httpPass: this.str(rs, this.colIndex(rs, 'http_pass')),
      customHeaders: this.str(rs, this.colIndex(rs, 'custom_headers')),
      lastError: this.str(rs, this.colIndex(rs, 'last_error')),
      lastSyncedAt: this.lng(rs, this.colIndex(rs, 'last_synced_at')),
      etag: this.str(rs, this.colIndex(rs, 'etag')),
      lastModified: this.str(rs, this.colIndex(rs, 'last_modified')),
      contentHash: this.str(rs, this.colIndex(rs, 'content_hash')),
    };
  }

  /** Single feed row; used by the reader to resolve its source icon. */
  async getFeedById(id: string): Promise<Feed | undefined> {
    const rs = await this.query(
      `SELECT ${this.feedRowColumns} FROM feed WHERE id = ? LIMIT 1`,
      [id]
    );
    try {
      if (this.nextRow(rs)) {
        return this.readFeedRow(rs, 0, 0);
      }
    } finally {
      this.closeRs(rs);
    }
    return undefined;
  }

  async getFeedByUrl(accountId: string, url: string): Promise<Feed | undefined> {
    const rs = await this.query(
      `SELECT ${this.feedRowColumns} FROM feed WHERE account_id = ? AND url = ? LIMIT 1`,
      [accountId, url]
    );
    try {
      if (this.nextRow(rs)) {
        return this.readFeedRow(rs, 0, 0);
      }
    } finally {
      this.closeRs(rs);
    }
    return undefined;
  }

  async upsertFeed(feed: Feed, accountId: string): Promise<void> {
    if (isAccountDeleted(accountId)) {
      return;
    }
    // Upsert only the identity/display columns: an INSERT OR REPLACE would
    // delete + re-insert the row and reset the per-feed settings/checkpoint
    // columns (paused, keep_limit, etag, last_synced_at, …) on every sync.
    await this.exec(
      `INSERT INTO feed (id, account_id, title, url, group_id, icon_url, sort_order, source_title)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(id) DO UPDATE SET
         account_id = excluded.account_id, title = excluded.title, url = excluded.url,
         group_id = excluded.group_id, icon_url = excluded.icon_url,
         sort_order = excluded.sort_order, source_title = excluded.source_title`,
      [feed.id, accountId, feed.title, feed.url, feed.groupId, feed.iconUrl, feed.sortOrder,
        feed.sourceTitle ?? '']
    );
  }

  /** Batch metadata writes: one transaction + multi-row statements instead of
   *  one auto-committed write per feed during every sync. */
  async upsertFeeds(feeds: Feed[], accountId: string): Promise<void> {
    if (feeds.length === 0 || isAccountDeleted(accountId)) {
      return;
    }
    const chunkSize: number = this.chunkSizeFor(8);
    await this.withTransaction(async () => {
      if (isAccountDeleted(accountId)) {
        return;
      }
      for (let i: number = 0; i < feeds.length; i += chunkSize) {
        const chunk: Feed[] = feeds.slice(i, i + chunkSize);
        const values: string = chunk.map((): string => '(?, ?, ?, ?, ?, ?, ?, ?)').join(', ');
        const args: Array<string | number> = [];
        for (const feed of chunk) {
          args.push(
            feed.id, accountId, feed.title, feed.url, feed.groupId, feed.iconUrl, feed.sortOrder,
            feed.sourceTitle ?? ''
          );
        }
        await this.exec(
          `INSERT INTO feed (id, account_id, title, url, group_id, icon_url, sort_order, source_title)
           VALUES ${values}
           ON CONFLICT(id) DO UPDATE SET
             account_id = excluded.account_id, title = excluded.title, url = excluded.url,
             group_id = excluded.group_id, icon_url = excluded.icon_url,
             sort_order = excluded.sort_order, source_title = excluded.source_title`,
          args
        );
      }
    });
  }

  /** Bulk OPML import: group inserts + feed existence checks + feed inserts
   *  inside ONE transaction. The old per-row loop paid a transaction per feed
   *  (plus one per group), so a 500-feed OPML made ~1000 serial DB round trips
   *  (no progress, long `isSaving`). URLs already subscribed are skipped (same
   *  first-wins rule); returns ONLY the feeds that were actually added, so the
   *  caller can mark those (and only those) as loading — a skipped candidate
   *  has no DB row and its mark would never settle. */
  async importOpmlRows(groups: FeedGroup[], feeds: Feed[], accountId: string): Promise<Feed[]> {
    const added: Feed[] = [];
    if ((groups.length === 0 && feeds.length === 0) || isAccountDeleted(accountId)) {
      return added;
    }
    await this.withTransaction(async () => {
      if (isAccountDeleted(accountId)) {
        return;
      }
      // Load existing URLs once instead of one SELECT per imported feed.
      const existingUrls: Set<string> = new Set<string>();
      const urlRs = await this.query('SELECT url FROM feed WHERE account_id = ?', [accountId]);
      try {
        const urlCol: number = this.colIndex(urlRs, 'url');
        while (this.nextRow(urlRs)) {
          existingUrls.add(this.str(urlRs, urlCol));
        }
      } finally {
        this.closeRs(urlRs);
      }
      for (const group of groups) {
        await this.exec(
          `INSERT OR REPLACE INTO feed_group (id, account_id, name, sort_order) VALUES (?, ?, ?, ?)`,
          [group.id, accountId, group.name, group.sortOrder]
        );
      }
      for (const feed of feeds) {
        if (existingUrls.has(feed.url)) {
          continue;
        }
        existingUrls.add(feed.url);
        await this.exec(
          `INSERT OR REPLACE INTO feed (id, account_id, title, url, group_id, icon_url, sort_order)
           VALUES (?, ?, ?, ?, ?, ?, ?)`,
          [feed.id, accountId, feed.title, feed.url, feed.groupId, feed.iconUrl, feed.sortOrder]
        );
        added.push(feed);
      }
    });
    return added;
  }

  /** Feed ids of one account (account deletion cleanup). */
  async listFeedIds(accountId: string): Promise<string[]> {
    const ids: string[] = [];
    const rs = await this.query('SELECT id FROM feed WHERE account_id = ?', [accountId]);
    try {
      const idCol: number = this.colIndex(rs, 'id');
      while (this.nextRow(rs)) {
        ids.push(this.str(rs, idCol));
      }
    } finally {
      this.closeRs(rs);
    }
    return ids;
  }

  async deleteFeedById(id: string): Promise<void> {
    await this.withTransaction(async () => {
      await this.exec('DELETE FROM article WHERE feed_id = ?', [id]);
      await this.exec('DELETE FROM feed WHERE id = ?', [id]);
    });
  }

  /** Unsubscribe a local feed while keeping the user's starred articles.
   *  Unstarred articles and the feed row are removed; starred rows stay in the
   *  database (their feed_id becomes a dangling reference, harmless because
   *  feed-scoped queries resolve through the feed table) so the Starred tab
   *  keeps showing them. */
  async deleteFeedKeepingStarred(feedId: string): Promise<void> {
    await this.withTransaction(async (): Promise<void> => {
      await this.exec('DELETE FROM article WHERE feed_id = ? AND is_starred = 0', [feedId]);
      await this.exec('DELETE FROM feed WHERE id = ?', [feedId]);
    });
  }

  /** Prune feeds using an id-only scan (not listFeeds' whole-table aggregate).
   *  Scan + delete share one transaction to avoid racing a concurrent restore. */
  async deleteFeedsExcept(accountId: string, keepIds: string[]): Promise<void> {
    const keep: Set<string> = new Set<string>(keepIds);
    await this.withTransaction(async () => {
      const rs = await this.query('SELECT id FROM feed WHERE account_id = ?', [accountId]);
      const removed: string[] = [];
      try {
        const idCol: number = this.colIndex(rs, 'id');
        while (this.nextRow(rs)) {
          const id: string = this.str(rs, idCol);
          if (!keep.has(id)) {
            removed.push(id);
          }
        }
      } finally {
        this.closeRs(rs);
      }
      for (const id of removed) {
        await this.exec('DELETE FROM article WHERE feed_id = ?', [id]);
        await this.exec('DELETE FROM feed WHERE id = ?', [id]);
      }
    });
  }

  // ---------------------- feed settings & sync state -----------------------

  /** Persist the per-feed advanced settings edited in FeedEditDialog. The
   *  password / headers arguments are vault markers, never plaintext. */
  async updateFeedSettings(
    feedId: string, paused: boolean, quiet: boolean, keepLimit: number,
    httpUser: string, httpPassMarker: string, headersMarker: string
  ): Promise<void> {
    await this.exec(
      `UPDATE feed SET paused = ?, quiet = ?, keep_limit = ?, http_user = ?, http_pass = ?,
         custom_headers = ? WHERE id = ?`,
      [paused ? 1 : 0, quiet ? 1 : 0, keepLimit, httpUser, httpPassMarker, headersMarker, feedId]
    );
  }

  /** Record a successful fetch / 304 / unchanged-hash sync: store the new
   *  validators and timestamp, clear the previous error. */
  async updateFeedFetchSuccess(
    feedId: string, etag: string, lastModified: string, contentHash: string, syncedAt: number
  ): Promise<void> {
    await this.exec(
      `UPDATE feed SET etag = ?, last_modified = ?, content_hash = ?, last_synced_at = ?,
         last_error = '' WHERE id = ?`,
      [etag, lastModified, contentHash, syncedAt, feedId]
    );
  }

  /** Record a failed fetch for one feed (the previous last_synced_at stays so
   *  the UI can still say when it last succeeded). */
  async updateFeedSyncError(feedId: string, error: string): Promise<void> {
    await this.exec('UPDATE feed SET last_error = ? WHERE id = ?', [error.substring(0, 300), feedId]);
  }

  /** Remote protocols sync the whole account in one request: stamp every feed
   *  of the account and clear any previous error on success. */
  async markFeedsSynced(accountId: string, syncedAt: number): Promise<void> {
    await this.exec(
      "UPDATE feed SET last_synced_at = ?, last_error = '' WHERE account_id = ?",
      [syncedAt, accountId]
    );
  }

  async markFeedsSyncError(accountId: string, error: string): Promise<void> {
    await this.exec(
      'UPDATE feed SET last_error = ? WHERE account_id = ?',
      [error.substring(0, 300), accountId]
    );
  }

  /** Per-feed retention: delete read + unstarred articles beyond the newest
   *  `keepLimit` rows of that feed. Unread and starred articles are kept. */
  async trimFeedArticles(feedId: string, keepLimit: number): Promise<void> {
    if (keepLimit <= 0) {
      return;
    }
    await this.withTransaction(async (): Promise<void> => {
      await this.exec(
        `DELETE FROM article WHERE feed_id = ? AND is_read = 1 AND is_starred = 0
           AND id NOT IN (
             SELECT id FROM article WHERE feed_id = ?
             ORDER BY published_at DESC, id DESC LIMIT ?
           )`,
        [feedId, feedId, keepLimit]
      );
    });
  }

  /** Apply every feed's keep_limit after a sync (all protocols). */
  async trimAccountFeedArticles(accountId: string): Promise<void> {
    const rs = await this.query(
      'SELECT id, keep_limit FROM feed WHERE account_id = ? AND keep_limit > 0', [accountId]);
    const targets: FeedLimitTarget[] = [];
    try {
      const idCol: number = this.colIndex(rs, 'id');
      const limitCol: number = this.colIndex(rs, 'keep_limit');
      while (this.nextRow(rs)) {
        targets.push({ id: this.str(rs, idCol), limit: this.lng(rs, limitCol) });
      }
    } finally {
      this.closeRs(rs);
    }
    for (const target of targets) {
      await this.trimFeedArticles(target.id, target.limit);
    }
  }

  // ------------------------------ filter rules -----------------------------

  async listFilterRules(accountId: string): Promise<FilterRule[]> {
    const result: FilterRule[] = [];
    const rs = await this.query(
      `SELECT id, feed_id, field, match_mode, pattern, action, enabled
       FROM filter_rule WHERE account_id = ? ORDER BY rowid ASC`,
      [accountId]
    );
    try {
      const idCol: number = this.colIndex(rs, 'id');
      const feedCol: number = this.colIndex(rs, 'feed_id');
      const fieldCol: number = this.colIndex(rs, 'field');
      const matchCol: number = this.colIndex(rs, 'match_mode');
      const patternCol: number = this.colIndex(rs, 'pattern');
      const actionCol: number = this.colIndex(rs, 'action');
      const enabledCol: number = this.colIndex(rs, 'enabled');
      while (this.nextRow(rs)) {
        result.push({
          id: this.str(rs, idCol),
          feedId: this.str(rs, feedCol),
          field: this.lng(rs, fieldCol),
          matchMode: this.lng(rs, matchCol),
          pattern: this.str(rs, patternCol),
          action: this.lng(rs, actionCol),
          enabled: this.lng(rs, enabledCol) === 1,
        });
      }
    } finally {
      this.closeRs(rs);
    }
    return result;
  }

  async upsertFilterRule(rule: FilterRule, accountId: string): Promise<void> {
    if (isAccountDeleted(accountId)) {
      return;
    }
    await this.exec(
      `INSERT INTO filter_rule (id, account_id, feed_id, field, match_mode, pattern, action, enabled)
       VALUES (?, ?, ?, ?, ?, ?, ?, ?)
       ON CONFLICT(id) DO UPDATE SET
         feed_id = excluded.feed_id, field = excluded.field, match_mode = excluded.match_mode,
         pattern = excluded.pattern, action = excluded.action, enabled = excluded.enabled`,
      [rule.id, accountId, rule.feedId, rule.field, rule.matchMode, rule.pattern, rule.action,
        rule.enabled ? 1 : 0]
    );
  }

  async deleteFilterRule(id: string): Promise<void> {
    await this.exec('DELETE FROM filter_rule WHERE id = ?', [id]);
  }

  /** Re-apply the account's rules to articles already stored (used right
   *  after a rule is saved/toggled/deleted so the change is visible at once).
   *  Read-only rows are never touched; a hidden match deletes only unstarred
   *  rows (starred articles stay reachable in the Starred tab). */
  async applyFilterRulesToExisting(accountId: string): Promise<FilterApplyCounts> {
    const counts: FilterApplyCounts = { read: 0, starred: 0, hidden: 0 };
    if (isAccountDeleted(accountId)) {
      return counts;
    }
    const rules: FilterRule[] = await this.listFilterRules(accountId);
    if (rules.length === 0) {
      return counts;
    }
    const rows: Article[] = [];
    const rs = await this.query(
      `SELECT a.id, a.feed_id, a.feed_title, a.title, a.author, a.link,
              a.summary, a.content, a.full_content, a.image_url, a.published_at,
              a.is_read, a.is_starred
       FROM article a WHERE a.account_id = ? AND (a.is_read = 0 OR a.is_starred = 0)`,
      [accountId]
    );
    try {
      const cols: ArticleColumns = this.articleColumns(rs);
      while (this.nextRow(rs)) {
        rows.push(this.readArticle(rs, cols));
      }
    } finally {
      this.closeRs(rs);
    }
    if (rows.length === 0) {
      return counts;
    }
    await this.withTransaction(async (): Promise<void> => {
      if (isAccountDeleted(accountId)) {
        return;
      }
      for (const article of rows) {
        const outcome: FilterOutcome = evaluateFilterRules(article, rules);
        if (outcome.hidden) {
          if (!article.isStarred) {
            await this.exec('DELETE FROM article WHERE id = ?', [article.id]);
            counts.hidden += 1;
          }
        } else {
          if (outcome.markRead && !article.isRead) {
            await this.exec('UPDATE article SET is_read = 1 WHERE id = ?', [article.id]);
            counts.read += 1;
          }
          if (outcome.star && !article.isStarred) {
            await this.exec('UPDATE article SET is_starred = 1 WHERE id = ?', [article.id]);
            counts.starred += 1;
          }
        }
      }
    });
    return counts;
  }

  // ------------------------------ articles --------------------------------

  /** Extend a WHERE clause with pending local ids. negate=false appends an OR
   *  (caller wraps it in parentheses); negate=true excludes locally-reverted
   *  rows that the DB still reports as matching the filter. */
  private appendPendingIds(
    sql: string, args: Array<string | number>, ids: string[], negate: boolean
  ): string {
    if (ids.length === 0) {
      return sql;
    }
    const marks: string[] = [];
    for (const id of ids) {
      marks.push('?');
      args.push(id);
    }
    return sql + (negate
      ? ` AND a.id NOT IN (${marks.join(',')})`
      : ` OR a.id IN (${marks.join(',')})`);
  }

  /** Feed/group scope fragments shared by every scoped article query (six
   *  call sites used to hand-splice these). Appends to `sql`, pushes bindings
   *  onto `args` and returns the extended SQL. `prefix` is the table alias
   *  ('a.' for aliased queries). */
  private appendFeedGroupScope(
    sql: string, args: Array<string | number>,
    feedId: string, groupId: string, prefix: string = ''
  ): string {
    if (feedId.length > 0) {
      sql += ` AND ${prefix}feed_id = ?`;
      args.push(feedId);
    }
    if (groupId.length > 0) {
      sql += ` AND ${prefix}feed_id IN (SELECT id FROM feed WHERE group_id = ?)`;
      args.push(groupId);
    }
    return sql;
  }

  /** Android pullArticles: scope × filter, with optional ascending sort and search.
   *  A cursor turns paging into a keyset query instead of re-reading the whole
   *  prefix with an ever-growing LIMIT. */
  async listArticles(
    accountId: string, feedId: string, filter: string, limit: number,
    groupId?: string, sortAscending?: boolean, searchContent?: string,
    lightweight: boolean = false, pending?: PendingFilterIds, cursor?: ArticleCursor
  ): Promise<Article[]> {
    // The article list only renders title/summary/metadata. Reading `content`
    // and `full_content` here would marshal every article's full HTML body into
    // memory just to show a row — the main cause of the stutter when switching
    // to the "all" filter (up to 500 bodies at once). Those columns are loaded
    // on demand by getArticle / the prefetcher instead.
    const columns: string = lightweight
      ? `a.id, a.feed_id, a.feed_title, a.title, a.author, a.link,
              a.summary, a.image_url, a.published_at, a.is_read, a.is_starred`
      : `a.id, a.feed_id, a.feed_title, a.title, a.author, a.link,
              a.summary, a.content, a.full_content, a.image_url, a.published_at, a.is_read, a.is_starred`;
    let sql: string = `SELECT ${columns} FROM article a WHERE a.account_id = ?`;
    const args: Array<string | number> = [accountId];
    sql = this.appendFeedGroupScope(sql, args, feedId, groupId ?? '', 'a.');
    if (filter === 'unread') {
      // Pending local changes must be visible before their delayed DB commit,
      // otherwise the count (DB + delta) and the filtered list disagree.
      sql += ' AND (a.is_read = 0';
      if (pending) {
        sql = this.appendPendingIds(sql, args, pending.unreadIds, false);
      }
      sql += ')';
      if (pending) {
        sql = this.appendPendingIds(sql, args, pending.readIds, true);
      }
    } else if (filter === 'starred') {
      sql += ' AND (a.is_starred = 1';
      if (pending) {
        sql = this.appendPendingIds(sql, args, pending.starredIds, false);
      }
      sql += ')';
      if (pending) {
        sql = this.appendPendingIds(sql, args, pending.unstarredIds, true);
      }
    }
    if (searchContent && searchContent.length > 0) {
      sql += ' AND (a.title LIKE ? OR a.summary LIKE ? OR a.content LIKE ?)';
      const pattern: string = `%${searchContent}%`;
      args.push(pattern, pattern, pattern);
    }
    // Keyset pagination: only rows strictly after the previous page's last row.
    // The composite (published_at, id) predicate matches the ORDER BY and can
    // use the covering index, so scrolling never re-reads the whole prefix.
    if (cursor !== undefined) {
      sql += sortAscending
        ? ' AND (a.published_at > ? OR (a.published_at = ? AND a.id > ?))'
        : ' AND (a.published_at < ? OR (a.published_at = ? AND a.id < ?))';
      args.push(cursor.publishedAt, cursor.publishedAt, cursor.id);
    }
    // Secondary key on id keeps ordering deterministic when several articles
    // share the same published_at.
    sql += sortAscending
      ? ' ORDER BY a.published_at ASC, a.id ASC LIMIT ?'
      : ' ORDER BY a.published_at DESC, a.id DESC LIMIT ?';
    args.push(limit);

    const result: Article[] = [];
    const rs = await this.query(sql, args);
    try {
      // Resolve column offsets once per query: doing it per row costs a
      // try/catch + string lookup for every one of the 13 columns.
      const cols: ArticleColumns = this.articleColumns(rs, !lightweight);
      while (this.nextRow(rs)) {
        result.push(this.readArticle(rs, cols, !lightweight));
      }
    } finally {
      this.closeRs(rs);
    }
    return result;
  }

  async listArticleIdsForFeed(accountId: string, feedId: string): Promise<string[]> {
    const rs = await this.query(
      'SELECT id FROM article WHERE account_id = ? AND feed_id = ? ORDER BY published_at DESC',
      [accountId, feedId]
    );
    const ids: string[] = [];
    try {
      while (this.nextRow(rs)) {
        ids.push(this.str(rs, this.colIndex(rs, 'id')));
      }
    } finally {
      this.closeRs(rs);
    }
    return ids;
  }

  async getArticle(id: string): Promise<Article | undefined> {
    const rs = await this.query(
      `SELECT a.id, a.feed_id, a.feed_title, a.title, a.author, a.link,
              a.summary, a.content, a.full_content, a.image_url, a.published_at, a.is_read, a.is_starred
       FROM article a WHERE a.id = ? LIMIT 1`,
      [id]
    );
    try {
      if (this.nextRow(rs)) {
        return this.readArticle(rs, this.articleColumns(rs));
      }
    } finally {
      this.closeRs(rs);
    }
    return undefined;
  }

  /** Same as getArticle without the HTML bodies; for callers that only need
   *  metadata (remote id, title, link). Avoids marshalling a full body. */
  async getArticleMeta(id: string): Promise<Article | undefined> {
    const rs = await this.query(
      `SELECT a.id, a.feed_id, a.feed_title, a.title, a.author, a.link,
              a.summary, a.image_url, a.published_at, a.is_read, a.is_starred
       FROM article a WHERE a.id = ? LIMIT 1`,
      [id]
    );
    try {
      if (this.nextRow(rs)) {
        return this.readArticle(rs, this.articleColumns(rs, false), false);
      }
    } finally {
      this.closeRs(rs);
    }
    return undefined;
  }

  private articleColumns(rs: relationalStore.ResultSet, includeBody: boolean = true): ArticleColumns {
    return {
      id: this.colIndex(rs, 'id'),
      feedId: this.colIndex(rs, 'feed_id'),
      feedTitle: this.colIndex(rs, 'feed_title'),
      title: this.colIndex(rs, 'title'),
      author: this.colIndex(rs, 'author'),
      link: this.colIndex(rs, 'link'),
      summary: this.colIndex(rs, 'summary'),
      content: includeBody ? this.colIndex(rs, 'content') : -1,
      fullContent: includeBody ? this.colIndex(rs, 'full_content') : -1,
      imageUrl: this.colIndex(rs, 'image_url'),
      publishedAt: this.colIndex(rs, 'published_at'),
      isRead: this.colIndex(rs, 'is_read'),
      isStarred: this.colIndex(rs, 'is_starred'),
    };
  }

  private readArticle(rs: relationalStore.ResultSet, cols: ArticleColumns, includeBody: boolean = true): Article {
    return {
      id: this.str(rs, cols.id),
      feedId: this.str(rs, cols.feedId),
      feedTitle: this.str(rs, cols.feedTitle),
      title: this.str(rs, cols.title),
      author: this.str(rs, cols.author),
      link: this.str(rs, cols.link),
      summary: this.str(rs, cols.summary),
      content: includeBody && cols.content >= 0 ? this.str(rs, cols.content) : '',
      fullContent: includeBody && cols.fullContent >= 0 ? this.str(rs, cols.fullContent) : '',
      imageUrl: this.str(rs, cols.imageUrl),
      publishedAt: this.lng(rs, cols.publishedAt),
      isRead: this.lng(rs, cols.isRead) === 1,
      isStarred: this.lng(rs, cols.isStarred) === 1,
    };
  }

  /** Returns the number of articles written. Runs as one transaction: the
   *  previous per-row commit cost one disk sync per article, which dominated
   *  large batch inserts (100-500 rows per sync batch). */
  async insertArticles(articles: Article[], accountId: string, ignoreExisting: boolean = false): Promise<number> {
    if (articles.length === 0) {
      return 0;
    }
    // Reject writes for an account deleted mid-sync (see AccountTombstones).
    // Checked again INSIDE the serialized transaction below, where it is
    // ordered against deleteAccount's transaction body.
    if (isAccountDeleted(accountId)) {
      return 0;
    }
    // Lightweight filter rules run on the way into the DB, so every protocol
    // (local, GReader/FreshRSS, Miniflux, Fever) obeys them. A hidden match is
    // simply never inserted; mark-read / star become the initial row state.
    let effective: Article[] = articles;
    const rules: FilterRule[] = await this.listFilterRules(accountId);
    if (rules.length > 0) {
      const kept: Article[] = [];
      for (const candidate of articles) {
        const outcome: FilterOutcome = evaluateFilterRules(candidate, rules);
        if (outcome.hidden) {
          continue;
        }
        if (outcome.markRead) {
          candidate.isRead = true;
        }
        if (outcome.star) {
          candidate.isStarred = true;
        }
        kept.push(candidate);
      }
      effective = kept;
      if (effective.length === 0) {
        return 0;
      }
    }
    // Local subscriptions must not overwrite existing rows: Android's
    // insertListIfNotExist filters out links already in the DB, otherwise a
    // re-sync would reset is_read/is_starred and clear full_content (forcing a
    // re-fetch from the origin on every sync). Remote services insert only
    // id-difference sets, so they keep REPLACE to mirror ArticleDao.insert.
    const conflict: string = ignoreExisting ? 'IGNORE' : 'REPLACE';
    const columns: string =
      '(id, account_id, feed_id, feed_title, title, author, link, summary, content, full_content,' +
      ' image_url, published_at, is_read, is_starred)';
    const rowSql: string = '(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)';
    // 14 bind variables per row; derived to stay below SQLite's variable limit.
    const chunkSize: number = this.chunkSizeFor(14);
    let inserted: number = 0;
    await this.withTransaction(async () => {
      // Re-check at execution time: deleteAccount queues its own transaction on
      // the same chain, so if the delete was enqueued first its tombstone is
      // already visible here and the (now orphan) rows are not written.
      if (isAccountDeleted(accountId)) {
        return;
      }
      for (let i: number = 0; i < effective.length; i += chunkSize) {
        let chunk: Article[] = effective.slice(i, i + chunkSize);
        if (ignoreExisting) {
          // INSERT OR IGNORE would still report these as inserted. Filter them
          // out so the returned count reflects genuinely new rows.
          const ids: string[] = chunk.map((a: Article): string => a.id);
          const holes: string = ids.map((): string => '?').join(',');
          const rs = await this.query(`SELECT id FROM article WHERE id IN (${holes})`, ids);
          const existing: Set<string> = new Set<string>();
          try {
            while (this.nextRow(rs)) {
              existing.add(this.str(rs, this.colIndex(rs, 'id')));
            }
          } finally {
            this.closeRs(rs);
          }
          chunk = chunk.filter((a: Article): boolean => !existing.has(a.id));
        }
        if (chunk.length === 0) {
          continue;
        }
        const values: string = chunk.map((): string => rowSql).join(',');
        const args: Array<string | number> = [];
        for (const article of chunk) {
          args.push(
            article.id, accountId, article.feedId, article.feedTitle, article.title,
            article.author, article.link, article.summary, article.content, article.fullContent,
            article.imageUrl, article.publishedAt,
            article.isRead ? 1 : 0, article.isStarred ? 1 : 0,
          );
        }
        await this.exec(`INSERT OR ${conflict} INTO article ${columns} VALUES ${values}`, args);
        inserted += chunk.length;
      }
    });
    return inserted;
  }

  /** Refresh parsed fields of existing local-feed articles in place. Title,
   *  body and metadata follow the feed when it corrects them, while read and
   *  starred state plus any cached full content are preserved. Rows whose
   *  fields are unchanged are skipped by the WHERE predicate (no write). */
  async updateLocalArticlesInPlace(articles: Article[], accountId: string): Promise<void> {
    if (articles.length === 0 || isAccountDeleted(accountId)) {
      return;
    }
    await this.withTransaction(async () => {
      if (isAccountDeleted(accountId)) {
        return;
      }
      for (const article of articles) {
        await this.exec(
          `UPDATE article SET feed_title = ?, title = ?, author = ?, link = ?, summary = ?,
             content = ?, image_url = ?, published_at = ?
           WHERE id = ? AND account_id = ?
             AND (feed_title <> ? OR title <> ? OR author <> ? OR link <> ? OR summary <> ?
               OR content <> ? OR image_url <> ? OR published_at <> ?)`,
          [
            article.feedTitle, article.title, article.author, article.link, article.summary,
            article.content, article.imageUrl, article.publishedAt,
            article.id, accountId,
            article.feedTitle, article.title, article.author, article.link, article.summary,
            article.content, article.imageUrl, article.publishedAt,
          ]
        );
      }
    });
  }

  /** Ids among `ids` whose server body is missing. One filtered IN query, so
   *  bodies that are already cached are never marshalled out of the DB (the
   *  prefetcher used to do a full-row getArticle per id). Chunked to stay
   *  under SQLite's bound-parameter limit. */
  async listIdsMissingContent(ids: string[]): Promise<string[]> {
    const result: string[] = [];
    const CHUNK: number = 400;
    for (let start: number = 0; start < ids.length; start += CHUNK) {
      const slice: string[] = ids.slice(start, start + CHUNK);
      const marks: string = slice.map((): string => '?').join(',');
      const rs = await this.query(
        `SELECT id FROM article WHERE id IN (${marks}) AND content = ''`, slice);
      try {
        while (this.nextRow(rs)) {
          result.push(this.str(rs, 0));
        }
      } finally {
        this.closeRs(rs);
      }
    }
    return result;
  }

  async updateArticleContent(id: string, content: string): Promise<void> {
    await this.exec('UPDATE article SET content = ? WHERE id = ?', [content, id]);
  }

  /** Batch body writes inside ONE transaction so prefetch/reader backfill no
   *  longer pays one SQLite commit per article. */
  async updateArticleContents(updates: ArticleContentUpdate[]): Promise<void> {
    if (updates.length === 0) {
      return;
    }
    await this.withTransaction(async () => {
      for (const update of updates) {
        await this.exec('UPDATE article SET content = ? WHERE id = ?', [update.content, update.id]);
      }
    });
  }

  async updateArticleFullContent(id: string, content: string): Promise<void> {
    await this.exec('UPDATE article SET full_content = ? WHERE id = ?', [content, id]);
  }

  /** Delete articles older than the given timestamp (ms). Returns the deleted count. */
  async deleteArticlesBefore(timestamp: number, accountId?: string): Promise<number> {
    // Starred and unread articles are kept, matching Android: retention must
    // never remove articles the user explicitly wants to keep.
    const scope: string = accountId === undefined ? '' : ' AND account_id = ?';
    const args: Array<string | number> = accountId === undefined ? [timestamp] : [timestamp, accountId];
    const condition: string =
      `published_at > 0 AND published_at < ? AND is_starred = 0 AND is_read = 1${scope}`;
    const rs = await this.query(
      `SELECT COUNT(*) AS n FROM article WHERE ${condition}`,
      args
    );
    let count: number = 0;
    try {
      if (this.nextRow(rs)) {
        count = this.lng(rs, this.colIndex(rs, 'n'));
      }
    } finally {
      this.closeRs(rs);
    }
    if (count > 0) {
      await this.exec(`DELETE FROM article WHERE ${condition}`, args);
    }
    return count;
  }

  /** Clear full-text bodies. When accountId is given, only that account's
   *  rows are touched (the settings action is account-scoped). */
  async clearFullContent(accountId?: string): Promise<void> {
    if (accountId === undefined || accountId.length === 0) {
      await this.exec("UPDATE article SET full_content = ''");
    } else {
      await this.exec("UPDATE article SET full_content = '' WHERE account_id = ?", [accountId]);
    }
  }

  /** On a fresh install the first articles are committed before remote feed
   *  metadata arrives, so their feed_title is empty. Backfill it once the feed
   *  rows exist. */
  async fillMissingFeedTitles(): Promise<void> {
    await this.exec(
      `UPDATE article SET feed_title = (SELECT f.title FROM feed f WHERE f.id = article.feed_id)
       WHERE feed_title = ''
         AND EXISTS (SELECT 1 FROM feed f WHERE f.id = article.feed_id)`
    );
  }

  /** Debug only: wipe every local article and reset the incremental cursors so
   *  the next sync behaves like a first install (full re-fetch). Kept in the DB
   *  layer so feed/group/account rows survive — only articles and cursors go. */
  async debugClearAllArticles(accountId?: string): Promise<number> {
    const scoped: boolean = accountId !== undefined && accountId.length > 0;
    const where: string = scoped ? ' WHERE account_id = ?' : '';
    const args: Array<string | number> = scoped ? [accountId!] : [];
    const rs = await this.query(`SELECT COUNT(*) AS n FROM article${where}`, args);
    let count: number = 0;
    try {
      if (this.nextRow(rs)) {
        count = this.lng(rs, this.colIndex(rs, 'n'));
      }
    } finally {
      this.closeRs(rs);
    }
    // `article` is scoped by account_id, but the `account` table's key is `id`.
    // Without the different predicate this UPDATE throws after the DELETE,
    // so the UI never receives the clear tick and keeps showing stale rows.
    await this.withTransaction(async () => {
      await this.exec(`DELETE FROM article${where}`, args);
      const accountPredicate: string = scoped ? ' WHERE id = ?' : '';
      await this.exec(
        `UPDATE account SET update_at = 0, last_article_id = NULL${accountPredicate}`, args
      );
    });
    return count;
  }

  async setArticleRead(id: string, read: boolean): Promise<void> {
    await this.exec('UPDATE article SET is_read = ? WHERE id = ?', [read ? 1 : 0, id]);
  }

  async setArticleStarred(id: string, starred: boolean): Promise<void> {
    await this.exec('UPDATE article SET is_starred = ? WHERE id = ?', [starred ? 1 : 0, id]);
  }

  async setStates(ids: string[], read?: boolean, starred?: boolean): Promise<void> {
    if (ids.length === 0) {
      return;
    }
    // One UPDATE per 500 ids instead of one per id. Remote reconciliation can
    // pass tens of thousands of ids in a single call, which previously meant
    // tens of thousands of round-trips to the RDB thread.
    await this.withTransaction(async () => {
      if (read !== undefined) {
        await this.updateStateInChunks(ids, 'is_read', read ? 1 : 0);
      }
      if (starred !== undefined) {
        await this.updateStateInChunks(ids, 'is_starred', starred ? 1 : 0);
      }
    });
  }

  private async updateStateInChunks(ids: string[], column: string, value: number): Promise<void> {
    for (let start = 0; start < ids.length; start += STATE_UPDATE_CHUNK) {
      const end: number = Math.min(start + STATE_UPDATE_CHUNK, ids.length);
      let placeholders: string = '';
      const args: Array<relationalStore.ValueType> = [value];
      for (let i = start; i < end; i++) {
        placeholders += placeholders.length === 0 ? '?' : ',?';
        args.push(ids[i]);
      }
      await this.exec(
        `UPDATE article SET ${column} = ? WHERE id IN (${placeholders})`, args
      );
    }
  }

  /** Apply the four remote-reconciliation groups (read/unread/star/unstar)
   *  from a state diff in one call. Converges the three sync services'
   *  identical setStates tails; empty groups are no-ops inside setStates. */
  async applyStateGroups(
    toRead: string[], toUnread: string[], toStar: string[], toUnstar: string[]
  ): Promise<void> {
    await this.setStates(toRead, true, undefined);
    await this.setStates(toUnread, false, undefined);
    await this.setStates(toStar, undefined, true);
    await this.setStates(toUnstar, undefined, false);
  }

  async setStatesByFeed(
    accountId: string, feedId: string, read: boolean, before?: number
  ): Promise<void> {
    const cutoff: string = before !== undefined && before > 0 ? ' AND published_at < ?' : '';
    const args: Array<string | number> = [read ? 1 : 0, accountId, feedId];
    if (before !== undefined && before > 0) {
      args.push(before);
    }
    await this.exec(
      `UPDATE article SET is_read = ? WHERE account_id = ? AND feed_id = ?${cutoff}`, args
    );
  }

  async setStatesByGroup(
    accountId: string, groupId: string, read: boolean, before?: number
  ): Promise<void> {
    const cutoff: string = before !== undefined && before > 0 ? ' AND published_at < ?' : '';
    const args: Array<string | number> = [read ? 1 : 0, accountId, accountId, groupId];
    if (before !== undefined && before > 0) {
      args.push(before);
    }
    await this.exec(
      `UPDATE article SET is_read = ? WHERE account_id = ? AND feed_id IN
       (SELECT id FROM feed WHERE account_id = ? AND group_id = ?)${cutoff}`, args
    );
  }

  // NOTE: a few helpers below (markAllRead/countArticles/updateAccountSyncState
  // callers etc.) are retained deliberately even where the current UI path does
  // not use them; do not remove as part of routine cleanup.
  async markAllRead(accountId: string): Promise<void> {
    await this.setAllRead(accountId, true);
  }

  async setAllRead(accountId: string, read: boolean, before?: number): Promise<void> {
    const cutoff: string = before !== undefined && before > 0 ? ' AND published_at < ?' : '';
    const args: Array<string | number> = [read ? 1 : 0, accountId];
    if (before !== undefined && before > 0) {
      args.push(before);
    }
    await this.exec(
      `UPDATE article SET is_read = ? WHERE account_id = ?${cutoff}`, args
    );
  }

  async countStarredInFeed(feedId: string): Promise<number> {
    const rs = await this.query(
      'SELECT COUNT(*) AS n FROM article WHERE feed_id = ? AND is_starred = 1', [feedId]
    );
    try {
      if (this.nextRow(rs)) return this.lng(rs, this.colIndex(rs, 'n'));
    } finally {
      this.closeRs(rs);
    }
    return 0;
  }

  /** AbstractRssRepository.deleteFeed(feed, onlyDeleteNoStarred = true). */
  async deleteFeedPreservingStarred(feedId: string): Promise<void> {
    // Check + delete in ONE transaction: a concurrent star between the count
    // and the delete used to lose the starred article.
    await this.withTransaction(async (): Promise<void> => {
      if (await this.countStarredInFeed(feedId) > 0) {
        return;
      }
      await this.exec('DELETE FROM article WHERE feed_id = ?', [feedId]);
      await this.exec('DELETE FROM feed WHERE id = ?', [feedId]);
    });
  }

  async countArticles(
    accountId: string, filter: string, feedId?: string, groupId?: string
  ): Promise<number> {
    let sql: string = 'SELECT COUNT(*) AS n FROM article WHERE account_id = ?';
    const args: Array<string | number> = [accountId];
    if (filter === 'unread') {
      sql += ' AND is_read = 0';
    } else if (filter === 'starred') {
      sql += ' AND is_starred = 1';
    }
    sql = this.appendFeedGroupScope(sql, args, feedId ?? '', groupId ?? '');
    const rs = await this.query(sql, args);
    try {
      if (this.nextRow(rs)) return this.lng(rs, this.colIndex(rs, 'n'));
    } finally {
      this.closeRs(rs);
    }
    return 0;
  }

  async countUnread(accountId: string, feedId?: string, groupId?: string): Promise<number> {
    let sql: string = 'SELECT COUNT(*) AS n FROM article WHERE account_id = ? AND is_read = 0';
    const args: Array<string | number> = [accountId];
    sql = this.appendFeedGroupScope(sql, args, feedId ?? '', groupId ?? '');
    const rs = await this.query(sql, args);
    try {
      if (this.nextRow(rs)) {
        return this.lng(rs, this.colIndex(rs, 'n'));
      }
    } finally {
      this.closeRs(rs);
    }
    return 0;
  }

  /** Unread + starred + total for one scope in a single query. The article list
   *  used to issue six separate COUNT queries (scoped and global, three filters
   *  each) on every load and badge refresh. */
  async articleCounts(
    accountId: string, feedId?: string, groupId?: string
  ): Promise<ArticleCounts> {
    let sql: string =
      `SELECT COALESCE(SUM(CASE WHEN is_read = 0 THEN 1 ELSE 0 END), 0) AS unread,
              COALESCE(SUM(CASE WHEN is_starred = 1 THEN 1 ELSE 0 END), 0) AS starred,
              COUNT(*) AS total
       FROM article WHERE account_id = ?`;
    const args: Array<string | number> = [accountId];
    sql = this.appendFeedGroupScope(sql, args, feedId ?? '', groupId ?? '');
    const rs = await this.query(sql, args);
    try {
      if (this.nextRow(rs)) {
        return {
          unread: this.lng(rs, this.colIndex(rs, 'unread')),
          starred: this.lng(rs, this.colIndex(rs, 'starred')),
          total: this.lng(rs, this.colIndex(rs, 'total')),
        };
      }
    } finally {
      this.closeRs(rs);
    }
    return { unread: 0, starred: 0, total: 0 };
  }

  /** Ids only, no article bodies. `markAllRead` used to load up to 100k full
   *  articles (content + full_content) just to collect their ids. */
  async listArticleIds(
    accountId: string, filter: string, feedId?: string, groupId?: string, before?: number
  ): Promise<string[]> {
    let sql: string = 'SELECT id FROM article WHERE account_id = ?';
    const args: Array<string | number> = [accountId];
    if (filter === 'unread') {
      sql += ' AND is_read = 0';
    } else if (filter === 'read') {
      sql += ' AND is_read = 1';
    } else if (filter === 'starred') {
      sql += ' AND is_starred = 1';
    }
    sql = this.appendFeedGroupScope(sql, args, feedId ?? '', groupId ?? '');
    // Only articles published before `before` (for "mark older than N days").
    if (before !== undefined && before > 0) {
      sql += ' AND published_at < ?';
      args.push(before);
    }
    const rs = await this.query(sql, args);
    const ids: string[] = [];
    try {
      const idCol: number = this.colIndex(rs, 'id');
      while (this.nextRow(rs)) {
        ids.push(this.str(rs, idCol));
      }
    } finally {
      this.closeRs(rs);
    }
    return ids;
  }

  /** Id + read/star flags for every local article in one scan. Remote
   *  reconciliation previously ran three separate full-table id queries. */
  async listArticleStates(accountId: string): Promise<ArticleState[]> {
    const rs = await this.query(
      'SELECT id, is_read, is_starred FROM article WHERE account_id = ?',
      [accountId]
    );
    const states: ArticleState[] = [];
    try {
      const idCol: number = this.colIndex(rs, 'id');
      const readCol: number = this.colIndex(rs, 'is_read');
      const starredCol: number = this.colIndex(rs, 'is_starred');
      while (this.nextRow(rs)) {
        states.push({
          id: this.str(rs, idCol),
          isRead: this.lng(rs, readCol) === 1,
          isStarred: this.lng(rs, starredCol) === 1,
        });
      }
    } finally {
      this.closeRs(rs);
    }
    return states;
  }

  /** Previous/next article ids within the same list scope as listArticles,
   *  ordered like it (published_at DESC, id DESC). Reusing the same WHERE
   *  clauses makes prev/next on the global "全部" tab span every feed instead
   *  of being confined to the current article's feed. Two bounded queries
   *  replace loading the whole scope's id list into memory. */
  async neighborArticleIds(
    accountId: string, articleId: string, publishedAt: number,
    feedId: string, filter: string, groupId: string, searchText: string
  ): Promise<ArticleNeighbors> {
    const result: ArticleNeighbors = { previous: '', next: '' };
    let where: string = 'account_id = ?';
    const scopeArgs: Array<string | number> = [accountId];
    where = this.appendFeedGroupScope(where, scopeArgs, feedId, groupId);
    // Unread tab: do NOT filter by is_read. Opening the current article marks it
    // read, and scrolling marks newer rows read; the list keeps those rows in
    // place (grayed out). An is_read=0 filter would exclude them from "previous",
    // breaking pull-to-previous. So unread/All both search the full feed/group scope.
    // Starred tab: DO restrict to is_starred=1 so prev/next stay within the
    // starred list the user is actually viewing (matches Android's list snapshot).
    if (filter === 'starred') {
      where += ' AND is_starred = 1';
    }
    if (searchText.length > 0) {
      where += ' AND (title LIKE ? OR summary LIKE ? OR content LIKE ?)';
      const pattern: string = `%${searchText}%`;
      scopeArgs.push(pattern, pattern, pattern);
    }
    const newer = await this.query(
      `SELECT id FROM article
       WHERE ${where}
         AND (published_at > ? OR (published_at = ? AND id > ?))
       ORDER BY published_at ASC, id ASC LIMIT 1`,
      scopeArgs.concat([publishedAt, publishedAt, articleId])
    );
    try {
      if (this.nextRow(newer)) {
        result.previous = this.str(newer, this.colIndex(newer, 'id'));
      }
    } finally {
      this.closeRs(newer);
    }
    const older = await this.query(
      `SELECT id FROM article
       WHERE ${where}
         AND (published_at < ? OR (published_at = ? AND id < ?))
       ORDER BY published_at DESC, id DESC LIMIT 1`,
      scopeArgs.concat([publishedAt, publishedAt, articleId])
    );
    try {
      if (this.nextRow(older)) {
        result.next = this.str(older, this.colIndex(older, 'id'));
      }
    } finally {
      this.closeRs(older);
    }
    return result;
  }

  /** Remote IDs of local articles, used for remote → local state reconciliation. */
  async listRemoteIds(accountId: string, read?: boolean, starred?: boolean): Promise<string[]> {
    let sql: string = 'SELECT id FROM article WHERE account_id = ?';
    const args: Array<string | number> = [accountId];
    if (read !== undefined) {
      sql += ' AND is_read = ?';
      args.push(read ? 1 : 0);
    }
    if (starred !== undefined) {
      sql += ' AND is_starred = ?';
      args.push(starred ? 1 : 0);
    }
    const rs = await this.query(sql, args);
    const ids: string[] = [];
    try {
      while (this.nextRow(rs)) {
        ids.push(this.str(rs, this.colIndex(rs, 'id')));
      }
    } finally {
      this.closeRs(rs);
    }
    return ids;
  }
}

export const database: ReadYouDatabase = new ReadYouDatabase();
