import { describe, it, expect } from '@ohos/hypium';
import { HtmlText } from '../main/ets/rss/HtmlText';

/**
 * Locks the exact extraction behavior shared by the sync services and the
 * local RSS parser (Android RssHelper regex parity). These functions were
 * extracted from three services with subtly different copies; the tests pin
 * the merged semantics so future edits cannot silently diverge again.
 */
export default function htmlTextTest(): void {
  describe('HtmlText plainTextDecoded', () => {
    it('strips script/style blocks and tags, decodes entities', 0, () => {
      const html: string =
        '<p>Hello <b>world</b></p><script>var x = "<p>";</script>' +
        '<style>p { color: red }</style>&amp; more';
      expect(HtmlText.plainTextDecoded(html)).assertEqual('Hello world & more');
    });

    it('collapses whitespace runs into single spaces', 0, () => {
      expect(HtmlText.plainTextDecoded('<p>a\n\t  b</p>')).assertEqual('a b');
    });

    it('empty input stays empty', 0, () => {
      expect(HtmlText.plainTextDecoded('')).assertEqual('');
    });
  });

  describe('HtmlText plainTextWithBreaks (Fever)', () => {
    it('keeps block boundaries as newlines', 0, () => {
      const html: string = '<p>one</p><p>two</p>';
      expect(HtmlText.plainTextWithBreaks(html)).assertEqual('one\ntwo');
    });

    it('inline tags join without extra spaces (Fever strip semantics)', 0, () => {
      expect(HtmlText.plainTextWithBreaks('a<b>b</b>c')).assertEqual('abc');
    });

    it('br produces a newline and entities decode', 0, () => {
      expect(HtmlText.plainTextWithBreaks('a<br/>b&amp;c')).assertEqual('a\nb&c');
    });

    it('strips noscript fallback text', 0, () => {
      expect(HtmlText.plainTextWithBreaks('<noscript>js off</noscript>hi'))
        .assertEqual('hi');
    });
  });

  describe('HtmlText plainTextRaw (Miniflux)', () => {
    it('strips tags but does not decode entities', 0, () => {
      expect(HtmlText.plainTextRaw('<p>a &amp; b</p>')).assertEqual('a &amp; b');
    });

    it('removes script and style bodies', 0, () => {
      expect(HtmlText.plainTextRaw('x<script>1</script>y<style>s</style>z'))
        .assertEqual('x y z');
    });
  });

  describe('HtmlText firstImage (Android findThumbnail parity)', () => {
    it('prefers the enclosure url', 0, () => {
      const html: string =
        '<enclosure url="https://e.example/a.mp3" type="audio/mpeg" />' +
        '<img src="https://i.example/p.png">';
      expect(HtmlText.firstImage(html)).assertEqual('https://e.example/a.mp3');
    });

    it('falls back to the first img src', 0, () => {
      expect(HtmlText.firstImage('<p><img src="https://x/y.png"></p>'))
        .assertEqual('https://x/y.png');
    });

    it('skips inline data: URIs (cursor-crash guard)', 0, () => {
      const html: string = '<img src="data:image/png;base64,AAAA">';
      expect(HtmlText.firstImage(html)).assertEqual('');
    });

    it('matches uppercase IMG tags', 0, () => {
      expect(HtmlText.firstImage('<IMG SRC="https://x/y.png">'))
        .assertEqual('https://x/y.png');
    });

    it('no candidates yields empty string', 0, () => {
      expect(HtmlText.firstImage('<p>text only</p>')).assertEqual('');
    });
  });
}
