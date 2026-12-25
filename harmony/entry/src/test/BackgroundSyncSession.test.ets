import { describe, it, expect } from '@ohos/hypium';
import {
  backgroundSyncAborted, beginBackgroundSync, endBackgroundSync,
  markBackgroundSyncAborted, resetBackgroundSyncStop,
} from '../main/ets/rss/BackgroundSyncSession';

/** Cooperative-abort semantics of the extension sync session. The tricky case:
 *  onWorkStop may fire BEFORE beginBackgroundSync (during bootstrap) and must
 *  not be cleared by it, otherwise the sync runs after the system cancelled it. */
export default function backgroundSyncSessionTest(): void {
  describe('BackgroundSyncSession', () => {
    it('is idle until a session starts', 0, () => {
      endBackgroundSync();
      expect(backgroundSyncAborted()).assertFalse();
    });

    it('a stop requested before begin still aborts the run', 0, () => {
      resetBackgroundSyncStop();
      markBackgroundSyncAborted();   // onWorkStop during bootstrap
      beginBackgroundSync();
      expect(backgroundSyncAborted()).assertTrue();
      endBackgroundSync();
    });

    it('a stop during the run aborts', 0, () => {
      resetBackgroundSyncStop();
      beginBackgroundSync();
      expect(backgroundSyncAborted()).assertFalse();
      markBackgroundSyncAborted();
      expect(backgroundSyncAborted()).assertTrue();
      endBackgroundSync();
    });

    it('ending the session clears the stop request for the next run', 0, () => {
      resetBackgroundSyncStop();
      markBackgroundSyncAborted();
      beginBackgroundSync();
      endBackgroundSync();
      expect(backgroundSyncAborted()).assertFalse();
    });
  });
}
