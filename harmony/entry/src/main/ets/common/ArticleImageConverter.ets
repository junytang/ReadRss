import { http } from '@kit.NetworkKit';
import { Logger } from './Logger';
import { md5Hex } from './Md5';
import { isSafeFetchUrl } from './NetworkPolicy';
import { settingsStore } from '../data/SettingsStore';

interface AvifPending {
  tag: string;
  url: string;
}

/**
 * Makes AVIF images displayable: neither the device ImageSource decoder nor its
 * ArkWeb build can decode AVIF. Each image is fetched through a public proxy as
 * JPEG and kept in memory under a fake https URL; ReadingView's
 * onInterceptRequest serves those bytes, so the WebView loads them through the
 * normal https image path (data:/blob:/file: are rejected by this ArkWeb).
 */
export class ArticleImageConverter {
  private static readonly PROXY: string = 'https://images.weserv.nl/?url=';
  // A path marker on a resolvable host. onInterceptRequest matches this exact
  // prefix; the host itself resolves so the request reaches the interceptor.
  private static readonly VIRTUAL: string = 'https://static3cdn.appinn.com/__ry_avif__/';
  // Cap cached JPEG bytes: a reader can open hundreds of articles, and each
  // converted image is tens of KB. Without a bound this map grows unbounded.
  private static readonly MAX_CACHED_IMAGES: number = 200;
  /** Also cap total bytes so a few very large JPEGs cannot dominate memory. */
  private static readonly MAX_CACHED_BYTES: number = 32 * 1024 * 1024;
  private static readonly bytes: Map<string, ArrayBuffer> = new Map();
  /** Concurrent renders (summary→full text, style change, adjacent articles
   *  sharing a logo) can miss the cache at the same time. Share the pending
   *  download so each URL hits the external proxy only once. */
  private static readonly fetchInFlight: Map<string, Promise<ArrayBuffer | undefined>> =
    new Map<string, Promise<ArrayBuffer | undefined>>();
  /** Keys whose proxy fetch failed: skip re-fetching the external proxy on
   *  re-render (font/dark/style change) within the session. */
  private static readonly failedKeys: Set<string> = new Set<string>();
  private static cachedBytes: number = 0;

  static getBytes(key: string): ArrayBuffer | undefined {
    // Only the converter's own hash-named JPEG entries are serveable; the
    // interceptor matches a URL marker, so reject anything that is not one of
    // our generated keys (e.g. a crafted path probing the cache).
    if (!/^[0-9a-f]{24}\.jpg$/.test(key)) {
      return undefined;
    }
    const map: Map<string, ArrayBuffer> = ArticleImageConverter.bytes;
    const bytes: ArrayBuffer | undefined = map.get(key);
    if (bytes !== undefined && map.size > 1) {
      // Touch to keep frequently viewed images near the end (LRU).
      map.delete(key);
      map.set(key, bytes);
    }
    return bytes;
  }

  /** Insert with simple LRU eviction: delete + re-set moves the key to the end. */
  private static putBytes(key: string, bytes: ArrayBuffer): void {
    const map: Map<string, ArrayBuffer> = ArticleImageConverter.bytes;
    if (map.has(key)) {
      // Subtract the replaced buffer, otherwise cachedBytes only ever grows and
      // triggers premature LRU eviction on repeated puts for the same key.
      const previous: ArrayBuffer | undefined = map.get(key);
      if (previous !== undefined) {
        ArticleImageConverter.cachedBytes -= previous.byteLength;
      }
      map.delete(key);
    }
    map.set(key, bytes);
    ArticleImageConverter.cachedBytes += bytes.byteLength;
    while (map.size > ArticleImageConverter.MAX_CACHED_IMAGES
      || ArticleImageConverter.cachedBytes > ArticleImageConverter.MAX_CACHED_BYTES) {
      const oldest: string | undefined = map.keys().next().value;
      if (oldest === undefined) {
        break;
      }
      const old: ArrayBuffer | undefined = map.get(oldest);
      if (old !== undefined) {
        ArticleImageConverter.cachedBytes -= old.byteLength;
      }
      map.delete(oldest);
    }
  }

  /** True for an AVIF image URL (the only format the device cannot decode by
   *  itself). Only those need the proxy, both in the reader and in list rows. */
  static isAvifUrl(url: string): boolean {
    return /\.avif(\?|#|$)/i.test(url);
  }

  /** Image src for an article-list thumbnail: AVIF thumbnails are pointed at
   *  the same JPEG proxy as article bodies (AVIF sources became common — e.g.
   *  appinn.com — so a raw Image(avifUrl) simply stayed blank). Non-AVIF URLs
   *  and the proxy-off case return the original URL unchanged. Using the proxy
   *  URL directly lets ArkUI's Image cache handle repeats; the reader keeps the
   *  byte-cache + onInterceptRequest path because a WebView cannot reuse it. */
  static thumbnailUrl(url: string): string {
    if (url.length === 0 || !ArticleImageConverter.isAvifUrl(url)
      || !settingsStore.get().avifProxyEnabled || !isSafeFetchUrl(url)) {
      return url;
    }
    return ArticleImageConverter.PROXY + encodeURIComponent(url) +
      '&output=jpeg&w=160&q=75';
  }

  static isVirtualUrl(url: string): boolean {
    return url.includes('/__ry_avif__/');
  }

  static keyFromUrl(url: string): string {
    const index: number = url.indexOf('/__ry_avif__/');
    return url.substring(index + '/__ry_avif__/'.length);
  }

  static async convertAvif(html: string): Promise<string> {
    // Sending article image URLs to a third-party conversion proxy leaks
    // reading activity; it is opt-in only (Settings > 阅读 > AVIF 代理).
    if (!settingsStore.get().avifProxyEnabled) {
      return html;
    }
    if (html.length === 0 || html.toLowerCase().indexOf('.avif') < 0) {
      return html;
    }
    // One scan to collect AVIF tags, bounded-concurrency conversion, then one
    // replacement pass. The old split/await loop copied the whole article once
    // per tag and fetched images serially.
    const pending: AvifPending[] = [];
    const tags: Array<string> = html.match(/<img\b[^>]*>/gi) ?? [];
    for (const tag of tags) {
      const srcMatch: Array<string> | null = tag.match(/\bsrc\s*=\s*(["'])([^"']+)\1/i);
      if (srcMatch !== null && srcMatch.length >= 3 && /\.avif(\?|$)/i.test(srcMatch[2])
        && isSafeFetchUrl(srcMatch[2])) {
        pending.push({ tag: tag, url: srcMatch[2] });
      }
    }
    if (pending.length === 0) {
      return html;
    }
    const converted: Map<string, string> = new Map<string, string>();
    let next: number = 0;
    const worker = async (): Promise<void> => {
      while (next < pending.length) {
        const item: AvifPending = pending[next++];
        converted.set(item.tag, await ArticleImageConverter.convertTag(item.tag, item.url));
      }
    };
    const workers: Promise<void>[] = [];
    for (let i: number = 0; i < Math.min(3, pending.length); i++) {
      workers.push(worker());
    }
    await Promise.all(workers);
    return html.replace(/<img\b[^>]*>/gi, (tag: string): string => converted.get(tag) ?? tag);
  }

  private static async convertTag(tag: string, url: string): Promise<string> {
    const key: string = ArticleImageConverter.hash(url) + '.jpg';
    const failKey: string = ArticleImageConverter.hashKey(url);
    // Reuse already converted bytes: re-rendering the same article (font size /
    // dark mode change) used to hit the proxy again for every AVIF image.
    if (ArticleImageConverter.getBytes(key) === undefined
      && !ArticleImageConverter.failedKeys.has(failKey)) {
      let pending: Promise<ArrayBuffer | undefined> | undefined =
        ArticleImageConverter.fetchInFlight.get(key);
      if (pending === undefined) {
        const proxyUrl: string = ArticleImageConverter.PROXY + encodeURIComponent(url) +
          '&output=jpeg&w=800&q=80';
        pending = ArticleImageConverter.fetchBytes(proxyUrl);
        ArticleImageConverter.fetchInFlight.set(key, pending);
        const clear = (): void => { ArticleImageConverter.fetchInFlight.delete(key); };
        pending.then(clear, clear);
      }
      try {
        const bytes: ArrayBuffer | undefined = await pending;
        if (bytes === undefined) {
          // fetchBytes already blacklisted deterministic HTTP errors; a
          // transient transport failure (undefined without blacklist) stays
          // retryable.
          return tag;
        }
        ArticleImageConverter.putBytes(key, bytes);
      } catch (error) {
        Logger.error(`AVIF convert failed: ${(error as Error).message}`);
        return tag;
      }
    }
    // Strip srcset/sizes so the browser uses src (our virtual URL) instead of
    // the original .avif candidates.
    let clean: string = tag.replace(/\ssrcset\s*=\s*(["'])[^"']*\1/gi, '')
      .replace(/\ssizes\s*=\s*(["'])[^"']*\1/gi, '');
    clean = clean.replace(/\bsrc\s*=\s*(["'])[^"']+\1/i,
      `src="${ArticleImageConverter.VIRTUAL}${key}"`);
    return clean;
  }

  private static async fetchBytes(url: string): Promise<ArrayBuffer | undefined> {
    const request: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await request.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 15000,
        readTimeout: 15000,
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        // Deterministic proxy error (4xx/5xx): blacklist so re-render does not
        // re-hit the proxy. Transient transport errors (below) are NOT
        // blacklisted — a network blip must not disable the image for the
        // whole session.
        ArticleImageConverter.failedKeys.add(ArticleImageConverter.hashKey(url));
        return undefined;
      }
      return response.result as ArrayBuffer;
    } catch (error) {
      // Timeout / DNS / connection reset: transient — leave retryable.
      Logger.warn(`AVIF proxy fetch failed (transient): ${(error as Error).message}`);
      return undefined;
    } finally {
      request.destroy();
    }
  }

  private static hash(value: string): string {
    // A 32-bit hash collides on long URL lists and would serve the wrong image.
    return md5Hex(value).substring(0, 24);
  }

  /** failedKeys is keyed by the original URL (not the .jpg cache key). */
  private static hashKey(url: string): string {
    return ArticleImageConverter.hash(url);
  }
}
