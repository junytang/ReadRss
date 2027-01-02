import { describe, it, expect } from '@ohos/hypium';
import { Want } from '@kit.AbilityKit';
import { KeyCode } from '@kit.InputKit';
import {
  AppRouter, parseRouteUri, parseRouteWant, routeTarget, RouteTarget, ROUTE_KIND_ARTICLE, ROUTE_KIND_FEED,
  ROUTE_KIND_FILTER, ROUTE_KIND_SETTINGS, ROUTE_KIND_SYNC, ROUTE_KIND_SEARCH,
  ROUTE_KIND_MARK_FEED_READ, PARAM_ROUTE, PARAM_ID, PARAM_ACCOUNT,
} from '../main/ets/common/AppRouter';
import { combinedFontScale } from '../main/ets/data/SettingsStore';
import {
  readerCommandForKey, READER_CMD_PAGE_DOWN, READER_CMD_PAGE_UP, READER_CMD_NEXT,
  READER_CMD_PREV, READER_CMD_STAR, READER_CMD_TOGGLE_READ, READER_CMD_OPEN_ORIGINAL,
  READER_CMD_BACK,
} from '../main/ets/common/ReaderCommands';

function wantWith(params: Record<string, Object>, uri: string = ''): Want {
  const want: Want = { parameters: params };
  if (uri.length > 0) {
    want.uri = uri;
  }
  return want;
}

/** Deep-link / shortcut / notification routing, reader shortcuts and the
 *  system font size combination (batch 1+2 native integration). */
export default function appRouterTest(): void {
  describe('Routing: readrss:// deep links', () => {
    it('parses article / feed / filter / settings / sync / search links', 0, () => {
      const article: RouteTarget | undefined = parseRouteUri('readrss://article/1$feed-a');
      expect(article !== undefined).assertTrue();
      expect(article!.kind).assertEqual(ROUTE_KIND_ARTICLE);
      expect(article!.id).assertEqual('1$feed-a');

      const feed: RouteTarget | undefined = parseRouteUri('readrss://feed/2$feed%2Fb?utm=1#top');
      expect(feed !== undefined).assertTrue();
      expect(feed!.kind).assertEqual(ROUTE_KIND_FEED);
      expect(feed!.id).assertEqual('2$feed/b');

      const filter: RouteTarget | undefined = parseRouteUri('readrss://filter/Starred');
      expect(filter !== undefined).assertTrue();
      expect(filter!.kind).assertEqual(ROUTE_KIND_FILTER);
      expect(filter!.id).assertEqual('starred');

      expect(parseRouteUri('readrss://settings')!.kind).assertEqual(ROUTE_KIND_SETTINGS);
      expect(parseRouteUri('readrss://sync')!.kind).assertEqual(ROUTE_KIND_SYNC);
      expect(parseRouteUri('readrss://search')!.kind).assertEqual(ROUTE_KIND_SEARCH);
    });

    it('rejects malformed or unsupported links', 0, () => {
      expect(parseRouteUri('') === undefined).assertTrue();
      expect(parseRouteUri('https://example.com/article/1') === undefined).assertTrue();
      expect(parseRouteUri('readrss://article') === undefined).assertTrue();
      expect(parseRouteUri('readrss://article/') === undefined).assertTrue();
      expect(parseRouteUri('readrss://feed/') === undefined).assertTrue();
      expect(parseRouteUri('readrss://filter/unknown') === undefined).assertTrue();
      expect(parseRouteUri('readrss://unknown/x') === undefined).assertTrue();
    });
  });

  describe('Routing: want parameters', () => {
    it('reads shortcut / notification parameters before the URI', 0, () => {
      const params: Record<string, Object> = {};
      params[PARAM_ROUTE] = ROUTE_KIND_FEED;
      params[PARAM_ID] = '1$feed-1';
      params[PARAM_ACCOUNT] = '1';
      const target: RouteTarget | undefined = parseRouteWant(wantWith(params, 'readrss://article/x'));
      expect(target !== undefined).assertTrue();
      expect(target!.kind).assertEqual(ROUTE_KIND_FEED);
      expect(target!.id).assertEqual('1$feed-1');
      expect(target!.accountId).assertEqual('1');
    });

    it('parses the notification mark-feed-read action', 0, () => {
      const params: Record<string, Object> = {};
      params[PARAM_ROUTE] = ROUTE_KIND_MARK_FEED_READ;
      params[PARAM_ID] = '2$feed-9';
      params[PARAM_ACCOUNT] = '2';
      const target: RouteTarget | undefined = parseRouteWant(wantWith(params));
      expect(target !== undefined).assertTrue();
      expect(target!.kind).assertEqual(ROUTE_KIND_MARK_FEED_READ);
      expect(target!.id).assertEqual('2$feed-9');
      expect(target!.accountId).assertEqual('2');
    });

    it('falls back to the URI when no route parameter is present', 0, () => {
      const target: RouteTarget | undefined = parseRouteWant(wantWith({}, 'readrss://article/9$f'));
      expect(target !== undefined).assertTrue();
      expect(target!.kind).assertEqual(ROUTE_KIND_ARTICLE);
      expect(target!.id).assertEqual('9$f');
    });

    it('returns undefined for a plain launch or unknown route kind', 0, () => {
      expect(parseRouteWant(undefined) === undefined).assertTrue();
      const empty: Want = { parameters: {} };
      expect(parseRouteWant(empty) === undefined).assertTrue();
      const params: Record<string, Object> = {};
      params[PARAM_ROUTE] = 'not-a-route';
      expect(parseRouteWant(wantWith(params)) === undefined).assertTrue();
      const filterParams: Record<string, Object> = {};
      filterParams[PARAM_ROUTE] = ROUTE_KIND_FILTER;
      filterParams[PARAM_ID] = 'bogus';
      expect(parseRouteWant(wantWith(filterParams)) === undefined).assertTrue();
    });
  });

  describe('Routing: queue order', () => {
    it('drains queued routes in FIFO order', 0, () => {
      AppRouter.resetForTest();
      AppRouter.post(routeTarget(ROUTE_KIND_ARTICLE, 'a1'));
      AppRouter.post(routeTarget(ROUTE_KIND_SETTINGS));
      AppRouter.post(routeTarget(ROUTE_KIND_MARK_FEED_READ, '1$feed-1', '1'));
      AppRouter.post(undefined);
      expect(AppRouter.hasPending()).assertTrue();
      const first: RouteTarget | undefined = AppRouter.take();
      expect(first !== undefined).assertTrue();
      expect(first!.id).assertEqual('a1');
      const second: RouteTarget | undefined = AppRouter.take();
      expect(second !== undefined).assertTrue();
      expect(second!.kind).assertEqual(ROUTE_KIND_SETTINGS);
      const third: RouteTarget | undefined = AppRouter.take();
      expect(third !== undefined).assertTrue();
      expect(third!.kind).assertEqual(ROUTE_KIND_MARK_FEED_READ);
      expect(AppRouter.take() === undefined).assertTrue();
      expect(AppRouter.hasPending()).assertFalse();
    });
  });

  describe('Reader keyboard commands', () => {
    it('maps navigation and action keys', 0, () => {
      expect(readerCommandForKey(KeyCode.KEYCODE_SPACE, false)).assertEqual(READER_CMD_PAGE_DOWN);
      expect(readerCommandForKey(KeyCode.KEYCODE_SPACE, true)).assertEqual(READER_CMD_PAGE_UP);
      expect(readerCommandForKey(KeyCode.KEYCODE_PAGE_DOWN, false)).assertEqual(READER_CMD_PAGE_DOWN);
      expect(readerCommandForKey(KeyCode.KEYCODE_PAGE_UP, false)).assertEqual(READER_CMD_PAGE_UP);
      expect(readerCommandForKey(KeyCode.KEYCODE_J, false)).assertEqual(READER_CMD_NEXT);
      expect(readerCommandForKey(KeyCode.KEYCODE_K, false)).assertEqual(READER_CMD_PREV);
      expect(readerCommandForKey(KeyCode.KEYCODE_S, false)).assertEqual(READER_CMD_STAR);
      expect(readerCommandForKey(KeyCode.KEYCODE_M, false)).assertEqual(READER_CMD_TOGGLE_READ);
      expect(readerCommandForKey(KeyCode.KEYCODE_O, false)).assertEqual(READER_CMD_OPEN_ORIGINAL);
      expect(readerCommandForKey(KeyCode.KEYCODE_ESCAPE, false)).assertEqual(READER_CMD_BACK);
      expect(readerCommandForKey(KeyCode.KEYCODE_B, false)).assertEqual(READER_CMD_BACK);
    });

    it('ignores unrelated keys (including the list refresh key)', 0, () => {
      expect(readerCommandForKey(KeyCode.KEYCODE_R, false)).assertEqual('');
      expect(readerCommandForKey(KeyCode.KEYCODE_A, false)).assertEqual('');
    });
  });

  describe('System font scale', () => {
    it('multiplies app and system scale and clamps extremes', 0, () => {
      expect(combinedFontScale(1, 1)).assertEqual(1);
      expect(combinedFontScale(1, 1.3)).assertEqual(1.3);
      expect(combinedFontScale(1.2, 1.1)).assertEqual(1.32);
      expect(combinedFontScale(1.4, 1.3)).assertEqual(1.82);
      // Invalid inputs fall back to 1 rather than zeroing every font.
      expect(combinedFontScale(0, 1)).assertEqual(1);
      expect(combinedFontScale(1, Number.NaN)).assertEqual(1);
      // Clamped to the readable window.
      expect(combinedFontScale(5, 1)).assertEqual(2);
      expect(combinedFontScale(0.2, 1)).assertEqual(0.6);
    });
  });
}
