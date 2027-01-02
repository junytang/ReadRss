import { t } from '../common/I18n';
import { http } from '@kit.NetworkKit';
import { util } from '@kit.ArkTS';
import { isSafeFetchUrl } from '../common/NetworkPolicy';
import { NetworkUtil } from '../common/NetworkUtil';
import { settingsStore } from '../data/SettingsStore';

/**
 * Shared helpers for the user-initiated subscribe flow, used by every
 * protocol (Local / Fever local-fallback / GReader / Miniflux).
 *
 * Extracted so the four services stop carrying byte-identical copies of the
 * URL normalisation, the RSS/Atom HTTP GET and the title/group override rules.
 */

/** Cap a single feed document before decode/parse: a hostile or broken feed
 *  must not be able to allocate an unbounded string on the UI thread. */
export const MAX_FEED_BYTES: number = 5 * 1024 * 1024;

const USER_AGENT: string = 'ReadYou-Harmony/0.1 (+RSS reader)';
const DEFAULT_ACCEPT: string =
  'application/rss+xml, application/atom+xml, application/feed+json, application/json, application/xml, text/xml, */*';

/** Mirrors Android String.formatUrl(): "//x" → https://x, other schemes kept
 *  for the fetch step to accept/reject, bare hosts get https://. */
export function normalizeFeedUrl(url: string): string {
  const trimmed: string = url.trim();
  if (trimmed.startsWith('//')) {
    return `https:${trimmed}`;
  }
  return /^[a-zA-Z][a-zA-Z0-9+.-]*:/.test(trimmed) ? trimmed : `https://${trimmed}`;
}

export interface FeedFetchOptions {
  /** Conditional request validators from the previous successful fetch. */
  etag?: string;
  lastModified?: string;
  /** Per-feed custom headers (FeedAuth.feedRequestHeaders). */
  headers?: Record<string, string>;
  timeoutMs?: number;
  accept?: string;
  /** Overrides the "allow private hosts" setting when provided (tests). */
  allowPrivateHost?: boolean;
}

export interface FeedFetchResult {
  /** 200 (text body) or 304 (not modified, text is ''). */
  status: number;
  text: string;
  etag: string;
  lastModified: string;
  contentType: string;
  finalUrl: string;
}

/** Case-insensitive header lookup on the response header object. ArkTS has no
 *  typed header accessor for HttpResponse.header, so serialise and match. */
function headerValue(header: Object | undefined, name: string): string {
  if (header === undefined || header === null) {
    return '';
  }
  let text: string = '';
  try {
    text = JSON.stringify(header) ?? '';
  } catch (error) {
    return '';
  }
  if (text.length === 0) {
    return '';
  }
  const match: Array<string> | null = text.match(new RegExp(`"${name}"\\s*:\\s*"([^"]*)"`, 'i'));
  return match !== null && match.length >= 2 ? match[1] : '';
}

function decodeFeedBytes(bytes: ArrayBuffer, header: Object): string {
  let headerText: string = '';
  try {
    headerText = JSON.stringify(header) ?? '';
  } catch (error) {
    headerText = '';
  }
  let charset: string = '';
  const headerMatch: Array<string> | null = headerText.match(/charset\s*=\s*["']?\s*([\w-]+)/i);
  if (headerMatch !== null && headerMatch.length >= 2) {
    charset = headerMatch[1].toLowerCase();
  }
  if (charset.length === 0) {
    // Sniff <meta charset> from the leading bytes (ASCII-safe decode).
    const headBytes: ArrayBuffer = bytes.byteLength > 2048 ? bytes.slice(0, 2048) : bytes;
    try {
      const head: string = util.TextDecoder.create('utf-8', { ignoreBOM: true })
        .decodeToString(new Uint8Array(headBytes));
      const metaMatch: Array<string> | null = head.match(/charset\s*=\s*["']?\s*([\w-]+)/i);
      if (metaMatch !== null && metaMatch.length >= 2) {
        charset = metaMatch[1].toLowerCase();
      }
    } catch (error) {
      charset = '';
    }
  }
  const label: string = charset.length > 0 ? charset : 'utf-8';
  try {
    return util.TextDecoder.create(label, { ignoreBOM: true }).decodeToString(new Uint8Array(bytes));
  } catch (error) {
    return util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(new Uint8Array(bytes));
  }
}

/**
 * GET a feed document with conditional-request support.
 *
 * Safety: the target must be http(s) and — unless the user explicitly enabled
 * "allow private feed hosts" — must not resolve to loopback/private/intranet
 * literals (same isSafeFetchUrl policy used for article images and full-text
 * fetching). A hostile OPML import therefore cannot make local feeds probe
 * the LAN.
 *
 * @throws on non-200/304, blocked URL, oversized body or network error.
 */
export async function fetchFeedResponse(
  url: string, options?: FeedFetchOptions
): Promise<FeedFetchResult> {
  const trimmed: string = url.trim();
  if (!/^https?:\/\//i.test(trimmed)) {
    throw new Error(t('feed_url_unsupported'));
  }
  const allowPrivate: boolean = options !== undefined && options.allowPrivateHost !== undefined
    ? options.allowPrivateHost : settingsStore.get().allowPrivateFeedHosts;
  if (!allowPrivate && !isSafeFetchUrl(trimmed)) {
    throw new Error(t('feed_url_private_blocked'));
  }
  // Fail fast with a clear localised message when the device is offline
  // (official NetworkUtil from HarmonyOS_Samples/sample_in_harmonyos).
  if (!NetworkUtil.hasDefaultNet()) {
    throw new Error(t('network_unavailable'));
  }
  const timeoutMs: number = options !== undefined && options.timeoutMs !== undefined
    ? options.timeoutMs : 15000;
  const accept: string = options !== undefined && options.accept !== undefined && options.accept.length > 0
    ? options.accept : DEFAULT_ACCEPT;
  const headers: Record<string, string> = {
    'User-Agent': USER_AGENT,
    'Accept': accept,
  };
  const etag: string = options !== undefined && options.etag !== undefined ? options.etag : '';
  const lastModified: string = options !== undefined && options.lastModified !== undefined
    ? options.lastModified : '';
  if (etag.length > 0) {
    headers['If-None-Match'] = etag;
  }
  if (lastModified.length > 0) {
    headers['If-Modified-Since'] = lastModified;
  }
  if (options !== undefined && options.headers !== undefined) {
    const extra: Record<string, string> = options.headers;
    for (const name of Object.keys(extra)) {
      if (name.length > 0) {
        headers[name] = extra[name];
      }
    }
  }
  const request: http.HttpRequest = http.createHttp();
  try {
    const response: http.HttpResponse = await request.request(trimmed, {
      method: http.RequestMethod.GET,
      // ArrayBuffer first so the size cap applies BEFORE decoding.
      expectDataType: http.HttpDataType.ARRAY_BUFFER,
      connectTimeout: timeoutMs,
      readTimeout: timeoutMs,
      header: headers,
    });
    if (response.responseCode === 304) {
      return {
        status: 304,
        text: '',
        etag: headerValue(response.header, 'etag') || etag,
        lastModified: headerValue(response.header, 'last-modified') || lastModified,
        contentType: headerValue(response.header, 'content-type'),
        finalUrl: trimmed,
      };
    }
    if (response.responseCode !== 200) {
      throw new Error(`HTTP ${response.responseCode}`);
    }
    const bytes: ArrayBuffer = response.result as ArrayBuffer;
    let text: string = '';
    if (bytes && bytes.byteLength > 0) {
      if (bytes.byteLength > MAX_FEED_BYTES) {
        throw new Error(t('feed_too_large', bytes.byteLength, MAX_FEED_BYTES));
      }
      text = decodeFeedBytes(bytes, response.header);
    }
    return {
      status: 200,
      text: text,
      etag: headerValue(response.header, 'etag'),
      lastModified: headerValue(response.header, 'last-modified'),
      contentType: headerValue(response.header, 'content-type'),
      finalUrl: trimmed,
    };
  } catch (error) {
    // request() is @throws; keep the failure visible to the caller.
    throw error as Error;
  } finally {
    request.destroy();
  }
}

/** GET an RSS/Atom/JSON feed document as text. @throws on non-200 / blocked / too large. */
export async function fetchFeedText(url: string, options?: FeedFetchOptions): Promise<string> {
  const result: FeedFetchResult = await fetchFeedResponse(url, options);
  return result.text;
}

/** User-entered title wins when non-empty; otherwise the discovered title. */
export function resolveTitle(override: string | undefined, fallback: string): string {
  return override !== undefined && override.trim().length > 0 ? override.trim() : fallback;
}

/** User-chosen group id wins when non-empty; otherwise the protocol default. */
export function resolveGroupId(override: string | undefined, fallback: string): string {
  return override !== undefined && override.length > 0 ? override : fallback;
}
