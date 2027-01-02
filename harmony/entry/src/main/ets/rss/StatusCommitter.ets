/**
 * Minimal write surface the ReadStatusStore needs from the repository.
 *
 * Extracted to break the static import cycle ReadStatusStore ↔ RssRepository:
 * the store used to import the repository singleton directly, while the
 * repository imports the store to flush before reconciliation. The repository
 * implements this interface and injects itself via `readStatusStore.setCommitter`
 * at construction, so the dependency points one way only.
 *
 * Both methods write every submitted id to the DB and return only the ids whose
 * remote edit succeeded (the store relies on that to move failures to its retry
 * queue instead of reverting optimistic marks).
 */
export interface StatusCommitter {
  markReadBatch(articleIds: string[], read: boolean, before?: number): Promise<string[]>;
  markStarredBatch(articleIds: string[], starred: boolean): Promise<string[]>;
  /** Account-explicit variants: pending marks are partitioned by the account
   *  id embedded in `${accountId}$...` so a flush can never route one
   *  account's ids through another account's server connection. */
  markReadBatchForAccount(accountId: string, articleIds: string[], read: boolean): Promise<string[]>;
  markStarredBatchForAccount(accountId: string, articleIds: string[], starred: boolean): Promise<string[]>;
}