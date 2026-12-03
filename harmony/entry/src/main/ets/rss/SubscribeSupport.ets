import { http } from '@kit.NetworkKit';

/**
 * Shared helpers for the user-initiated subscribe flow, used by every
 * protocol (Local / Fever local-fallback / GReader / Miniflux).
 *
 * Extracted so the four services stop carrying byte-identical copies of the
 * URL normalisation, the RSS/Atom HTTP GET and the title/group override rules.
 */

/** Mirrors Android String.formatUrl(): "//x" → https://x, other schemes
 *  untouched, bare hosts get https://. Used for de-dup + fetch. */
export function normalizeFeedUrl(url: string): string {
  if (url.startsWith('//')) {
    return `https:${url}`;
  }
  return /^(https?|ftp|file).*/.test(url) ? url : `https://${url}`;
}

/** GET an RSS/Atom document as text. @throws on non-200 / network error. */
export async function fetchFeedText(url: string): Promise<string> {
  const request: http.HttpRequest = http.createHttp();
  try {
    const response: http.HttpResponse = await request.request(url, {
      method: http.RequestMethod.GET,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 15000,
      readTimeout: 15000,
      header: {
        'User-Agent': 'ReadYou-Harmony/0.1 (+RSS reader)',
        'Accept': 'application/rss+xml, application/atom+xml, application/xml, text/xml, */*',
      },
    });
    if (response.responseCode !== 200) {
      throw new Error(`HTTP ${response.responseCode}`);
    }
    return response.result as string;
  } catch (error) {
    // request() is @throws; keep the failure visible to the caller.
    throw error as Error;
  } finally {
    request.destroy();
  }
}

/** User-entered title wins when non-empty; otherwise the discovered title. */
export function resolveTitle(override: string | undefined, fallback: string): string {
  return override !== undefined && override.trim().length > 0 ? override.trim() : fallback;
}

/** User-chosen group id wins when non-empty; otherwise the protocol default. */
export function resolveGroupId(override: string | undefined, fallback: string): string {
  return override !== undefined && override.length > 0 ? override : fallback;
}