import { describe, it, expect } from '@ohos/hypium';
import {
  Article, FilterRule, FILTER_ACTION_HIDE, FILTER_ACTION_READ, FILTER_ACTION_STAR,
  FILTER_FIELD_ANY, FILTER_FIELD_AUTHOR, FILTER_FIELD_CONTENT, FILTER_FIELD_TITLE,
  FILTER_MATCH_CONTAINS, FILTER_MATCH_REGEX,
} from '../main/ets/model/Models';
import { evaluateFilterRules, isValidRegex } from '../main/ets/rss/FilterRules';
import {
  discoverFeed, extractFeedLinks, guessFeedPaths, looksLikeFeedText, resolveUrl, DiscoveredFeed,
} from '../main/ets/rss/FeedDiscovery';
import { FeedFetchResult } from '../main/ets/rss/SubscribeSupport';
import { ParsedFeed, RssParser } from '../main/ets/rss/RssParser';
import { parseCustomHeaders, isAllowedHeaderName } from '../main/ets/rss/FeedAuth';
import { notificationIdForFeed } from '../main/ets/common/NotificationSummary';

function articleOf(title: string, content: string, author: string, link: string): Article {
  return {
    id: 'a1', feedId: 'f1', feedTitle: '源', title: title, author: author, link: link,
    summary: content.substring(0, 40), content: content, fullContent: '', imageUrl: '',
    publishedAt: 0, isRead: false, isStarred: false,
  };
}

function ruleOf(
  pattern: string, field: number, matchMode: number, action: number, enabled: boolean = true,
  feedId: string = ''
): FilterRule {
  return {
    id: 'r1', feedId: feedId, field: field, matchMode: matchMode, pattern: pattern,
    action: action, enabled: enabled,
  };
}

const HTML_WITH_LINK: string = `<!doctype html><html><head>
  <title>Site</title>
  <link rel="stylesheet" href="/style.css">
  <link rel="alternate" type="application/rss+xml" title="RSS" href="/feed">
  <link rel="alternate" type="application/atom+xml" href="https://other.example/atom.xml">
</head><body><p>Hello</p></body></html>`;

const RSS_SMALL: string = `<?xml version="1.0"?>
<rss version="2.0"><channel><title>发现源</title>
<item><title>A</title><link>https://site.example/1</link></item>
</channel></rss>`;

const JSON_FEED: string = `{
  "version": "https://jsonfeed.org/version/1.1",
  "title": "JSON 源",
  "home_page_url": "https://json.example/",
  "icon": "https://json.example/icon.png",
  "items": [
    {
      "id": "1",
      "url": "https://json.example/posts/1",
      "title": "第一篇",
      "content_html": "<p>Hello <b>world</b></p>",
      "summary": "摘要一",
      "date_published": "2026-11-23T12:00:00Z",
      "authors": [{ "name": "作者甲" }],
      "image": "https://json.example/img.png"
    },
    {
      "id": "2",
      "url": "https://json.example/posts/2",
      "title": "第二篇",
      "content_text": "Line one\\nLine two <tag>",
      "date_modified": "2026-11-24T08:30:00Z",
      "author": { "name": "作者乙" }
    }
  ]
}`;

function feedResult(url: string, text: string, contentType: string): FeedFetchResult {
  return { status: 200, text: text, etag: '', lastModified: '', contentType: contentType, finalUrl: url };
}

/** Filter rules, feed discovery, JSON Feed parsing, per-feed auth header
 *  parsing and per-feed notification id derivation. */
export default function feedFeaturesTest(): void {
  describe('FilterRules', () => {
    it('marks read on a case-insensitive contains match', 0, () => {
      const article: Article = articleOf('Weekly Sponsor Post', 'body', 'ann', 'https://e.com/1');
      const outcome = evaluateFilterRules(article, [
        ruleOf('sponsor', FILTER_FIELD_TITLE, FILTER_MATCH_CONTAINS, FILTER_ACTION_READ),
      ]);
      expect(outcome.markRead).assertTrue();
      expect(outcome.hidden).assertFalse();
      expect(outcome.star).assertFalse();
    });

    it('stars on a regex match in the content field', 0, () => {
      const article: Article = articleOf('Release', 'Version 2.0 is out', 'ann', 'https://e.com/2');
      const outcome = evaluateFilterRules(article, [
        ruleOf('version\\s+\\d+\\.\\d+', FILTER_FIELD_CONTENT, FILTER_MATCH_REGEX, FILTER_ACTION_STAR),
      ]);
      expect(outcome.star).assertTrue();
      expect(outcome.markRead).assertFalse();
    });

    it('hides when a hide rule matches and accumulates actions', 0, () => {
      const article: Article = articleOf('Sale', 'buy now', 'shop', 'https://e.com/3');
      const outcome = evaluateFilterRules(article, [
        ruleOf('sale', FILTER_FIELD_ANY, FILTER_MATCH_CONTAINS, FILTER_ACTION_HIDE),
        ruleOf('buy', FILTER_FIELD_ANY, FILTER_MATCH_CONTAINS, FILTER_ACTION_READ),
        ruleOf('shop', FILTER_FIELD_AUTHOR, FILTER_MATCH_CONTAINS, FILTER_ACTION_STAR),
      ]);
      expect(outcome.hidden).assertTrue();
      expect(outcome.markRead).assertTrue();
      expect(outcome.star).assertTrue();
    });

    it('ignores disabled rules and invalid regex patterns', 0, () => {
      const article: Article = articleOf('Title', 'body', 'ann', 'https://e.com/4');
      const outcome = evaluateFilterRules(article, [
        ruleOf('Title', FILTER_FIELD_TITLE, FILTER_MATCH_CONTAINS, FILTER_ACTION_HIDE, false),
        ruleOf('[unclosed', FILTER_FIELD_TITLE, FILTER_MATCH_REGEX, FILTER_ACTION_HIDE, true),
      ]);
      expect(outcome.hidden).assertFalse();
      expect(isValidRegex('[unclosed')).assertFalse();
      expect(isValidRegex('^foo\\d+$')).assertTrue();
    });

    it('scopes a feed-specific rule to that feed only', 0, () => {
      const article: Article = articleOf('Title', 'body', 'ann', 'https://e.com/5');
      const other = evaluateFilterRules(article, [
        ruleOf('Title', FILTER_FIELD_TITLE, FILTER_MATCH_CONTAINS, FILTER_ACTION_HIDE, true, 'f2'),
      ]);
      expect(other.hidden).assertFalse();
      const same = evaluateFilterRules(article, [
        ruleOf('Title', FILTER_FIELD_TITLE, FILTER_MATCH_CONTAINS, FILTER_ACTION_HIDE, true, 'f1'),
      ]);
      expect(same.hidden).assertTrue();
    });
  });

  describe('FeedDiscovery', () => {
    it('recognises RSS, Atom, RDF and JSON Feed bodies but not HTML', 0, () => {
      expect(looksLikeFeedText(RSS_SMALL)).assertTrue();
      expect(looksLikeFeedText('<?xml version="1.0"?><feed xmlns="http://www.w3.org/2005/Atom"><title>x</title></feed>'))
        .assertTrue();
      expect(looksLikeFeedText('<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#"></rdf:RDF>'))
        .assertTrue();
      expect(looksLikeFeedText(JSON_FEED)).assertTrue();
      expect(looksLikeFeedText(HTML_WITH_LINK)).assertFalse();
      expect(looksLikeFeedText('   ')).assertFalse();
      expect(looksLikeFeedText('{"hello":"world"}')).assertFalse();
    });

    it('extracts advertised feed links in document order', 0, () => {
      const links: string[] = extractFeedLinks(HTML_WITH_LINK, 'https://site.example/');
      expect(links.length).assertEqual(2);
      expect(links[0]).assertEqual('https://site.example/feed');
      expect(links[1]).assertEqual('https://other.example/atom.xml');
    });

    it('resolves relative, root-relative, protocol-relative and parent links', 0, () => {
      expect(resolveUrl('https://a.example/blog/post', 'feed.xml'))
        .assertEqual('https://a.example/blog/feed.xml');
      expect(resolveUrl('https://a.example/blog/post', '../rss.xml'))
        .assertEqual('https://a.example/rss.xml');
      expect(resolveUrl('https://a.example/blog/post', '/feed')).assertEqual('https://a.example/feed');
      expect(resolveUrl('https://a.example/blog/post', '//cdn.example/feed'))
        .assertEqual('https://cdn.example/feed');
      expect(resolveUrl('https://a.example/blog/post', 'javascript:alert(1)')).assertEqual('');
      expect(resolveUrl('https://a.example/blog/post', '?only=query')).assertEqual('');
    });

    it('guesses well-known paths at the origin without repeating the input', 0, () => {
      const paths: string[] = guessFeedPaths('https://site.example/feed');
      expect(paths.indexOf('https://site.example/feed.json') >= 0).assertTrue();
      expect(paths.indexOf('https://site.example/rss.xml') >= 0).assertTrue();
      expect(paths.indexOf('https://site.example/feed')).assertEqual(-1);
    });

    it('discovers the advertised feed from a site page', 0, async () => {
      const fetcher = async (url: string): Promise<FeedFetchResult> => {
        if (url === 'https://site.example/') {
          return feedResult(url, HTML_WITH_LINK, 'text/html');
        }
        if (url === 'https://site.example/feed') {
          return feedResult(url, RSS_SMALL, 'application/rss+xml');
        }
        throw new Error('HTTP 404');
      };
      const found: DiscoveredFeed = await discoverFeed('https://site.example/', fetcher);
      expect(found.url).assertEqual('https://site.example/feed');
      expect(found.text.indexOf('<rss') >= 0).assertTrue();
    });

    it('falls back to well-known paths when no link is advertised', 0, async () => {
      const fetcher = async (url: string): Promise<FeedFetchResult> => {
        if (url === 'https://bare.example/') {
          return feedResult(url, '<html><head><title>x</title></head><body></body></html>', 'text/html');
        }
        if (url === 'https://bare.example/feed.json') {
          return feedResult(url, JSON_FEED, 'application/feed+json');
        }
        throw new Error('HTTP 404');
      };
      const found: DiscoveredFeed = await discoverFeed('https://bare.example/', fetcher);
      expect(found.url).assertEqual('https://bare.example/feed.json');
    });

    it('returns the URL itself when it is already a feed', 0, async () => {
      const fetcher = async (url: string): Promise<FeedFetchResult> => {
        return feedResult(url, RSS_SMALL, 'application/rss+xml');
      };
      const found: DiscoveredFeed = await discoverFeed('https://direct.example/rss', fetcher);
      expect(found.url).assertEqual('https://direct.example/rss');
    });

    it('throws a localised error when nothing is found', 0, async () => {
      let failed: boolean = false;
      const fetcher = async (url: string): Promise<FeedFetchResult> => {
        return feedResult(url, '<html><body>no feeds</body></html>', 'text/html');
      };
      try {
        await discoverFeed('https://empty.example/', fetcher);
      } catch (error) {
        failed = true;
      }
      expect(failed).assertTrue();
    });
  });

  describe('JSON Feed parser', () => {
    it('maps JSON Feed 1.1 items into articles', 0, () => {
      const feed: ParsedFeed = new RssParser().parse(JSON_FEED, 'feed-j', 'fallback');
      expect(feed.title).assertEqual('JSON 源');
      expect(feed.siteUrl).assertEqual('https://json.example/');
      expect(feed.iconUrl).assertEqual('https://json.example/icon.png');
      expect(feed.articles.length).assertEqual(2);
      const first: Article = feed.articles[0];
      expect(first.id).assertEqual('feed-j|1');
      expect(first.title).assertEqual('第一篇');
      expect(first.link).assertEqual('https://json.example/posts/1');
      expect(first.content).assertEqual('<p>Hello <b>world</b></p>');
      expect(first.summary).assertEqual('摘要一');
      expect(first.author).assertEqual('作者甲');
      expect(first.imageUrl).assertEqual('https://json.example/img.png');
      expect(first.publishedAt > 0).assertTrue();
    });

    it('escapes content_text to HTML and falls back to author.name', 0, () => {
      const feed: ParsedFeed = new RssParser().parse(JSON_FEED, 'feed-j', 'fallback');
      const second: Article = feed.articles[1];
      expect(second.content).assertEqual('Line one<br>Line two &lt;tag&gt;');
      expect(second.author).assertEqual('作者乙');
      expect(second.summary.length > 0).assertTrue();
    });

    it('rejects a JSON object that is not a JSON Feed', 0, () => {
      let failed: boolean = false;
      try {
        new RssParser().parse('{"hello":"world"}', 'f', 'fallback');
      } catch (error) {
        failed = true;
      }
      expect(failed).assertTrue();
    });
  });

  describe('FeedAuth custom headers', () => {
    it('parses Name: Value lines and keeps valid header names', 0, () => {
      const headers: Record<string, string> = parseCustomHeaders(
        'Authorization: Bearer abc.def\nX-Custom-Token: t-1\n\n# comment\nbroken line\n: no name\nBad Name: x\nHost: evil.example'
      );
      expect(headers['Authorization']).assertEqual('Bearer abc.def');
      expect(headers['X-Custom-Token']).assertEqual('t-1');
      expect(headers['Host']).assertEqual(undefined);
      expect(headers['Bad Name']).assertEqual(undefined);
    });

    it('rejects reserved and malformed header names', 0, () => {
      expect(isAllowedHeaderName('Authorization')).assertTrue();
      expect(isAllowedHeaderName('X-Api-Key')).assertTrue();
      expect(isAllowedHeaderName('If-None-Match')).assertFalse();
      expect(isAllowedHeaderName('Content-Length')).assertFalse();
      expect(isAllowedHeaderName('X Bad')).assertFalse();
      expect(parseCustomHeaders('If-Modified-Since: yesterday')['If-Modified-Since']).assertEqual(undefined);
    });
  });

  describe('Per-feed notification id', () => {
    it('is stable, in range and distinct per feed', 0, () => {
      const a: number = notificationIdForFeed('1$feed-a');
      const b: number = notificationIdForFeed('1$feed-b');
      expect(a).assertEqual(notificationIdForFeed('1$feed-a'));
      expect(a >= 20000 && a < 30000).assertTrue();
      expect(b >= 20000 && b < 30000).assertTrue();
      expect(a === b).assertFalse();
    });
  });
}
