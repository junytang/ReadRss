import { describe, it, expect } from '@ohos/hypium';
import { bumpTick } from '../main/ets/common/AppTicks';
import { chunk } from '../main/ets/rss/SyncRuntime';
import { ARTICLE_SUMMARY_MAX_CHARS } from '../main/ets/common/Constants';
import { beginSync, notifySyncBatch } from '../main/ets/rss/SyncProgress';

/**
 * Regression tests for the code-review fixes. In particular, tick monotonicity
 * is a hard project invariant: a Date.now() write can collide inside one
 * millisecond and AppStorage/@Watch then silently drops the UI refresh.
 */
export default function reviewFixesTest(): void {
  describe('Monotonic ticks', () => {
    it('bumpTick keeps increasing even when AppStorage is reset to zero', 0, () => {
      const key: string = 'reviewFixesTick';
      AppStorage.setOrCreate<number>(key, 0);
      const first: number = bumpTick(key);
      const second: number = bumpTick(key);
      expect(second > first).assertTrue();
      // Simulate another suite resetting the value: the cached sequence wins,
      // so consecutive UI notifications can never compare equal.
      AppStorage.setOrCreate<number>(key, 0);
      const third: number = bumpTick(key);
      expect(third > second).assertTrue();
    });

    it('sync ticks stay monotonic across two consecutive syncs', 0, () => {
      beginSync();
      notifySyncBatch();
      const first: number = AppStorage.get<number>('syncFirstBatchTick') ?? 0;
      beginSync();
      notifySyncBatch();
      const second: number = AppStorage.get<number>('syncFirstBatchTick') ?? 0;
      expect(second > first).assertTrue();
    });
  });

  describe('Shared helpers', () => {
    it('chunk splits bulk writes into bounded batches', 0, () => {
      const parts: number[][] = chunk([1, 2, 3, 4, 5], 2);
      expect(parts.length).assertEqual(3);
      expect(parts[0].length).assertEqual(2);
      expect(parts[2].length).assertEqual(1);
      expect(chunk([], 2).length).assertEqual(0);
    });

    it('summary length is a single shared constant', 0, () => {
      expect(ARTICLE_SUMMARY_MAX_CHARS).assertEqual(280);
    });
  });
}
