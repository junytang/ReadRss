import { http } from '@kit.NetworkKit';
import { util, taskpool } from '@kit.ArkTS';
import { Logger } from '../common/Logger';
import { isSafeFetchUrl } from '../common/NetworkPolicy';
import {
  cleanArticleHtml,
  classAndId as classAndIdImpl,
  maskScripts as maskScriptsImpl,
  FULL_CONTENT_VERSION_MARKER,
} from './ArticleExtractor';

export { FULL_CONTENT_VERSION_MARKER };

/**
 * Lightweight stand-in for Android's Readability4J-based article extraction.
 * Removes page chrome before returning the article body HTML. The pure
 * extraction pipeline lives in ArticleExtractor so it can run in a TaskPool
 * worker (a @Concurrent function may only call imported functions).
 */
export class FullContentFetcher {
  /** Cap a single article page at 2 MB before decode/parse. Decode + comment
   *  strip + script mask + DOM tree each hold a copy of the page on the shared
   *  JS heap, so one 4 MB page peaked at tens of MB; 2 MB keeps virtually all
   *  real articles (bodies are typically 100-500 KB) while halving the worst
   *  case that caused the shared-heap OOM during scroll prefetch. */
  private static readonly MAX_HTML_BYTES: number = 2 * 1024 * 1024;
  static async fetch(url: string, title: string): Promise<string> {
    // Article links come from untrusted feed content: never fetch loopback,
    // private-network or link-local targets (SSRF).
    if (!isSafeFetchUrl(url)) {
      return '';
    }
    const request: http.HttpRequest = http.createHttp();
    try {
      const response: http.HttpResponse = await request.request(url, {
        method: http.RequestMethod.GET,
        expectDataType: http.HttpDataType.ARRAY_BUFFER,
        connectTimeout: 10000,
        readTimeout: 10000,
        header: {
          'User-Agent': 'Mozilla/5.0 (compatible; ReadYou-Harmony/0.1)',
          'Accept': 'text/html,application/xhtml+xml',
        },
      });
      if (response.responseCode < 200 || response.responseCode >= 300) {
        return '';
      }
      const bytes: ArrayBuffer = response.result as ArrayBuffer;
      // A broken/huge page must not be fully decoded and parsed into memory.
      if (bytes.byteLength > FullContentFetcher.MAX_HTML_BYTES) {
        Logger.warn(`Full content too large: ${bytes.byteLength} bytes`);
        return '';
      }
      const charset: string = FullContentFetcher.detectCharset(response, bytes);
      const html: string = FullContentFetcher.decode(bytes, charset);
      // DOM scoring/serialisation is CPU-heavy on the shared JS thread; run it
      // in a TaskPool worker when available and fall back inline otherwise.
      try {
        const extracted: string = String(await taskpool.execute(cleanArticleInTaskPool, html, title));
        return extracted;
      } catch (poolError) {
        Logger.warn(`TaskPool extraction unavailable, running inline: ${(poolError as Error).message}`);
        return cleanArticleHtml(html, title);
      }
    } catch (error) {
      // A slow/unreachable origin page is an expected, non-fatal case: the
      // caller keeps the server-provided summary. Don't log it as an error —
      // the background prefetcher retries many articles and would flood ERROR.
      Logger.warn(`Full content fetch failed: ${(error as Error).message}`);
      return '';
    } finally {
      request.destroy();
    }
  }

  /** Detect charset from Content-Type header, then from the HTML <meta> tag. */
  private static detectCharset(response: http.HttpResponse, bytes: ArrayBuffer): string {
    // response.header is an object on older APIs and a Map on newer ones;
    // stringifying covers both without depending on either type.
    let charset: string = FullContentFetcher.charsetFrom(JSON.stringify(response.header));
    if (charset.length > 0) {
      return charset;
    }
    // Read the leading part of the document for <meta charset=...>. The charset
    // declaration itself is ASCII, so a UTF-8 decode is safe here.
    const headBytes: ArrayBuffer = bytes.byteLength > 2048
      ? bytes.slice(0, 2048) : bytes;
    let head: string = '';
    try {
      const decoder: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
      head = decoder.decodeToString(new Uint8Array(headBytes));
    } catch (error) {
      head = '';
    }
    charset = FullContentFetcher.charsetFrom(head);
    return charset.length > 0 ? charset : 'utf-8';
  }

  static charsetFrom(value: string): string {
    const match: Array<string> | null =
      value.match(/charset\s*=\s*["']?\s*([\w-]+)/i);
    if (match === null || match.length < 2) {
      return '';
    }
    return match[1].toLowerCase();
  }

  private static decode(bytes: ArrayBuffer, charset: string): string {
    // TextDecoder labels include 'gbk', 'gb2312', 'utf-8', etc.
    const label: string = charset.length > 0 ? charset : 'utf-8';
    try {
      const decoder: util.TextDecoder = util.TextDecoder.create(label, { ignoreBOM: true });
      return decoder.decodeToString(new Uint8Array(bytes));
    } catch (error) {
      Logger.warn(`Unsupported charset ${label}, falling back to utf-8`);
      const fallback: util.TextDecoder = util.TextDecoder.create('utf-8', { ignoreBOM: true });
      return fallback.decodeToString(new Uint8Array(bytes));
    }
  }

  /** Exposed for tests (implementation lives in ArticleExtractor). */
  static classAndId(attrs: string): string {
    return classAndIdImpl(attrs);
  }

  /** Exposed for tests (implementation lives in ArticleExtractor). */
  static maskScripts(html: string): string {
    return maskScriptsImpl(html);
  }
}

/** TaskPool entry: arguments/return are plain strings (structured-clone safe).
 *  Calls the IMPORTED extractor — a @Concurrent function cannot call other
 *  functions declared in the same file. */
@Concurrent
function cleanArticleInTaskPool(html: string, title: string): string {
  return cleanArticleHtml(html, title);
}
