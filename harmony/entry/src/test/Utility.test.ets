import { describe, it, expect } from '@ohos/hypium';
import { ReaderFont } from '../main/ets/common/ReaderFont';
import { FeedIcon } from '../main/ets/common/FeedIcon';
import { HtmlBuilder } from '../main/ets/rss/HtmlBuilder';
import { FeverApi } from '../main/ets/rss/FeverApi';
import { Article, Feed, filterFeedsByDrawer, defaultSettings } from '../main/ets/model/Models';
import { RemoteCredentials, emptyCredentials } from '../main/ets/account/AccountModels';
import { FULL_CONTENT_VERSION_MARKER } from '../main/ets/rss/FullContentFetcher';
import { WebViewHtml } from '../main/ets/rss/WebViewHtml';
import { XmlParser } from '../main/ets/rss/XmlParser';
import { md5Hex } from '../main/ets/common/Md5';
import { WebViewStyle } from '../main/ets/rss/WebViewStyle';
import { themeDivider } from '../main/ets/common/ThemePalette';
import { fitImageSize } from '../main/ets/common/ImageFit';
import { ContentInFlight, forEachLimited, SYNC_CONCURRENCY } from '../main/ets/rss/SyncRuntime';
import {
  FILTER_UNREAD, FILTER_STARRED, FILTER_ALL,
  READ_ALIGN_START, READ_ALIGN_END, READ_ALIGN_CENTER, READ_ALIGN_JUSTIFY,
  readerAlignCss, readerAlignLabel,
} from '../main/ets/common/Constants';

function makeArticle(o: Partial<Article>): Article {
  const a: Article = {
    id: o.id ?? 'a1', feedId: o.feedId ?? 'f1', feedTitle: o.feedTitle ?? 'Feed',
    title: o.title ?? 'Title', author: o.author ?? 'Author',
    link: o.link ?? 'https://example.com/a', summary: o.summary ?? 'Summary',
    content: o.content ?? 'Content', fullContent: o.fullContent ?? '',
    imageUrl: o.imageUrl ?? '', publishedAt: o.publishedAt ?? 1000,
    isRead: o.isRead ?? false, isStarred: o.isStarred ?? false,
  };
  return a;
}

function makeFeed(id: string, unread: number, starred: number): Feed {
  return {
    id: id, title: id, url: '', groupId: '', iconUrl: '', sortOrder: 0,
    unreadCount: unread, starredCount: starred,
  };
}

export default function utilityTest(): void {
  describe('ReaderFont', () => {
    it('detects virtual font URL', 0, () => {
      expect(ReaderFont.isVirtualUrl('https://x/__ry_font__/custom.ttf?v=1')).assertTrue();
      expect(ReaderFont.isVirtualUrl('https://example.com/font.ttf')).assertFalse();
    });

    it('virtualUrl has version param; empty path uses v=0', 0, () => {
      const url: string = ReaderFont.virtualUrl('');
      expect(url.indexOf('/__ry_font__/') >= 0).assertTrue();
      expect(url.indexOf('?v=0') >= 0).assertTrue();
    });

    it('exists returns false for empty path', 0, () => {
      expect(ReaderFont.exists('')).assertFalse();
    });
  });

  describe('FeedIcon', () => {
    it('empty url returns empty', 0, () => {
      expect(FeedIcon.src('')).assertEqual('');
    });

    it('data url passes through', 0, () => {
      expect(FeedIcon.src('data:image/png;base64,AAA')).assertEqual('data:image/png;base64,AAA');
    });

    it('base64 favicon gets data prefix', 0, () => {
      expect(FeedIcon.src('iVBORw0KGgo=')).assertEqual('data:image/png;base64,iVBORw0KGgo=');
    });

    it('Fever favicon keeps its real MIME type', 0, () => {
      expect(FeedIcon.src('image/png;base64,iVBORw0KGgo='))
        .assertEqual('data:image/png;base64,iVBORw0KGgo=');
      expect(FeedIcon.src('image/gif;base64,R0lGODlh'))
        .assertEqual('data:image/gif;base64,R0lGODlh');
      expect(FeedIcon.src('image/svg+xml;base64,PHN2Zz4='))
        .assertEqual('data:image/svg+xml;base64,PHN2Zz4=');
      expect(FeedIcon.src('data:image/png;base64,AAA'))
        .assertEqual('data:image/png;base64,AAA');
    });
  });

  describe('HtmlBuilder.escape', () => {
    it('escapes all HTML special chars', 0, () => {
      expect(HtmlBuilder.escape(`<a href="x">& 'y'</a>`))
        .assertEqual('&lt;a href=&quot;x&quot;&gt;&amp; &#39;y&#39;&lt;/a&gt;');
    });

    it('empty string stays empty', 0, () => {
      expect(HtmlBuilder.escape('')).assertEqual('');
    });
  });

  describe('HtmlBuilder.build', () => {
    it('falls back to content when fullContent empty', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle({ content: 'BODY_CONTENT' }), false, 16, 16, 1.5, 'sans-serif'
      );
      expect(html.indexOf('BODY_CONTENT') >= 0).assertTrue();
    });

    it('strips version marker from full content', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle({ fullContent: `${FULL_CONTENT_VERSION_MARKER}FULL_TEXT` }),
        false, 16, 16, 1.5, 'sans-serif'
      );
      expect(html.indexOf('FULL_TEXT') >= 0).assertTrue();
      expect(html.indexOf(FULL_CONTENT_VERSION_MARKER) >= 0).assertFalse();
    });

    it('escapes title and renders h1', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle({ title: '<b>Title</b>', summary: 'S' }), false, 16, 16, 1.5, 'sans-serif'
      );
      expect(html.indexOf('&lt;b&gt;Title&lt;/b&gt;') >= 0).assertTrue();
      expect(html.indexOf('article-title') >= 0).assertTrue();
    });

    it('escapes summary fallback and converts newlines', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle({ content: '', summary: 'line1\nline2' }), false, 16, 16, 1.5, 'sans-serif'
      );
      expect(html.indexOf('line1<br/>line2') >= 0).assertTrue();
    });

    it('normalizes protocol-relative image URLs', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle({ content: '<img src="//cdn.example.com/a.jpg"/>' }),
        false, 16, 16, 1.5, 'sans-serif'
      );
      expect(html.indexOf('https://cdn.example.com/a.jpg') >= 0).assertTrue();
    });

    it('replaces placeholder src with data-original (lazy images)', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle({ content: '<img src="placeholder.gif" data-original="https://real.com/big.jpg"/>' }),
        false, 16, 16, 1.5, 'sans-serif'
      );
      expect(html.indexOf('https://real.com/big.jpg') >= 0).assertTrue();
      expect(html.indexOf('placeholder.gif') >= 0).assertFalse();
      // The <img> tag itself must have src replaced (the reader script still
      // mentions data-original, so check the img tag specifically).
      expect(html.indexOf('src="https://real.com/big.jpg"') >= 0).assertTrue();
    });

    it('strips percentage padding used for aspect-ratio hacks', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle({ content: '<div style="padding-top: 56.25%;">x</div>' }),
        false, 16, 16, 1.5, 'sans-serif'
      );
      expect(html.indexOf('56.25%') >= 0).assertFalse();
    });

    it('collapses empty paragraphs', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle({ content: '<p>keep</p><p></p><p><br/></p>' }),
        false, 16, 16, 1.5, 'sans-serif'
      );
      expect(html.indexOf('keep') >= 0).assertTrue();
      // Empty <p></p> and <p><br/></p> should be removed.
      expect(html.indexOf('<p></p>') >= 0).assertFalse();
    });
  });

  describe('md5Hex (Fever api key)', () => {
    it('matches RFC vectors', 0, () => {
      expect(md5Hex('')).assertEqual('d41d8cd98f00b204e9800998ecf8427e');
      expect(md5Hex('abc')).assertEqual('900150983cd24fb0d6963f7d28e17f72');
    });

    it('handles Fever credentials with UTF-8 characters', 0, () => {
      expect(md5Hex('junytang:test')).assertEqual('82208dbfe59dea439002d662cae184c8');
      expect(md5Hex('密码:123')).assertEqual('8bee4309e70e33252be9c5b73e56d15b');
    });
  });

  describe('ImageFit', () => {
    it('fits a wide image to the area width and keeps aspect ratio', 0, () => {
      const fitted = fitImageSize(400, 200, 300, 500);
      expect(fitted.width).assertEqual(300);
      expect(fitted.height).assertEqual(150);
    });

    it('fits a tall image to the area height and never upscales', 0, () => {
      const fitted = fitImageSize(200, 400, 500, 300);
      expect(fitted.width).assertEqual(150);
      expect(fitted.height).assertEqual(300);
      const small = fitImageSize(100, 50, 500, 500);
      expect(small.width).assertEqual(100);
      expect(small.height).assertEqual(50);
    });

    it('returns zero size for invalid inputs', 0, () => {
      expect(fitImageSize(0, 100, 300, 300).width).assertEqual(0);
      expect(fitImageSize(100, 100, 0, 300).height).assertEqual(0);
    });
  });

  describe('XmlParser.normalizeFullWidth', () => {
    it('converts fullwidth slashes and colons in feed titles', 0, () => {
      const title: string = 'https:／／www.buzzing.cc／lite／feed.xml';
      expect(XmlParser.normalizeFullWidth(title))
        .assertEqual('https://www.buzzing.cc/lite/feed.xml');
    });

    it('keeps normal titles and Chinese text unchanged', 0, () => {
      expect(XmlParser.normalizeFullWidth('IT之家')).assertEqual('IT之家');
      expect(XmlParser.normalizeFullWidth('https://sspai.com/feed'))
        .assertEqual('https://sspai.com/feed');
    });
  });

  describe('Reader typography settings', () => {
    it('alignment values map to CSS and UI labels', 0, () => {
      expect(readerAlignCss(READ_ALIGN_START)).assertEqual('start');
      expect(readerAlignCss(READ_ALIGN_END)).assertEqual('end');
      expect(readerAlignCss(READ_ALIGN_CENTER)).assertEqual('center');
      expect(readerAlignCss(READ_ALIGN_JUSTIFY)).assertEqual('justify');
      // I18n is uninitialised under Hypium, so t() returns the resource key.
      expect(readerAlignLabel(READ_ALIGN_JUSTIFY)).assertEqual('align_justify');
      // Unknown values fall back to the default rather than emitting bad CSS.
      expect(readerAlignCss(99)).assertEqual('start');
    });

    it('video embeds span the full reader width with a 16:9 box', 0, () => {
      const css: string = WebViewStyle.get(false, 17, 'sans-serif', 16, 1.75);
      expect(css.indexOf('iframe, video, embed, object {') >= 0).assertTrue();
      expect(css.indexOf('width: calc(100% + 2 * var(--text-margin) - 2 * var(--img-margin)) !important;') >= 0).assertTrue();
      expect(css.indexOf('iframe { aspect-ratio: 16 / 9 !important; }') >= 0).assertTrue();
    });

    it('WebViewStyle uses letter spacing and alignment arguments', 0, () => {
      const css: string = WebViewStyle.get(false, 17, 'sans-serif', 16, 1.75, 1.2, 3);
      expect(css.indexOf('--letter-spacing: 1.2px;') >= 0).assertTrue();
      expect(css.indexOf('--text-align: justify;') >= 0).assertTrue();
      const defaults: string = WebViewStyle.get(false, 17, 'sans-serif', 16, 1.75);
      expect(defaults.indexOf('--letter-spacing: 0.5px;') >= 0).assertTrue();
      expect(defaults.indexOf('--text-align: start;') >= 0).assertTrue();
      expect(defaults.indexOf('--letter-spacing: 0px;') >= 0).assertFalse();
    });

    it('HtmlBuilder passes typography through to the generated CSS', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle({ content: 'BODY' }), false, 16, 16, 1.5,
        'sans-serif', 2, READ_ALIGN_CENTER
      );
      expect(html.indexOf('--letter-spacing: 2px;') >= 0).assertTrue();
      expect(html.indexOf('--text-align: center;') >= 0).assertTrue();
    });

    it('settings preview is rendered by the same HtmlBuilder pipeline', 0, () => {
      const preview: string = HtmlBuilder.buildPreview(
        false, 17, 16, 1.75, 'sans-serif', 1.2, READ_ALIGN_JUSTIFY
      );
      expect(preview.indexOf('--letter-spacing: 1.2px;') >= 0).assertTrue();
      expect(preview.indexOf('--text-align: justify;') >= 0).assertTrue();
      expect(preview.indexOf('article-title') >= 0).assertTrue();
      // Sample headings come from the localised preview strings (keys here,
      // since I18n has no resource manager under Hypium).
      expect(preview.indexOf('reader_preview_h1') >= 0).assertTrue();
      expect(preview.indexOf('reader_preview_h2') >= 0).assertTrue();
      expect(preview.indexOf('reader_preview_h3') >= 0).assertTrue();
    });

    it('CSS variables are exposed for in-place preview updates', 0, () => {
      const vars: Map<string, string> = WebViewStyle.variables(
        false, 18, 'serif', 20, 2, 1.3, READ_ALIGN_END
      );
      expect(vars.get('--font-size') ?? '').assertEqual('18px');
      expect(vars.get('--text-margin') ?? '').assertEqual('20px');
      expect(vars.get('--letter-spacing') ?? '').assertEqual('1.3px');
      expect(vars.get('--text-align') ?? '').assertEqual('end');
      expect(vars.get('--line-height') ?? '').assertEqual('2');
      // Even table rows use the theme's divider color (default palette).
      expect(vars.get('--table-row-even-bg') ?? '')
        .assertEqual(themeDivider(0, false));
    });

    it('applyVariables rewrites styles in place without reloading the document', 0, () => {
      const vars: Map<string, string> = new Map<string, string>();
      vars.set('--font-size', '20px');
      vars.set('--font-family', '"serif", "HarmonyOS Sans SC", sans-serif');
      const script: string = WebViewHtml.applyVariables(vars);
      expect(script.indexOf('document.documentElement.style') >= 0).assertTrue();
      expect(script.indexOf('setProperty') >= 0).assertTrue();
      expect(script.indexOf('--font-size') >= 0).assertTrue();
      expect(script.indexOf('loadData') >= 0).assertFalse();
    });

    it('article title is larger than in-article headings and has top spacing', 0, () => {
      const css: string = WebViewStyle.get(false, 17, 'sans-serif', 16, 1.75);
      expect(css.indexOf('font-size: calc(var(--font-size) * 1.35) !important;') >= 0).assertTrue();
      expect(css.indexOf('h1 { font-size: calc(var(--font-size) * 1.2) !important; }') >= 0).assertTrue();
      expect(css.indexOf('h2 { font-size: calc(var(--font-size) * 1.12) !important; }') >= 0).assertTrue();
      expect(css.indexOf('h3 { font-size: calc(var(--font-size) * 1.05) !important; }') >= 0).assertTrue();
      expect(css.indexOf('margin-top: 0.8em !important;') >= 0).assertTrue();
    });
  });

  describe('FeverApi.decodeHtml', () => {
    it('decodes entities in plain text', 0, () => {
      expect(FeverApi.decodeHtml('<p>A &amp; B</p>')).assertEqual('A & B');
    });

    it('empty / undefined returns empty', 0, () => {
      expect(FeverApi.decodeHtml(undefined)).assertEqual('');
      expect(FeverApi.decodeHtml('')).assertEqual('');
    });
  });

  describe('Models helpers', () => {
    it('defaultSettings has expected defaults', 0, () => {
      const s = defaultSettings();
      expect(s.markReadOnScroll).assertFalse();
      expect(s.fetchBatchSize).assertEqual(100);
      expect(s.readingTextLetterSpacing).assertEqual(0.5);
      expect(s.readingTextAlign).assertEqual(READ_ALIGN_START);
    });
  });

  describe('Models helpers drawer filter', () => {
    it('filterFeedsByDrawer filters unread and starred', 0, () => {
      const feeds: Feed[] = [
        { id: '1', title: 'A', url: 'u1', groupId: '', iconUrl: '', sortOrder: 0, unreadCount: 3, starredCount: 0 },
        { id: '2', title: 'B', url: 'u2', groupId: '', iconUrl: '', sortOrder: 0, unreadCount: 0, starredCount: 0 },
        { id: '3', title: 'C', url: 'u3', groupId: '', iconUrl: '', sortOrder: 0, unreadCount: 0, starredCount: 2 },
      ];
      expect(filterFeedsByDrawer(feeds, FILTER_UNREAD).length).assertEqual(1);
      expect(filterFeedsByDrawer(feeds, FILTER_STARRED).length).assertEqual(1);
      expect(filterFeedsByDrawer(feeds, FILTER_ALL).length).assertEqual(3);
    });

    it('filterFeedsByDrawer keeps exempt (loading/failed) feeds despite no count', 0, () => {
      const feeds: Feed[] = [
        { id: '1', title: 'A', url: 'u1', groupId: '', iconUrl: '', sortOrder: 0, unreadCount: 3, starredCount: 0 },
        { id: '2', title: 'B', url: 'u2', groupId: '', iconUrl: '', sortOrder: 0, unreadCount: 0, starredCount: 0 },
        { id: '3', title: 'C', url: 'u3', groupId: '', iconUrl: '', sortOrder: 0, unreadCount: 0, starredCount: 2 },
      ];
      const keepB = (feed: Feed): boolean => feed.id === '2';
      expect(filterFeedsByDrawer(feeds, FILTER_UNREAD, keepB).length).assertEqual(2);
      expect(filterFeedsByDrawer(feeds, FILTER_STARRED, keepB).length).assertEqual(2);
      // The exemption never adds rows that are not in the source list.
      expect(filterFeedsByDrawer(feeds, FILTER_ALL, keepB).length).assertEqual(3);
    });
  });

  describe('RemoteCredentials', () => {
    it('emptyCredentials has blank fields', 0, () => {
      const c: RemoteCredentials = emptyCredentials();
      expect(c.serverUrl).assertEqual('');
      expect(c.username).assertEqual('');
      expect(c.password).assertEqual('');
      expect(c.clientCertificateAlias).assertEqual('');
    });
  });

  describe('WebViewHtml.fill', () => {
    it('replaces all 4 placeholders with style/base/body/script', 0, () => {
      const html: string = WebViewHtml.fill('CSS_HERE', 'https://base.com/', 'BODY_HERE');
      expect(html.indexOf('CSS_HERE') >= 0).assertTrue();
      expect(html.indexOf('BODY_HERE') >= 0).assertTrue();
      expect(html.indexOf('https://base.com/') >= 0).assertTrue();
      // Script placeholder replaced (SCRIPT contains the reader init script).
      expect(html.indexOf('<base href=') >= 0).assertTrue();
      expect(html.indexOf('%s') >= 0).assertFalse();
    });

    it('does not interpret $& or $` sequences in article HTML', 0, () => {
      const body: string = '<p>price $& dollar $` tick $\' end</p>';
      const html: string = WebViewHtml.fill('css', 'https://b/', body);
      expect(html.indexOf(body) >= 0).assertTrue();
    });

    it('body script keeps MutationObserver and font-ready logic', 0, () => {
      expect(WebViewHtml.SCRIPT.indexOf('MutationObserver') >= 0).assertTrue();
      expect(WebViewHtml.SCRIPT.indexOf('document.fonts.ready') >= 0).assertTrue();
      expect(WebViewHtml.SCRIPT.indexOf('readYouBridge') >= 0).assertTrue();
    });

    it('body script wires image taps to the native zoom viewer', 0, () => {
      expect(WebViewHtml.SCRIPT.indexOf('onImageClick') >= 0).assertTrue();
      expect(WebViewHtml.SCRIPT.indexOf('getBoundingClientRect') >= 0).assertTrue();
      expect(WebViewHtml.SCRIPT.indexOf('data-ry-zoom') >= 0).assertTrue();
      expect(WebViewHtml.SCRIPT.indexOf('onLinkClick') >= 0).assertTrue();
      // Linked images must keep their link behaviour instead of zooming.
      expect(WebViewHtml.SCRIPT.indexOf('closest("a")') >= 0).assertTrue();
    });
  });

  describe('SyncRuntime shared policy', () => {
    it('caps concurrent work and visits every item exactly once', 0, async () => {
      const items: number[] = [];
      for (let i: number = 0; i < 20; i++) {
        items.push(i);
      }
      const seen: number[] = [];
      let active: number = 0;
      let peak: number = 0;
      await forEachLimited(items, async (item: number): Promise<void> => {
        active++;
        if (active > peak) peak = active;
        seen.push(item);
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 1);
        });
        active--;
      });
      expect(seen.length).assertEqual(20);
      seen.sort((a: number, b: number): number => a - b);
      for (let i: number = 0; i < 20; i++) {
        expect(seen[i]).assertEqual(i);
      }
      expect(peak <= SYNC_CONCURRENCY).assertTrue();
    });

    it('de-duplicates identical in-flight content requests', 0, async () => {
      const registry: ContentInFlight = new ContentInFlight();
      let calls: number = 0;
      const action = async (): Promise<string> => {
        calls++;
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 5);
        });
        return 'body';
      };
      const results: string[] = await Promise.all([
        registry.run('id1', action), registry.run('id1', action),
      ]);
      expect(results[0]).assertEqual('body');
      expect(results[1]).assertEqual('body');
      expect(calls).assertEqual(1);
      // After completion a new request starts fresh.
      await registry.run('id1', action);
      expect(calls).assertEqual(2);
    });

    it('start stagger separates lockstep worker entries', 0, async () => {
      // batchCount <= limit: without a stagger every worker claims at t=0 and
      // equal-duration batches commit in lockstep, collapsing the per-batch UI
      // refresh into one jump. Slot k must wait k * startStaggerMs first.
      // Workers block on an external gate until every staggered slot has
      // claimed: a finishing slot 0 would legitimately re-claim the next item
      // (fine in production, where commits then spread by batch duration) and
      // would make the start gaps timing-dependent here.
      const starts: number[] = [];
      let release: () => void = (): void => {};
      const gate: Promise<void> = new Promise<void>((resolve: () => void): void => {
        release = resolve;
      });
      setTimeout((): void => { release(); }, 400);
      await forEachLimited([0, 1, 2], async (item: number): Promise<void> => {
        starts.push(Date.now());
        await gate;
      }, 3, 60);
      expect(starts.length).assertEqual(3);
      // 60ms requested; 40ms floor leaves margin for timer rounding. Timers
      // never fire early, so load can only widen the gaps.
      expect(starts[1] - starts[0] >= 40).assertTrue();
      expect(starts[2] - starts[1] >= 40).assertTrue();
    });

    it('start stagger keeps single-item runs delay-free', 0, async () => {
      const began: number = Date.now();
      await forEachLimited([0], async (item: number): Promise<void> => {
        await new Promise<void>((resolve: () => void): void => {
          setTimeout(resolve, 1);
        });
      }, 3, 60000);
      // Slot 0 is never delayed; a 60s stagger must not stall a 1-item run.
      expect(Date.now() - began < 5000).assertTrue();
    });
  });
}
