/**
 * Monotonic tick publisher for @Watch-driven AppStorage keys.
 *
 * `Date.now()` must never be used as a tick value: AppStorage/@Watch ignore
 * equal writes, so two bumps inside the same millisecond silently drop a UI
 * refresh (account switch, font reload, sync batch, ...). Every consumer of a
 * tick goes through this module so the sequence is strictly increasing for the
 * lifetime of the process. Wall-clock time is still used by callers that need
 * throttling; only the published value is a sequence number.
 */
const sequences: Map<string, number> = new Map<string, number>();

/**
 * Publish the next monotonic value for `key` and return it.
 * The sequence starts from the value already in AppStorage (usually 0, created
 * by EntryAbility) so it keeps increasing across independently published keys.
 */
export function bumpTick(key: string): number {
  const cached: number | undefined = sequences.get(key);
  let stored: number | undefined = undefined;
  try {
    stored = AppStorage.get<number>(key);
  } catch (error) {
    // WorkSchedulerExtensionAbility (background sync) has no UI state store.
    stored = undefined;
  }
  const base: number = cached !== undefined ? cached : (stored !== undefined ? stored : 0);
  const next: number = base + 1;
  sequences.set(key, next);
  try {
    AppStorage.setOrCreate<number>(key, next);
  } catch (error) {
    // No UI attached (extension process): the monotonic sequence still advances.
  }
  return next;
}
