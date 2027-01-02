import { http } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { common } from '@kit.AbilityKit';
import { CredentialCodec } from '../account/AccountModels';
import { Logger } from './Logger';
import { bumpTick } from './AppTicks';
import { isSafeFetchUrl } from './NetworkPolicy';

interface IconDiskEntry {
  name: string;
  mtime: number;
}

/** Two-level (memory + sandbox file) cache for remote feed icons. */
class FeedIconCacheImpl {
  /** Bound the in-memory path map: the sandbox file is the real cache, this map
   *  only avoids a statSync per row. Unbounded growth under many feeds/accounts
   *  or repeated add/remove cycles kept dead paths resident forever. */
  private static readonly MAX_MEMORY_ICONS: number = 200;
  // Bound the on-disk icon cache too: without a cap every dead feed URL left a
  // PNG behind forever.
  private static readonly MAX_DISK_ICONS: number = 240;
  private static readonly TRIM_TARGET: number = 200;
  private static readonly MAX_ICON_BYTES: number = 512 * 1024;
  private memory: Map<string, string> = new Map<string, string>();
  private inFlight: Set<string> = new Set<string>();
  /** URLs whose download got a deterministic HTTP error (4xx/5xx).
   *  Blacklisted like ArticleImageConverter.failedKeys: the URL is never
   *  retried for the rest of the session. Transient network failures
   *  (thrown errors) stay retryable. */
  private readonly failedUrls: Set<string> = new Set<string>();
  private tickTimer: number = -1;

  /** Touch an entry so frequently used icons survive LRU eviction. */
  private remember(url: string, path: string): void {
    this.memory.delete(url);
    this.memory.set(url, path);
    while (this.memory.size > FeedIconCacheImpl.MAX_MEMORY_ICONS) {
      const oldest: string | undefined = this.memory.keys().next().value;
      if (oldest === undefined) {
        break;
      }
      this.memory.delete(oldest);
    }
  }

  /** Delete the oldest cached icon files when the cache exceeds its cap. */
  private trimDiskCache(dir: string): void {
    try {
      const names: string[] = fs.listFileSync(dir);
      if (names.length <= FeedIconCacheImpl.MAX_DISK_ICONS) {
        return;
      }
      const entries: IconDiskEntry[] = [];
      for (const name of names) {
        try {
          const full: string = `${dir}/${name}`;
          const entry: IconDiskEntry = { name: name, mtime: fs.statSync(full).mtime };
          entries.push(entry);
        } catch (error) {
          // Entry vanished between list and stat.
        }
      }
      entries.sort((a: IconDiskEntry, b: IconDiskEntry): number => a.mtime - b.mtime);
      const removeCount: number = entries.length - FeedIconCacheImpl.TRIM_TARGET;
      for (let i: number = 0; i < removeCount; i++) {
        const full: string = `${dir}/${entries[i].name}`;
        try {
          fs.unlinkSync(full);
          this.forgetPath(full);
        } catch (error) {
          // Best effort; the next ensure() retries the trim.
        }
      }
    } catch (error) {
      // Cache directory unavailable/unreadable: skip trimming.
    }
  }

  private forgetPath(full: string): void {
    for (const key of Array.from(this.memory.keys())) {
      if (this.memory.get(key) === full) {
        this.memory.delete(key);
      }
    }
  }

  /** Coalesce icon-ready notifications: publishing one tick per icon made the
   *  article list rebuild its whole ForEach once per downloaded favicon. */
  private publishTick(): void {
    if (this.tickTimer >= 0) {
      return;
    }
    this.tickTimer = setTimeout(() => {
      this.tickTimer = -1;
      bumpTick('feedIconTick');
    }, 300);
  }

  private directory(context: common.Context): string {
    return `${context.filesDir}/feed_icons`;
  }

  private fileName(url: string): string {
    return `${CredentialCodec.md5Hex(url)}.png`;
  }

  /** Local path already known in memory (synchronous, safe to call from build()). */
  cachedPath(url: string): string {
    const path: string | undefined = this.memory.get(url);
    if (path === undefined) {
      return '';
    }
    // Touch to keep this entry near the end (LRU).
    this.memory.delete(url);
    this.memory.set(url, path);
    return path;
  }

  /** Ensure the icon is downloaded once; subsequent calls return the cached path. */
  async ensure(context: common.Context, url: string): Promise<string> {
    // Feed icon URLs are feed-controlled: reject local/private targets.
    if (!isSafeFetchUrl(url)) {
      return '';
    }
    if (this.failedUrls.has(url)) {
      return '';
    }
    const known: string = this.memory.get(url) ?? '';
    if (known.length > 0) {
      return known;
    }
    if (this.inFlight.has(url)) {
      return '';
    }
    this.inFlight.add(url);
    try {
      const dir: string = this.directory(context);
      try {
        fs.mkdirSync(dir, true);
      } catch (error) {
        // Directory already exists.
      }
      const path: string = `${dir}/${this.fileName(url)}`;
      try {
        if (fs.statSync(path).size > 0) {
          this.remember(url, path);
          return path;
        }
      } catch (error) {
        // File does not exist yet.
      }
      this.trimDiskCache(dir);

      const request: http.HttpRequest = http.createHttp();
      try {
        const response: http.HttpResponse = await request.request(url, {
          method: http.RequestMethod.GET,
          expectDataType: http.HttpDataType.ARRAY_BUFFER,
          connectTimeout: 10000,
          readTimeout: 10000,
          header: { 'User-Agent': 'Mozilla/5.0 ReadYou-Harmony' },
        });
        if (response.responseCode !== 200) {
          // Deterministic HTTP error (4xx/5xx): blacklist the URL so later
          // ensure() calls skip the request instead of re-fetching forever.
          if (response.responseCode >= 400 && response.responseCode < 600) {
            this.failedUrls.add(url);
          }
          return '';
        }
        const data: ArrayBuffer = response.result as ArrayBuffer;
        if (!data || data.byteLength === 0 || data.byteLength > FeedIconCacheImpl.MAX_ICON_BYTES) {
          return '';
        }
        const file = fs.openSync(path, fs.OpenMode.CREATE | fs.OpenMode.READ_WRITE);
        try {
          fs.truncateSync(file.fd, 0);
          fs.writeSync(file.fd, data);
        } finally {
          fs.closeSync(file);
        }
        this.remember(url, path);
        this.publishTick();
        return path;
      } finally {
        request.destroy();
      }
    } catch (error) {
      Logger.error(`Feed icon download failed: ${(error as Error).message} url=${url}`);
      return '';
    } finally {
      this.inFlight.delete(url);
    }
  }
}

export const feedIconCache: FeedIconCacheImpl = new FeedIconCacheImpl();
