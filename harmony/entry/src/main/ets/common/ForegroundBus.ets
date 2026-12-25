import { emitter } from '@kit.BasicServicesKit';

/** Process-wide "app returned to foreground" event.
 *
 *  A plain module-level listener set did not fire from EntryAbility into the
 *  already-mounted page (ability and page do not necessarily share the same
 *  module cache). @ohos.events.emitter is the platform channel for this:
 *  UIAbility.onForeground publishes, every mounted article list subscribes. */
const FOREGROUND_EVENT_ID: number = 91001;

export function publishAppForeground(): void {
  emitter.emit({ eventId: FOREGROUND_EVENT_ID });
}

export function subscribeAppForeground(callback: () => void): void {
  emitter.on({ eventId: FOREGROUND_EVENT_ID }, callback);
}

export function unsubscribeAppForeground(callback: () => void): void {
  emitter.off(FOREGROUND_EVENT_ID, callback);
}
