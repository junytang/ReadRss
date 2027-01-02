import { describe, it, expect, MockKit, when, ArgumentMatchers } from '@ohos/hypium';
import { readStatusStore } from '../main/ets/rss/ReadStatusStore';
import { rssRepository } from '../main/ets/rss/RssRepository';

interface Gate {
  promise: Promise<string[]>;
  resolve: (ids: string[]) => void;
}

function gate(): Gate {
  let resolveFn: (ids: string[]) => void = (_ids: string[]): void => {};
  const promise: Promise<string[]> = new Promise<string[]>((resolve: (ids: string[]) => void): void => {
    resolveFn = resolve;
  });
  return { promise: promise, resolve: resolveFn };
}

/**
 * Lost-update guard: a user toggle that lands while the previous batch for the
 * same article is in flight must survive the commit of that older batch.
 */
export default function statusRaceTest(): void {
  describe('ReadStatusStore flush vs concurrent user changes', () => {
    it('keeps a read=>unread toggle made while the read batch is in flight', 0, async () => {
      const mock: MockKit = new MockKit();
      let responder: (ids: string[]) => Promise<string[]> = (ids: string[]): Promise<string[]> =>
        Promise.resolve(ids);
      const rm = mock.mockFunc(rssRepository, rssRepository.markReadBatch);
      when(rm)(ArgumentMatchers.any, ArgumentMatchers.any)
        .afterAction((ids: string[], _read: boolean): Promise<string[]> => responder(ids));
      const sm = mock.mockFunc(rssRepository, rssRepository.markStarredBatch);
      when(sm)(ArgumentMatchers.any, ArgumentMatchers.any)
        .afterAction((ids: string[], _starred: boolean): Promise<string[]> => Promise.resolve(ids));

      await readStatusStore.flush();
      // Initial optimistic "mark read".
      readStatusStore.markRead('race-read', false, true, 'f1', 'g1');
      const firstGate: Gate = gate();
      responder = (ids: string[]): Promise<string[]> => firstGate.promise;
      const firstFlush: Promise<void> = readStatusStore.flush();
      // While the batch is in flight the user marks the article unread again.
      // (currentUnread=true mirrors the UI's optimistic field; the baseline must
      // not delete the diff even though it equals the pre-flush DB state.)
      readStatusStore.markRead('race-read', true, false, 'f1', 'g1');
      firstGate.resolve(['race-read']);
      await firstFlush;

      // The user's newer "unread" target must still be pending.
      expect(readStatusStore.hasPending('race-read')).assertTrue();
      expect(readStatusStore.hasRemotePending('race-read')).assertFalse();

      // Next flush pushes the newer state (unread=true) and clears it.
      let secondReadFlag: boolean = true;
      responder = (ids: string[]): Promise<string[]> => {
        secondReadFlag = false;
        return Promise.resolve(ids);
      };
      await readStatusStore.flush();
      expect(secondReadFlag).assertFalse();
      expect(readStatusStore.hasPending('race-read')).assertFalse();
      readStatusStore.clearConfirmed('race-read');
      mock.clear(rssRepository);
    });

    it('keeps a star toggle made while the star batch is in flight', 0, async () => {
      const mock: MockKit = new MockKit();
      let responder: (ids: string[]) => Promise<string[]> = (ids: string[]): Promise<string[]> =>
        Promise.resolve(ids);
      const sm = mock.mockFunc(rssRepository, rssRepository.markStarredBatch);
      when(sm)(ArgumentMatchers.any, ArgumentMatchers.any)
        .afterAction((ids: string[], _starred: boolean): Promise<string[]> => responder(ids));
      const rm = mock.mockFunc(rssRepository, rssRepository.markReadBatch);
      when(rm)(ArgumentMatchers.any, ArgumentMatchers.any)
        .afterAction((ids: string[], _read: boolean): Promise<string[]> => Promise.resolve(ids));

      await readStatusStore.flush();
      readStatusStore.markStarred('race-star', true, false, 'f1');
      const starGate: Gate = gate();
      responder = (ids: string[]): Promise<string[]> => starGate.promise;
      const flushing: Promise<void> = readStatusStore.flush();
      // Unstar again while the star push is in flight.
      readStatusStore.markStarred('race-star', false, true, 'f1');
      starGate.resolve(['race-star']);
      await flushing;

      expect(readStatusStore.hasPending('race-star')).assertTrue();
      expect(readStatusStore.hasRemotePending('race-star')).assertFalse();
      responder = (ids: string[]): Promise<string[]> => Promise.resolve(ids);
      await readStatusStore.flush();
      expect(readStatusStore.hasPending('race-star')).assertFalse();
      readStatusStore.clearConfirmed('race-star');
      mock.clear(rssRepository);
    });

    it('clearReadConfirmed leaves a pending star diff intact', 0, () => {
      readStatusStore.markRead('dim-read', false, true, 'f1', 'g1');
      readStatusStore.markStarred('dim-read', true, false, 'f1');
      readStatusStore.clearReadConfirmed('dim-read');
      // Effective read derives from the (now cleared) diff -> DB baseline true.
      expect(readStatusStore.effectiveUnread('dim-read', true)).assertTrue();
      expect(readStatusStore.hasPending('dim-read')).assertTrue();
      expect(readStatusStore.effectiveStarred('dim-read', false)).assertTrue();
      readStatusStore.clearConfirmed('dim-read');
      expect(readStatusStore.hasPending('dim-read')).assertFalse();
    });
  });
}
