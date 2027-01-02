/**
 * Inbound routing for deep links, home-screen shortcuts and notification
 * actions.
 *
 * Everything that can open the app from outside (a `readrss://` URI, a static
 * shortcut's `wants.parameters`, a notification or one of its action buttons)
 * is normalised into a small RouteTarget here, queued, and drained by the UI
 * once the database, settings and navigation stack are ready. Keeping the
 * parser pure makes it unit-testable without an Ability or WantAgent.
 */
import { Want } from '@kit.AbilityKit';
import { bumpTick } from './AppTicks';

export const ROUTE_KIND_ARTICLE: string = 'article';
export const ROUTE_KIND_FEED: string = 'feed';
export const ROUTE_KIND_FILTER: string = 'filter';
export const ROUTE_KIND_SETTINGS: string = 'settings';
export const ROUTE_KIND_SYNC: string = 'sync';
export const ROUTE_KIND_SEARCH: string = 'search';
export const ROUTE_KIND_MARK_FEED_READ: string = 'markFeedRead';

/** Parameter keys carried by shortcut wants, notification wants and actions. */
export const PARAM_ROUTE: string = 'ry_route';
export const PARAM_ID: string = 'ry_id';
export const PARAM_ACCOUNT: string = 'ry_account';

/** AppStorage key holding the serialised list-scoped route (feed/filter/search). */
const LIST_ROUTE_KEY: string = 'pendingListRoute';

/** A navigation/action request parsed from an external intent. */
export interface RouteTarget {
  kind: string;
  id: string;
  accountId: string;
}

/** Build a RouteTarget with empty defaults for the optional fields. */
export function routeTarget(kind: string, id: string = '', accountId: string = ''): RouteTarget {
  return { kind: kind, id: id, accountId: accountId };
}

/** Only the three list filters are accepted; anything else is rejected so a
 *  malformed link cannot put the list into an unknown filter state. */
function normalizedFilter(value: string): string {
  const lower: string = value.toLowerCase();
  if (lower === 'unread' || lower === 'starred' || lower === 'all') {
    return lower;
  }
  return '';
}

function targetFromParams(kind: string, id: string, accountId: string): RouteTarget | undefined {
  if (kind === ROUTE_KIND_ARTICLE) {
    return id.length > 0 ? routeTarget(kind, id, accountId) : undefined;
  }
  if (kind === ROUTE_KIND_FEED || kind === ROUTE_KIND_MARK_FEED_READ) {
    return id.length > 0 ? routeTarget(kind, id, accountId) : undefined;
  }
  if (kind === ROUTE_KIND_FILTER) {
    const filter: string = normalizedFilter(id);
    return filter.length > 0 ? routeTarget(kind, filter, accountId) : undefined;
  }
  if (kind === ROUTE_KIND_SETTINGS || kind === ROUTE_KIND_SYNC || kind === ROUTE_KIND_SEARCH) {
    return routeTarget(kind, '', accountId);
  }
  return undefined;
}

/**
 * Parse a `readrss://` deep link:
 *   readrss://article/<articleId>
 *   readrss://feed/<feedId>
 *   readrss://filter/<unread|starred|all>
 *   readrss://settings
 *   readrss://sync
 *   readrss://search
 * Query/fragment parts are ignored. Returns undefined for anything else.
 */
export function parseRouteUri(raw: string): RouteTarget | undefined {
  if (raw.length === 0) {
    return undefined;
  }
  const match: RegExpExecArray | null = /^readrss:\/\/([A-Za-z]+)(?:\/([^?#]*))?/i.exec(raw.trim());
  if (match === null) {
    return undefined;
  }
  const host: string = match[1].toLowerCase();
  let id: string = '';
  if (match.length > 2 && match[2] !== undefined) {
    try {
      id = decodeURIComponent(match[2]);
    } catch (error) {
      id = match[2];
    }
  }
  if (host === 'article') {
    return targetFromParams(ROUTE_KIND_ARTICLE, id, '');
  }
  if (host === 'feed') {
    return targetFromParams(ROUTE_KIND_FEED, id, '');
  }
  if (host === 'filter') {
    return targetFromParams(ROUTE_KIND_FILTER, id, '');
  }
  if (host === 'settings') {
    return targetFromParams(ROUTE_KIND_SETTINGS, '', '');
  }
  if (host === 'sync') {
    return targetFromParams(ROUTE_KIND_SYNC, '', '');
  }
  if (host === 'search') {
    return targetFromParams(ROUTE_KIND_SEARCH, '', '');
  }
  return undefined;
}

function stringParam(params: Record<string, Object>, key: string): string {
  const value: Object | undefined = params[key];
  if (typeof value === 'string') {
    return value as string;
  }
  return '';
}

/**
 * Extract a route from an EntryAbility want: first the explicit parameters
 * (shortcuts, notifications, notification action buttons), then a deep-link
 * URI. Returns undefined when the want is a plain launch.
 */
export function parseRouteWant(want: Want | undefined): RouteTarget | undefined {
  if (want === undefined) {
    return undefined;
  }
  const params: Record<string, Object> | undefined = want.parameters;
  if (params !== undefined) {
    const kind: string = stringParam(params, PARAM_ROUTE);
    if (kind.length > 0) {
      const target: RouteTarget | undefined = targetFromParams(
        kind, stringParam(params, PARAM_ID), stringParam(params, PARAM_ACCOUNT)
      );
      if (target !== undefined) {
        return target;
      }
    }
  }
  if (want.uri !== undefined && want.uri.length > 0) {
    return parseRouteUri(want.uri);
  }
  return undefined;
}

/** True for routes the root article list applies itself (feed / filter /
 *  search): those go straight to the list channel so a cold start applies
 *  them before the first query instead of after the list mounted. */
function isListScopedKind(kind: string): boolean {
  return kind === ROUTE_KIND_FEED || kind === ROUTE_KIND_FILTER || kind === ROUTE_KIND_SEARCH;
}

/** Process-wide queue of pending routes. EntryAbility posts (possibly before
 *  the UI exists); the root page drains once the navigation stack is ready. */
export class AppRouter {
  private static pending: RouteTarget[] = [];

  /** Queue a parsed route and wake the consumer (root page or article list). */
  static post(target: RouteTarget | undefined): void {
    if (target === undefined) {
      return;
    }
    if (isListScopedKind(target.kind)) {
      AppRouter.postListRoute(target);
      return;
    }
    AppRouter.pending.push(target);
    bumpTick('routeTick');
  }

  /** Parse and queue the route carried by an Ability want, if any. */
  static postWant(want: Want | undefined): void {
    AppRouter.post(parseRouteWant(want));
  }

  /** Take the next pending route (undefined when empty). */
  static take(): RouteTarget | undefined {
    return AppRouter.pending.shift();
  }

  static hasPending(): boolean {
    return AppRouter.pending.length > 0;
  }

  /** Hand a list-scoped route (feed / filter / search) to the root article
   *  list. Kept as a serialised AppStorage value plus tick so it survives the
   *  list not being mounted yet (cold start from a shortcut). */
  static postListRoute(target: RouteTarget): void {
    try {
      AppStorage.setOrCreate<string>(LIST_ROUTE_KEY, JSON.stringify(target));
    } catch (error) {
      // No AppStorage (background extension process): nothing to route to.
      return;
    }
    bumpTick('listRouteTick');
  }

  /** Consume the pending list route, clearing it so it is applied once. */
  static takeListRoute(): RouteTarget | undefined {
    let raw: string = '';
    try {
      raw = AppStorage.get<string>(LIST_ROUTE_KEY) ?? '';
      AppStorage.setOrCreate<string>(LIST_ROUTE_KEY, '');
    } catch (error) {
      return undefined;
    }
    if (raw.length === 0) {
      return undefined;
    }
    try {
      return JSON.parse(raw) as RouteTarget;
    } catch (error) {
      return undefined;
    }
  }

  /** Test seam: drop queued routes between test cases. */
  static resetForTest(): void {
    AppRouter.pending = [];
  }
}
