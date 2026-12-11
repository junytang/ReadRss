/**
 * Cold-start initialization ordering, extracted as a pure orchestration
 * function so the invariant is unit-testable (EntryAbility itself cannot be
 * instantiated under Hypium).
 *
 * Review fix 1.1: database.init and settingsStore.init are independent —
 * the DB layer reads no persisted settings and settings only touch
 * Preferences — so they run in PARALLEL instead of a serial chain. The
 * pending read/star diff cache must still be restored BEFORE the first list
 * query (the list uses it for row projection and pending-filter IDs), so
 * readStatus init runs only after both complete.
 */
export function startupInit(
  initDatabase: () => Promise<void>,
  initSettings: () => Promise<void>,
  initReadStatus: () => void
): Promise<void> {
  return Promise.all([initDatabase(), initSettings()])
    .then((): void => {
      initReadStatus();
    });
}
