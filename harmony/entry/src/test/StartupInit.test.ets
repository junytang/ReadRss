import { describe, it, expect } from '@ohos/hypium';
import { startupInit } from '../main/ets/common/StartupInit';

/**
 * Review fix 1.1: the cold-start chain used to be strictly serial
 * (database → settings → readStatus). database.init and settingsStore.init
 * are independent, so they now run in parallel; readStatus must still be
 * restored only after BOTH complete (the first list query depends on it).
 * EntryAbility itself cannot be instantiated under Hypium, so the pure
 * orchestration function is tested directly with deferred thunks.
 */
export default function startupInitTest(): void {
  describe('startupInit orchestration', () => {
    it('starts database and settings in parallel, readStatus after both', 0, async () => {
      const events: string[] = [];
      let releaseDb: () => void = (): void => {};
      let releaseSettings: () => void = (): void => {};
      const dbThunk = (): Promise<void> => {
        events.push('db:start');
        return new Promise<void>((resolve: () => void): void => {
          releaseDb = (): void => {
            events.push('db:done');
            resolve();
          };
        });
      };
      const settingsThunk = (): Promise<void> => {
        events.push('settings:start');
        return new Promise<void>((resolve: () => void): void => {
          releaseSettings = (): void => {
            events.push('settings:done');
            resolve();
          };
        });
      };

      const initPromise: Promise<void> = startupInit(
        dbThunk,
        settingsThunk,
        (): void => {
          events.push('readStatus');
        }
      );

      // Parallel start: BOTH thunks are invoked synchronously, before either
      // resolves. A serial chain would show only 'db:start' at this point.
      expect(events.length).assertEqual(2);
      expect(events[0]).assertEqual('db:start');
      expect(events[1]).assertEqual('settings:start');

      // Settings finish first: readStatus must NOT run while db is pending.
      releaseSettings();
      await new Promise<void>((resolve: () => void): void => { setTimeout(resolve, 0); });
      expect(events.indexOf('readStatus')).assertEqual(-1);

      releaseDb();
      await initPromise;
      // readStatus runs only after both prerequisites completed.
      expect(events.indexOf('readStatus') > events.indexOf('db:done')).assertTrue();
      expect(events.indexOf('readStatus') > events.indexOf('settings:done')).assertTrue();
    });

    it('propagates a database init failure', 0, async () => {
      let caught: boolean = false;
      try {
        await startupInit(
          (): Promise<void> => Promise.reject(new Error('db fail')),
          (): Promise<void> => Promise.resolve(),
          (): void => {}
        );
      } catch (error) {
        caught = true;
      }
      expect(caught).assertTrue();
    });

    it('propagates a settings init failure', 0, async () => {
      let caught: boolean = false;
      try {
        await startupInit(
          (): Promise<void> => Promise.resolve(),
          (): Promise<void> => Promise.reject(new Error('settings fail')),
          (): void => {}
        );
      } catch (error) {
        caught = true;
      }
      expect(caught).assertTrue();
    });
  });
}