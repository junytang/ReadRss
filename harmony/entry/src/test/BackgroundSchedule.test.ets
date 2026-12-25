import { describe, it, expect } from '@ohos/hypium';
import {
  MIN_BACKGROUND_INTERVAL_MINUTES, accountWorkId, backgroundIntervalMinutes,
  keepArchivedCutoff, shouldSyncOnStart,
} from '../main/ets/rss/BackgroundScheduleRules';

/** Background scheduling is throttled by the OS (~2h for active apps), so the
 *  rules clamp Android's shorter intervals instead of registering tasks that
 *  would never run. Keep these pure and unit-tested. */
export default function backgroundScheduleTest(): void {
  describe('BackgroundScheduleRules', () => {
    it('manual (0) means no task at all', 0, () => {
      expect(backgroundIntervalMinutes(0)).assertEqual(0);
      expect(backgroundIntervalMinutes(-5)).assertEqual(0);
    });

    it('clamps intervals below the platform floor', 0, () => {
      expect(MIN_BACKGROUND_INTERVAL_MINUTES).assertEqual(120);
      expect(backgroundIntervalMinutes(15)).assertEqual(120);
      expect(backgroundIntervalMinutes(30)).assertEqual(120);
      expect(backgroundIntervalMinutes(60)).assertEqual(120);
    });

    it('keeps intervals at/above the floor', 0, () => {
      expect(backgroundIntervalMinutes(120)).assertEqual(120);
      expect(backgroundIntervalMinutes(240)).assertEqual(240);
      expect(backgroundIntervalMinutes(1440)).assertEqual(1440);
    });

    it('startup sync runs when either switch is on', 0, () => {
      expect(shouldSyncOnStart(true, false)).assertTrue();
      expect(shouldSyncOnStart(false, true)).assertTrue();
      expect(shouldSyncOnStart(true, true)).assertTrue();
      expect(shouldSyncOnStart(false, false)).assertFalse();
    });

    it('retention cutoff is zero for keep-forever and relative otherwise', 0, () => {
      expect(keepArchivedCutoff(0, 1000)).assertEqual(0);
      expect(keepArchivedCutoff(-1, 1000)).assertEqual(0);
      expect(keepArchivedCutoff(7 * 86400000, 10 * 86400000)).assertEqual(3 * 86400000);
    });

    it('numeric account ids map to their own work id', 0, () => {
      expect(accountWorkId('1')).assertEqual(1);
      expect(accountWorkId('42')).assertEqual(42);
    });

    it('non-numeric ids get a stable positive hash', 0, () => {
      const a: number = accountWorkId('legacy-account');
      expect(a > 0).assertTrue();
      expect(accountWorkId('legacy-account')).assertEqual(a);
      expect(accountWorkId('legacy-account-2') === a).assertFalse();
    });
  });
}
