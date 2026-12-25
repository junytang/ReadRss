import { Logger } from '../common/Logger';
import { bumpTick } from '../common/AppTicks';

/** Minimum interval between UI progress notifications, in milliseconds.
 *  Prevents a storm of full list reloads when many small batches are inserted. */
export const NOTIFY_INTERVAL_MS: number = 800;
let lastNotify: number = 0;
let firstBatchNotified: boolean = false;

/** Reset progress state at the start of a sync so its first batch always
 *  notifies the UI immediately, even if a previous sync just finished.
 *  The monotonic tick sequence itself is intentionally NOT reset here. */
export function beginSync(): void {
  lastNotify = 0;
  firstBatchNotified = false;
}

/** Signal that the first content batch is committed: the pull-to-refresh
 *  spinner can stop here so the user is not kept waiting for background work. */
function signalFirstBatch(): void {
  if (!firstBatchNotified) {
    firstBatchNotified = true;
    bumpTick('syncFirstBatchTick');
  }
}

/**
 * Called after each content batch is inserted. The visible rows/counts reload
 * is published on EVERY commit without a time throttle (Android parity: Room
 * invalidates the PagingSource on every DB write): a pure time throttle let
 * concurrent batches that commit within NOTIFY_INTERVAL_MS of each other
 * collapse into one jump (20 -> 300 instead of 20 -> 120 -> 220 -> 300).
 * Overlapping reloads are coalesced by the list itself. The heavier drawer
 * badge refresh stays on the throttled feedDataTick.
 */
export function notifySyncBatch(): void {
  signalFirstBatch();
  bumpTick('syncRowsTick');
  const now: number = Date.now();
  if (now - lastNotify >= NOTIFY_INTERVAL_MS) {
    lastNotify = now;
    bumpTick('feedDataTick');
  }
}

/** Called when the content fetch/insert phase is complete, regardless of whether
 *  any new article was committed. The readable content is ready at this point, so
 *  the spinner can stop without waiting for the slower reconciliation phase. */
export function notifyContentReady(): void {
  signalFirstBatch();
}

/** Called once when the whole sync finishes (success or failure), by
 *  RssRepository.doSync()'s finally block. Guarantees the spinner stops and
 *  the list gets a final reload with every committed batch, even when no new
 *  article was committed or the sync failed before the first batch. */
export function notifySyncFinal(succeeded: boolean = true, failedCount: number = 0, accountId: string = ''): void {
  signalFirstBatch();
  lastNotify = Date.now();
  bumpTick('feedDataTick');
  try {
    AppStorage.setOrCreate<boolean>('syncFinishedOk', succeeded);
    AppStorage.setOrCreate<number>('syncFailedCount', failedCount);
    // Syncs are per account and may overlap; the list must ignore the end of a
    // background sync belonging to another account (no reload, no toast).
    AppStorage.setOrCreate<string>('syncFinishedAccountId', accountId);
  } catch (error) {
    // Extension process: no UI store to publish to.
  }
  bumpTick('syncFinishedTick');
}

/**
 * One-shot UI readiness signal shared by all protocols. Fired as soon as the
 * first article batch (the visible window + buffer) is committed: the spinner
 * stops and the first batch is loaded immediately. It deliberately does NOT
 * emit syncFinishedTick — that signal now belongs to the real end of sync,
 * so later batches and state reconciliation are always reflected in the list.
 */
export class UiReadySignal {
  private fired: boolean = false;
  private start: number;

  constructor(startTime: number) {
    this.start = startTime;
  }

  fire(): void {
    if (this.fired) {
      return;
    }
    this.fired = true;
    // Time-to-UI: the moment the first article batch is usable. Later batches
    // and reconciliation continue silently; the final reload is driven by
    // notifySyncFinal() at the real end of sync.
    Logger.info(`UI ready after ${Date.now() - this.start}ms`);
    signalFirstBatch();
  }
}
