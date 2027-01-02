import { describe, it, expect } from '@ohos/hypium';
import {
  isAllowedWebNavigation, isDangerousUrl, isHttpUrl, sanitizeArticleHtml, sanitizeStyleAttribute,
} from '../main/ets/rss/HtmlSanitizer';
import { HtmlBuilder } from '../main/ets/rss/HtmlBuilder';
import { WebViewHtml } from '../main/ets/rss/WebViewHtml';
import { ReaderFont } from '../main/ets/common/ReaderFont';
import {
  isSafeFetchUrl, isSecureServerUrl, normalizeGReaderServerUrl, serverUrlRejection,
} from '../main/ets/common/NetworkPolicy';
import { sanitizeLogMessage } from '../main/ets/common/LogSanitizer';
import { XmlParser, XML_MAX_DEPTH } from '../main/ets/rss/XmlParser';
import { normalizeFeedUrl } from '../main/ets/rss/SubscribeSupport';
import { Article } from '../main/ets/model/Models';

function makeArticle(content: string): Article {
  return {
    id: 'a1', feedId: 'f1', feedTitle: 'Feed', title: '', author: '',
    link: 'https://example.com/post', summary: '', content: content,
    fullContent: '', imageUrl: '', publishedAt: 0, isRead: false, isStarred: false,
  };
}

export default function securityHardeningTest(): void {
  describe('HtmlSanitizer', () => {
    it('removes script blocks and inline handlers', 0, () => {
      const out: string = sanitizeArticleHtml(
        '<p onclick="steal()">ok</p><script>alert(1)</script><img src="https://x/a.png" onerror="x()">'
      );
      expect(out.indexOf('script') < 0).assertTrue();
      expect(out.indexOf('alert(1)') < 0).assertTrue();
      expect(out.indexOf('onclick') < 0).assertTrue();
      expect(out.indexOf('onerror') < 0).assertTrue();
      expect(out.indexOf('<p>ok</p>') >= 0).assertTrue();
      expect(out.indexOf('https://x/a.png') >= 0).assertTrue();
    });

    it('drops unclosed script tags so the rest of the post is not swallowed', 0, () => {
      const out: string = sanitizeArticleHtml('<p>before</p><script>var x = 1;<p>after</p>');
      expect(out.indexOf('<script') < 0).assertTrue();
      expect(out.indexOf('var x') < 0).assertTrue();
    });

    it('blocks javascript and obfuscated entity URLs', 0, () => {
      expect(isDangerousUrl('javascript:alert(1)')).assertTrue();
      expect(isDangerousUrl('  JaVaScRiPt:alert(1)')).assertTrue();
      expect(isDangerousUrl('java&#x73;cript:alert(1)')).assertTrue();
      expect(isDangerousUrl('&#106;avascript:alert(1)')).assertTrue();
      expect(isDangerousUrl('data:text/html,<script>x</script>')).assertTrue();
      expect(isDangerousUrl('file:///etc/passwd')).assertTrue();
      expect(isDangerousUrl('https://example.com/a')).assertFalse();
      expect(isDangerousUrl('mailto:a@b.com')).assertFalse();
      expect(isDangerousUrl('data:image/png;base64,AAA')).assertFalse();

      const out: string = sanitizeArticleHtml(
        '<a href="javascript:alert(1)">bad</a><a href="https://ok.example/x">good</a>'
      );
      expect(out.indexOf('javascript:') < 0).assertTrue();
      expect(out.indexOf('https://ok.example/x') >= 0).assertTrue();
    });

    it('removes style expressions and srcdoc, keeps safe inline styles', 0, () => {
      expect(sanitizeStyleAttribute('width: expression(alert(1))')).assertEqual('');
      expect(sanitizeStyleAttribute('color: red')).assertEqual('color: red');
      const out: string = sanitizeArticleHtml(
        '<iframe srcdoc="&lt;script&gt;x&lt;/script&gt;" src="https://www.youtube.com/embed/abc"></iframe>' +
        '<div style="background: expression(1)">d</div><p style="color: red">ok</p>'
      );
      expect(out.indexOf('srcdoc') < 0).assertTrue();
      expect(out.indexOf('expression') < 0).assertTrue();
      expect(out.indexOf('color: red') >= 0).assertTrue();
    });

    it('keeps whitelisted https video iframes and drops other frames', 0, () => {
      const allowed: string = sanitizeArticleHtml(
        '<iframe src="https://player.bilibili.com/player.html?bvid=1"></iframe>'
      );
      expect(allowed.indexOf('<iframe') >= 0).assertTrue();
      expect(allowed.indexOf('player.bilibili.com') >= 0).assertTrue();

      const blocked: string = sanitizeArticleHtml(
        '<iframe src="https://evil.example/frame"></iframe>' +
        '<iframe src="http://www.youtube.com/embed/x"></iframe>' +
        '<iframe src="https://www.youtube.com.evil.example/embed/x"></iframe>'
      );
      expect(blocked.indexOf('<iframe') < 0).assertTrue();
    });

    it('drops base/meta/link/form controls but keeps their text', 0, () => {
      const out: string = sanitizeArticleHtml(
        '<base href="https://evil/"><meta http-equiv="refresh" content="0;url=https://evil">' +
        '<link rel="stylesheet" href="https://evil/x.css"><form action="https://evil">' +
        '<button>click</button><p>keep me</p></form>'
      );
      expect(out.indexOf('<base') < 0).assertTrue();
      expect(out.indexOf('<meta') < 0).assertTrue();
      expect(out.indexOf('<link') < 0).assertTrue();
      expect(out.indexOf('<form') < 0).assertTrue();
      expect(out.indexOf('<button') < 0).assertTrue();
      expect(out.indexOf('click') >= 0).assertTrue();
      expect(out.indexOf('keep me') >= 0).assertTrue();
    });

    it('strips SVG animation elements and foreignObject', 0, () => {
      const out: string = sanitizeArticleHtml(
        '<svg><a href="https://x"><animate attributeName="href" to="javascript:alert(1)"/></a></svg>' +
        '<svg><foreignObject><p>bad</p></foreignObject></svg><p>keep</p>'
      );
      expect(out.indexOf('animate') < 0).assertTrue();
      expect(out.indexOf('foreignObject') < 0).assertTrue();
      expect(out.indexOf('bad') < 0).assertTrue();
      expect(out.indexOf('keep') >= 0).assertTrue();
    });

    it('strips CSS @import and dangerous url schemes from style blocks', 0, () => {
      const out: string = sanitizeArticleHtml(
        '<style>@import url(https://evil/x.css); p { color: red; width: expression(1); }</style><p>x</p>'
      );
      expect(out.indexOf('@import') < 0).assertTrue();
      expect(out.indexOf('expression') < 0).assertTrue();
      expect(out.indexOf('color: red') >= 0).assertTrue();
    });
  });

  describe('WebView navigation policy', () => {
    it('allows http(s), about:blank and the data:text/html loadData document', 0, () => {
      expect(isAllowedWebNavigation('https://example.com/a')).assertTrue();
      expect(isAllowedWebNavigation('http://example.com/a')).assertTrue();
      expect(isAllowedWebNavigation('about:blank')).assertTrue();
      expect(isAllowedWebNavigation('data:text/html;base64,PGh0bWw+')).assertTrue();
      expect(isAllowedWebNavigation('')).assertTrue();
    });

    it('blocks file:, javascript:, intent: and custom schemes', 0, () => {
      expect(isAllowedWebNavigation('file:///data/storage/el2/base/files/x')).assertFalse();
      expect(isAllowedWebNavigation('javascript:alert(1)')).assertFalse();
      expect(isAllowedWebNavigation('intent://x')).assertFalse();
      expect(isAllowedWebNavigation('content://x')).assertFalse();
    });

    it('isHttpUrl accepts only absolute http/https', 0, () => {
      expect(isHttpUrl('https://a/b')).assertTrue();
      expect(isHttpUrl('http://a/b')).assertTrue();
      expect(isHttpUrl('file:///a')).assertFalse();
      expect(isHttpUrl('https://a/b'.replace('https', 'javascript'))).assertFalse();
      expect(isHttpUrl('')).assertFalse();
    });
  });

  describe('Reader document CSP', () => {
    it('HtmlBuilder output carries a nonce-gated CSP matching the script tag', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle('<p>body</p>'), false, 16, 16, 1.5, 'sans-serif'
      );
      expect(html.indexOf('Content-Security-Policy') >= 0).assertTrue();
      expect(html.indexOf("script-src 'nonce-") >= 0).assertTrue();
      expect(html.indexOf("object-src 'none'") >= 0).assertTrue();
      expect(html.indexOf("%NONCE%") < 0).assertTrue();
      const match: Array<string> | null = html.match(/script-src 'nonce-([a-z0-9]+)'/);
      expect(match !== null).assertTrue();
      expect(html.indexOf(`<script nonce="${match![1]}">`) >= 0).assertTrue();
    });

    it('HtmlBuilder sanitises untrusted content before embedding', 0, () => {
      const html: string = HtmlBuilder.build(
        makeArticle('<p onclick="x()">hi</p><script>alert(1)</script>' +
          '<a href="javascript:alert(2)">link</a>'),
        false, 16, 16, 1.5, 'sans-serif'
      );
      expect(html.indexOf('alert(1)') < 0).assertTrue();
      expect(html.indexOf('onclick') < 0).assertTrue();
      expect(html.indexOf('javascript:') < 0).assertTrue();
      expect(html.indexOf('hi') >= 0).assertTrue();
    });

    it('WebViewHtml.fill replaces the nonce placeholder', 0, () => {
      const html: string = WebViewHtml.fill('css', 'https://b/', '<p>x</p>');
      expect(html.indexOf('%NONCE%') < 0).assertTrue();
      expect(html.indexOf('%s') < 0).assertTrue();
    });

    it('ReaderFont serves only the exact advertised virtual URL', 0, () => {
      const path: string = '/nonexistent/font.ttf';
      const expected: string = ReaderFont.virtualUrl(path);
      expect(ReaderFont.isTrustedVirtualUrl(expected, path)).assertTrue();
      expect(ReaderFont.isTrustedVirtualUrl('https://evil.example/__ry_font__/custom.ttf', path))
        .assertFalse();
      expect(ReaderFont.isTrustedVirtualUrl(expected, '')).assertFalse();
    });
  });

  describe('NetworkPolicy (server URL HTTPS)', () => {
    it('accepts https and loopback http only', 0, () => {
      expect(isSecureServerUrl('https://reader.example')).assertTrue();
      expect(isSecureServerUrl('HTTPS://Reader.Example/path')).assertTrue();
      expect(isSecureServerUrl('http://localhost:8080')).assertTrue();
      expect(isSecureServerUrl('http://127.0.0.1:8080/fever.php')).assertTrue();
      expect(isSecureServerUrl('http://[::1]:8080')).assertTrue();
    });

    it('rejects cleartext HTTP to remote hosts and other schemes', 0, () => {
      expect(isSecureServerUrl('http://reader.example')).assertFalse();
      expect(isSecureServerUrl('http://192.168.1.5:8080')).assertFalse();
      expect(isSecureServerUrl('http://localhost.evil.example')).assertFalse();
      expect(isSecureServerUrl('ftp://reader.example')).assertFalse();
      expect(isSecureServerUrl('https://')).assertFalse();
      expect(isSecureServerUrl('reader.example')).assertFalse();
      // I18n is uninitialised under Hypium, so t() returns the resource key.
      expect(serverUrlRejection('http://reader.example')).assertEqual('error_url_https_required_hint');
      expect(serverUrlRejection('https://reader.example')).assertEqual('error_url_https_scheme_required');
    });
  });

  describe('NetworkPolicy SSRF guard', () => {
    it('accepts public http(s) hosts', 0, () => {
      expect(isSafeFetchUrl('https://example.com/a.png')).assertTrue();
      expect(isSafeFetchUrl('http://cdn.example.co.uk:8080/x?y=1')).assertTrue();
      expect(isSafeFetchUrl('https://[2001:4860:4860::8888]/x')).assertTrue();
    });

    it('rejects loopback, private, link-local and obfuscated hosts', 0, () => {
      const blocked: string[] = [
        'http://localhost/x', 'http://127.0.0.1/x', 'http://10.1.2.3/x',
        'http://192.168.1.1/x', 'http://172.16.0.1/x', 'http://169.254.169.254/latest',
        'http://100.64.1.1/x', 'http://[::1]/x', 'http://[fe80::1]/x', 'http://[fd00::1]/x',
        'http://[::ffff:127.0.0.1]/x', 'http://2130706433/x', 'http://0x7f000001/x',
        'http://0177.0.0.1/x', 'http://127.1/x', 'http://user:pass@127.0.0.1/x',
        'http://router/x', 'http://foo.local/x', 'file:///etc/passwd', 'ftp://example.com/x',
      ];
      for (const url of blocked) {
        expect(isSafeFetchUrl(url)).assertFalse();
      }
    });
  });

  describe('LogSanitizer', () => {
    it('strips URL queries, userinfo and flattens newlines', 0, () => {
      expect(sanitizeLogMessage('fetch https://example.com/a?token=secret&x=1 failed'))
        .assertEqual('fetch https://example.com/a?… failed');
      expect(sanitizeLogMessage('https://user:pw@host.example/path?x=1'))
        .assertEqual('https://***@host.example/path?…');
      expect(sanitizeLogMessage('a\nb')).assertEqual('a b');
      expect(sanitizeLogMessage('plain message')).assertEqual('plain message');
    });

    it('truncates very long messages', 0, () => {
      const long: string = 'x'.repeat(800);
      expect(sanitizeLogMessage(long).length <= 501).assertTrue();
    });
  });

  describe('XmlParser structural limits', () => {
    it('parses normal documents and traverses iteratively', 0, () => {
      const root = new XmlParser().parse(
        '<rss><channel><item><title>t</title><link>https://x</link></item></channel></rss>'
      );
      expect(XmlParser.descendants(root, 'item').length).assertEqual(1);
      expect(XmlParser.firstDescendant(root, 'title')?.text).assertEqual('t');
    });

    it('rejects nesting deeper than the limit instead of overflowing the stack', 0, () => {
      let xml: string = '';
      const depth: number = XML_MAX_DEPTH + 10;
      for (let i: number = 0; i < depth; i++) {
        xml += '<a>';
      }
      for (let i: number = 0; i < depth; i++) {
        xml += '</a>';
      }
      let rejected: boolean = false;
      try {
        new XmlParser().parse(xml);
      } catch (error) {
        rejected = (error as Error).message.indexOf('error_xml_too_deep') >= 0;
      }
      expect(rejected).assertTrue();
    });

    it('rejects documents with too many nodes', 0, () => {
      let xml: string = '<r>';
      for (let i: number = 0; i < 100005; i++) {
        xml += '<i/>';
      }
      xml += '</r>';
      let rejected: boolean = false;
      try {
        new XmlParser().parse(xml);
      } catch (error) {
        rejected = (error as Error).message.indexOf('error_xml_too_many_nodes') >= 0;
      }
      expect(rejected).assertTrue();
    });
  });

  describe('normalizeFeedUrl', () => {
    it('prefixes bare hosts, expands // and keeps explicit schemes for validation', 0, () => {
      expect(normalizeFeedUrl('example.com/feed')).assertEqual('https://example.com/feed');
      expect(normalizeFeedUrl('//cdn.example.com/feed')).assertEqual('https://cdn.example.com/feed');
      expect(normalizeFeedUrl('http://example.com/feed')).assertEqual('http://example.com/feed');
      expect(normalizeFeedUrl('ftp://example.com/feed')).assertEqual('ftp://example.com/feed');
    });
  });

  describe('normalizeGReaderServerUrl', () => {
    it('infers the FreshRSS Google Reader endpoint from base/fever/API addresses', 0, () => {
      expect(normalizeGReaderServerUrl('https://rss.example.com', true))
        .assertEqual('https://rss.example.com/api/greader.php/');
      expect(normalizeGReaderServerUrl('  https://rss.example.com/  ', true))
        .assertEqual('https://rss.example.com/api/greader.php/');
      expect(normalizeGReaderServerUrl('https://rss.example.com/freshrss', true))
        .assertEqual('https://rss.example.com/freshrss/api/greader.php/');
      expect(normalizeGReaderServerUrl('https://rss.example.com/api', true))
        .assertEqual('https://rss.example.com/api/greader.php/');
      expect(normalizeGReaderServerUrl('https://rss.example.com/api/greader.php', true))
        .assertEqual('https://rss.example.com/api/greader.php/');
      // The Fever endpoint works for the Fever account type on the same
      // server; FreshRSS must be pointed at the Google Reader endpoint.
      expect(normalizeGReaderServerUrl('https://rss.example.com/api/fever.php', true))
        .assertEqual('https://rss.example.com/api/greader.php/');
      expect(normalizeGReaderServerUrl('https://rss.example.com/custom.php', true))
        .assertEqual('https://rss.example.com/custom.php/');
      expect(normalizeGReaderServerUrl('https://rss.example.com', false))
        .assertEqual('https://rss.example.com/');
      expect(normalizeGReaderServerUrl('https://rss.example.com/api/greader.php', false))
        .assertEqual('https://rss.example.com/api/greader.php/');
      // Malformed inputs stay malformed so URL validation rejects them.
      expect(normalizeGReaderServerUrl('https://', true)).assertEqual('https://');
      expect(normalizeGReaderServerUrl('rss.example.com', true)).assertEqual('rss.example.com');
    });
  });
}
