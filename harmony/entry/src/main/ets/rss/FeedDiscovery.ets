import { t } from '../common/I18n';
import { FeedFetchResult } from './SubscribeSupport';

/**
 * Feed auto-discovery for the subscribe flow: given any URL the user pasted
 * (often a site's home page), find the RSS/Atom/JSON feed it advertises.
 *
 * Strategy (same idea as RSS Guard's "Discover feeds"):
 *  1. The URL itself is a feed → use it.
 *  2. HTML `<link rel="alternate" type="application/rss+xml|atom+xml|feed+json">`.
 *  3. Well-known feed paths at the site origin (/feed, /rss.xml, /feed.json …).
 *
 * Pure helpers (looksLikeFeedText / extractFeedLinks / resolveUrl /
 * guessFeedPaths) are exported for unit testing without a network.
 */

export interface DiscoveredFeed {
  url: string;
  text: string;
  etag: string;
  lastModified: string;
}

/** One HTTP GET, typically fetchFeedResponse() bound to the caller's policy. */
export type DiscoveryFetcher = (url: string) => Promise<FeedFetchResult>;

interface JsonFeedProbe {
  version?: string;
  title?: string;
  items?: Object[];
}

/** Max network attempts after the initial fetch: enough for advertised links
 *  plus a handful of well-known paths without stalling the subscribe button. */
const MAX_DISCOVERY_ATTEMPTS: number = 8;

const WELL_KNOWN_PATHS: string[] = [
  '/feed', '/rss.xml', '/atom.xml', '/feed.xml', '/rss', '/feed.json', '/index.xml',
];

/** Does this response body look like an RSS/Atom/JSON Feed document? */
export function looksLikeFeedText(text: string): boolean {
  const trimmed: string = text.trim();
  if (trimmed.length === 0) {
    return false;
  }
  if (trimmed.startsWith('{')) {
    try {
      const probe: JsonFeedProbe = JSON.parse(trimmed) as JsonFeedProbe;
      const version: string = probe.version ?? '';
      if (version.indexOf('jsonfeed.org') >= 0) {
        return true;
      }
      return Array.isArray(probe.items) && (probe.title !== undefined || version.length > 0);
    } catch (error) {
      return false;
    }
  }
  const head: string = trimmed.substring(0, 2048).toLowerCase();
  return /<(?:[a-z0-9_-]+:)?(rss|feed|rdf)\b/.test(head);
}

function decodeEntities(value: string): string {
  return value.replace(/&amp;/g, '&').replace(/&lt;/g, '<').replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"').replace(/&#39;/g, `'`).replace(/&apos;/g, `'`);
}

function attributeOf(tag: string, name: string): string {
  const re: RegExp = new RegExp(`\\b${name}\\s*=\\s*(?:"([^"]*)"|'([^']*)'|([^\\s>]+))`, 'i');
  const match: Array<string> | null = tag.match(re);
  if (match === null) {
    return '';
  }
  const raw: string = match[1] ?? match[2] ?? match[3] ?? '';
  return decodeEntities(raw).trim();
}

/** Extract advertised feed URLs from an HTML document, resolved to absolute
 *  URLs. Keeps document order; skips duplicates and javascript:/data: links. */
export function extractFeedLinks(html: string, baseUrl: string): string[] {
  const links: string[] = [];
  const tagRe: RegExp = /<link\b[^>]*>/gi;
  let match: RegExpExecArray | null = tagRe.exec(html);
  while (match !== null) {
    const tag: string = match[0];
    const rel: string = attributeOf(tag, 'rel').toLowerCase();
    const type: string = attributeOf(tag, 'type').toLowerCase();
    const href: string = attributeOf(tag, 'href');
    const isAlternate: boolean = rel.length === 0 || rel.indexOf('alternate') >= 0;
    const isFeedType: boolean = type.indexOf('rss+xml') >= 0 || type.indexOf('atom+xml') >= 0
      || type.indexOf('feed+json') >= 0;
    if (isAlternate && isFeedType && href.length > 0) {
      const resolved: string = resolveUrl(baseUrl, href);
      if (resolved.length > 0 && links.indexOf(resolved) < 0) {
        links.push(resolved);
      }
    }
    match = tagRe.exec(html);
  }
  return links;
}

function normalizePathPrefix(maybeDots: string): string {
  const out: string[] = [];
  for (const segment of maybeDots.split('/')) {
    if (segment === '.' || segment.length === 0) {
      continue;
    }
    if (segment === '..') {
      if (out.length > 0) {
        out.pop();
      }
      continue;
    }
    out.push(segment);
  }
  return '/' + out.join('/');
}

/** Resolve an href against a base URL (protocol-relative, root-relative and
 *  path-relative forms; query/fragment-only or non-http targets are dropped). */
export function resolveUrl(baseUrl: string, href: string): string {
  const h: string = href.trim();
  if (h.length === 0) {
    return '';
  }
  if (/^https?:\/\//i.test(h)) {
    return h;
  }
  if (/^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(h)) {
    // Non-http schemes (javascript:, data:, mailto:, …) are never feed targets.
    return '';
  }
  const baseMatch: Array<string> | null = /^(https?:\/\/[^\/?#]+)/i.exec(baseUrl);
  if (baseMatch === null) {
    return '';
  }
  const origin: string = baseMatch[1];
  if (h.startsWith('//')) {
    const scheme: string = origin.substring(0, origin.indexOf(':'));
    return `${scheme}:${h}`;
  }
  if (h.startsWith('/')) {
    const suffixAt: number = h.search(/[?#]/);
    const pathPart: string = suffixAt >= 0 ? h.substring(0, suffixAt) : h;
    const suffix: string = suffixAt >= 0 ? h.substring(suffixAt) : '';
    return origin + normalizePathPrefix(pathPart) + suffix;
  }
  if (h.startsWith('?') || h.startsWith('#')) {
    return '';
  }
  let basePath: string = baseUrl.substring(origin.length);
  const queryAt: number = basePath.indexOf('?');
  if (queryAt >= 0) {
    basePath = basePath.substring(0, queryAt);
  }
  const hashAt: number = basePath.indexOf('#');
  if (hashAt >= 0) {
    basePath = basePath.substring(0, hashAt);
  }
  const slashAt: number = basePath.lastIndexOf('/');
  const dir: string = slashAt >= 0 ? basePath.substring(0, slashAt + 1) : '/';
  const combined: string = `${dir}${h}`;
  const suffixAt: number = combined.search(/[?#]/);
  const pathPart: string = suffixAt >= 0 ? combined.substring(0, suffixAt) : combined;
  const suffix: string = suffixAt >= 0 ? combined.substring(suffixAt) : '';
  return origin + normalizePathPrefix(pathPart) + suffix;
}

/** Well-known feed locations at the site origin. */
export function guessFeedPaths(url: string): string[] {
  const baseMatch: Array<string> | null = /^(https?:\/\/[^\/?#]+)/i.exec(url.trim());
  if (baseMatch === null) {
    return [];
  }
  const origin: string = baseMatch[1];
  const paths: string[] = [];
  for (const path of WELL_KNOWN_PATHS) {
    const candidate: string = `${origin}${path}`;
    if (candidate !== url.trim()) {
      paths.push(candidate);
    }
  }
  return paths;
}

/**
 * Locate a feed starting from `url`. The first GET is allowed to throw (a
 * blocked or unreachable URL must surface its real error); only when it
 * returns a non-feed document do we probe the discovered candidates.
 */
export async function discoverFeed(url: string, fetcher: DiscoveryFetcher): Promise<DiscoveredFeed> {
  const requested: string = url.trim();
  const first: FeedFetchResult = await fetcher(requested);
  if (looksLikeFeedText(first.text)) {
    return {
      url: requested, text: first.text, etag: first.etag, lastModified: first.lastModified,
    };
  }
  const baseUrl: string = first.finalUrl.length > 0 ? first.finalUrl : requested;
  const candidates: string[] = extractFeedLinks(first.text, baseUrl);
  for (const path of guessFeedPaths(requested)) {
    if (candidates.indexOf(path) < 0) {
      candidates.push(path);
    }
  }
  let attempts: number = 0;
  for (const candidate of candidates) {
    if (attempts >= MAX_DISCOVERY_ATTEMPTS) {
      break;
    }
    if (candidate === requested) {
      continue;
    }
    attempts += 1;
    try {
      const result: FeedFetchResult = await fetcher(candidate);
      if (looksLikeFeedText(result.text)) {
        return {
          url: candidate, text: result.text, etag: result.etag,
          lastModified: result.lastModified,
        };
      }
    } catch (error) {
      // A missing/forbidden candidate must not abort the remaining probes.
    }
  }
  throw new Error(t('feed_discover_not_found'));
}
