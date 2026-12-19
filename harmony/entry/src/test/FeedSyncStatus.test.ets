import { describe, it, expect } from '@ohos/hypium';
import {
  FeedSyncState, clearFeedSyncState, feedSyncState, isFeedSyncPending,
  pruneFeedSyncStates, setFeedSyncState,
} from '../main/ets/rss/FeedSyncStatus';

export default function feedSyncStatusTest(): void {
  describe('FeedSyncStatus', () => {
    it('an unknown feed is idle and not pending', 0, () => {
      expect(feedSyncState('acct$unknown')).assertEqual(FeedSyncState.Idle);
      expect(isFeedSyncPending('acct$unknown')).assertFalse();
    });

    it('a loading feed is pending', 0, () => {
      setFeedSyncState('acct$loading', FeedSyncState.Loading);
      expect(feedSyncState('acct$loading')).assertEqual(FeedSyncState.Loading);
      expect(isFeedSyncPending('acct$loading')).assertTrue();
    });

    it('a failed feed stays pending so the drawer keeps it visible', 0, () => {
      setFeedSyncState('acct$failed', FeedSyncState.Failed);
      expect(isFeedSyncPending('acct$failed')).assertTrue();
    });

    it('an ok feed is no longer pending', 0, () => {
      setFeedSyncState('acct$ok', FeedSyncState.Ok);
      expect(isFeedSyncPending('acct$ok')).assertFalse();
      expect(feedSyncState('acct$ok')).assertEqual(FeedSyncState.Ok);
    });

    it('an empty feed id is ignored', 0, () => {
      setFeedSyncState('', FeedSyncState.Loading);
      expect(feedSyncState('')).assertEqual(FeedSyncState.Idle);
    });

    it('prune drops only the account\'s states for feeds that no longer exist', 0, () => {
      setFeedSyncState('p1$gone', FeedSyncState.Failed);
      setFeedSyncState('p1$live', FeedSyncState.Ok);
      setFeedSyncState('p2$other', FeedSyncState.Loading);
      const live: Set<string> = new Set<string>();
      live.add('p1$live');
      pruneFeedSyncStates(live, 'p1');
      expect(feedSyncState('p1$gone')).assertEqual(FeedSyncState.Idle);
      expect(feedSyncState('p1$live')).assertEqual(FeedSyncState.Ok);
      // Other accounts are untouched.
      expect(feedSyncState('p2$other')).assertEqual(FeedSyncState.Loading);
    });

    it('clearFeedSyncState drops one feed and keeps the others (unsubscribe)', 0, () => {
      setFeedSyncState('acct$a', FeedSyncState.Loading);
      setFeedSyncState('acct$b', FeedSyncState.Failed);
      clearFeedSyncState('acct$a');
      expect(feedSyncState('acct$a')).assertEqual(FeedSyncState.Idle);
      expect(isFeedSyncPending('acct$a')).assertFalse();
      expect(feedSyncState('acct$b')).assertEqual(FeedSyncState.Failed);
    });
  });
}
