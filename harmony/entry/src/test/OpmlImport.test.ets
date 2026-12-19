import { describe, it, expect } from '@ohos/hypium';
import { OpmlDocument, OpmlFeedEntry, parseOpml } from '../main/ets/rss/OpmlImport';

export default function opmlImportTest(): void {
  describe('OpmlImport', () => {
    it('parses feeds with group and ungrouped entries', 0, () => {
      const xml: string = `<?xml version="1.0"?>
<opml version="2.0"><body>
  <outline text="Tech">
    <outline type="rss" text="Feed A" xmlUrl="https://a.example/rss"/>
  </outline>
  <outline type="rss" title="Feed B" xmlUrl="https://b.example/atom"/>
</body></opml>`;
      const doc: OpmlDocument = parseOpml(xml);
      expect(doc.feeds.length).assertEqual(2);
      expect(doc.feeds[0].title).assertEqual('Feed A');
      expect(doc.feeds[0].group).assertEqual('Tech');
      expect(doc.feeds[1].url).assertEqual('https://b.example/atom');
      expect(doc.feeds[1].group).assertEqual('');
      expect(doc.groups.length).assertEqual(1);
      expect(doc.groups[0]).assertEqual('Tech');
    });

    it('supports nested groups and single-quoted attributes', 0, () => {
      const xml: string = `<opml><body>
  <outline text='News'>
    <outline text='World'>
      <outline type='rss' text='W1' xmlUrl='https://w.example/rss'/>
    </outline>
  </outline>
</body></opml>`;
      const doc: OpmlDocument = parseOpml(xml);
      expect(doc.feeds.length).assertEqual(1);
      expect(doc.feeds[0].group).assertEqual('News / World');
      expect(doc.groups[0]).assertEqual('News / World');
    });

    it('decodes XML entities in titles and URLs', 0, () => {
      const xml: string = `<opml><body>
  <outline text="A &amp; B">
    <outline type="rss" text="T &quot;q&quot; &lt;x&gt;" xmlUrl="https://x/?a=1&amp;b=2"/>
  </outline>
</body></opml>`;
      const doc: OpmlDocument = parseOpml(xml);
      expect(doc.feeds[0].title).assertEqual(`T "q" <x>`);
      expect(doc.feeds[0].url).assertEqual('https://x/?a=1&b=2');
      expect(doc.feeds[0].group).assertEqual('A & B');
    });

    it('decodes supplementary-plane code points (emoji) without splitting surrogates', 0, () => {
      const xml: string = `<opml><body>
  <outline type="rss" text="&#x1F600; News" xmlUrl="https://emoji.example/rss"/>
</body></opml>`;
      const doc: OpmlDocument = parseOpml(xml);
      // String.fromCharCode(0x1F600) produced a lone surrogate; the title must
      // be the single code point (UTF-16 length 7: surrogate pair + " News").
      expect(doc.feeds[0].title).assertEqual(String.fromCodePoint(0x1F600) + ' News');
      expect(doc.feeds[0].title.length).assertEqual(7);
    });

    it('keeps out-of-range numeric entities literal', 0, () => {
      const xml: string = `<opml><body>
  <outline type="rss" text="bad &#x110000; entity" xmlUrl="https://bad.example/rss"/>
</body></opml>`;
      const doc: OpmlDocument = parseOpml(xml);
      expect(doc.feeds[0].title).assertEqual('bad &#x110000; entity');
    });

    it('keeps the first occurrence of duplicate URLs', 0, () => {
      const xml: string = `<opml><body>
  <outline type="rss" text="First" xmlUrl="https://dup.example/rss"/>
  <outline type="rss" text="Second" xmlUrl="https://dup.example/rss"/>
</body></opml>`;
      const doc: OpmlDocument = parseOpml(xml);
      expect(doc.feeds.length).assertEqual(1);
      expect(doc.feeds[0].title).assertEqual('First');
    });

    it('skips non-feed outlines such as links and self-closing folders', 0, () => {
      const xml: string = `<opml><body>
  <outline text="Empty folder"/>
  <outline text="Link" type="link" url="https://example.com"/>
  <outline type="rss" text="Real" xmlUrl="https://real.example/rss"/>
</body></opml>`;
      const doc: OpmlDocument = parseOpml(xml);
      expect(doc.feeds.length).assertEqual(1);
      expect(doc.feeds[0].group).assertEqual('');
    });

    it('returns an empty document for input without outlines', 0, () => {
      const doc: OpmlDocument = parseOpml('<opml version="2.0"><body></body></opml>');
      expect(doc.feeds.length).assertEqual(0);
      expect(doc.groups.length).assertEqual(0);
      const feed: OpmlFeedEntry = { title: '', url: '', group: '' };
      expect(feed.url).assertEqual('');
    });
  });
}
