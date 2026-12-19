/** In-process tombstone set for deleted accounts.
 *
 *  A sync for an account keeps running after the user deletes that account:
 *  the network fetch and the already-read feed list are still in memory, and
 *  its inserts would otherwise re-create feed/article rows for a dead account
 *  id after deleteAccount() has already cleaned them up. Account ids are never
 *  reused (see allocateAccountId), so a tombstoned id may be rejected for the
 *  rest of the process lifetime; insertAccount() clears the mark defensively
 *  for rows purged before an account is (re)created under the same id.
 *
 *  The check is synchronous on purpose: it must be decided at write time, after
 *  the delete, which an awaited "does this account exist" DB query cannot do
 *  without another await boundary. */
const deletedAccountIds: Set<string> = new Set<string>();

export function markAccountDeleted(accountId: string): void {
  if (accountId.length > 0) {
    deletedAccountIds.add(accountId);
  }
}

export function unmarkAccountDeleted(accountId: string): void {
  deletedAccountIds.delete(accountId);
}

export function isAccountDeleted(accountId: string): boolean {
  return accountId.length > 0 && deletedAccountIds.has(accountId);
}

/** Test isolation helper: the marks are process-global by design. */
export function clearAccountTombstones(): void {
  deletedAccountIds.clear();
}
