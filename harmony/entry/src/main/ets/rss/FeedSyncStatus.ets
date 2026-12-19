import { bumpTick } from '../common/AppTicks';

/** Runtime (per-process) fetch state of a single feed. Local sync fetches feeds
 *  one by one, so the drawer can show a spinner on a feed that is still being
 *  fetched and an error mark on one that failed. Remote protocols sync in one
 *  batch and leave every feed Idle. */
export enum FeedSyncState {
  Idle = 0,
  Loading = 1,
  Failed = 2,
  Ok = 3,
}

const states: Map<string, FeedSyncState> = new Map<string, FeedSyncState>();

export function setFeedSyncState(feedId: string, state: FeedSyncState): void {
  if (feedId.length === 0) {
    return;
  }
  if (states.get(feedId) === state) {
    return;
  }
  states.set(feedId, state);
  bumpTick('feedSyncStateTick');
}

export function feedSyncState(feedId: string): FeedSyncState {
  return states.get(feedId) ?? FeedSyncState.Idle;
}

/** Drop one feed's runtime state (unsubscribe): the row is gone, nothing will
 *  ever settle a Loading mark and the entry would leak until account delete. */
export function clearFeedSyncState(feedId: string): void {
  if (states.delete(feedId)) {
    bumpTick('feedSyncStateTick');
  }
}

/** True while a feed has not reached a definitive result yet: it is either
 *  being fetched or its last fetch failed. The drawer keeps such feeds visible
 *  even under the unread/starred filters so an imported source cannot vanish
 *  before its first articles (or its error) arrive. */
export function isFeedSyncPending(feedId: string): boolean {
  const state: FeedSyncState = feedSyncState(feedId);
  return state === FeedSyncState.Loading || state === FeedSyncState.Failed;
}

/** Drop every status belonging to an account (feed ids are `${accountId}$...`). */
export function clearFeedSyncStates(accountId: string): void {
  const prefix: string = `${accountId}$`;
  const removed: string[] = [];
  states.forEach((_state: FeedSyncState, feedId: string) => {
    if (feedId.startsWith(prefix)) {
      removed.push(feedId);
    }
  });
  for (const feedId of removed) {
    states.delete(feedId);
  }
  if (removed.length > 0) {
    bumpTick('feedSyncStateTick');
  }
}

/** Drop this account's states whose feed no longer exists (deleted by a
 *  reconcile, or replaced when its URL changed). Called at the end of a local
 *  sync so a Loading/Failed mark cannot outlive the row it belongs to. */
export function pruneFeedSyncStates(liveFeedIds: Set<string>, accountId: string): void {
  const prefix: string = `${accountId}$`;
  const removed: string[] = [];
  states.forEach((_state: FeedSyncState, feedId: string) => {
    if (feedId.startsWith(prefix) && !liveFeedIds.has(feedId)) {
      removed.push(feedId);
    }
  });
  for (const feedId of removed) {
    states.delete(feedId);
  }
  if (removed.length > 0) {
    bumpTick('feedSyncStateTick');
  }
}
