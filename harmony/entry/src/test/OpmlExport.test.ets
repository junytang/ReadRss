import { describe, it, expect } from '@ohos/hypium';
import { buildOpml, escapeOpmlAttribute } from '../main/ets/rss/OpmlExport';
import { Feed, FeedGroup } from '../main/ets/model/Models';

function feed(id: string, title: string, url: string, groupId: string): Feed {
  return {
    id: id,
    title: title,
    url: url,
    groupId: groupId,
    iconUrl: '',
    sortOrder: 0,
    unreadCount: 0,
    starredCount: 0,
  };
}

function group(id: string, name: string, sortOrder: number): FeedGroup {
  return { id: id, name: name, sortOrder: sortOrder };
}

export default function opmlExportTest(): void {
  describe('OpmlExport', () => {
    it('wraps grouped feeds in a group outline and keeps ungrouped at root', 0, () => {
      const groups: FeedGroup[] = [group('g1', 'Tech', 0), group('g2', 'Empty', 1)];
      const feeds: Feed[] = [
        feed('f1', 'Feed One', 'https://a.example/rss', 'g1'),
        feed('f2', 'Feed Two', 'https://b.example/atom', ''),
      ];
      const xml: string = buildOpml(groups, feeds, 'ReadYou Subscriptions');
      expect(xml.indexOf('<outline text="Tech" title="Tech">') >= 0).assertTrue();
      expect(xml.indexOf('text="Feed One"') >= 0).assertTrue();
      expect(xml.indexOf('xmlUrl="https://a.example/rss"') >= 0).assertTrue();
      expect(xml.indexOf('text="Feed Two"') >= 0).assertTrue();
      // Empty groups are skipped.
      expect(xml.indexOf('Empty')).assertEqual(-1);
      // The grouped feed appears exactly once (inside the group, not root).
      expect(xml.split('text="Feed One"').length - 1).assertEqual(1);
    });

    it('escapes XML attribute characters in titles and URLs', 0, () => {
      const groups: FeedGroup[] = [group('g&1', 'A & B <C>', 0)];
      const feeds: Feed[] = [feed('f1', 'Title "quoted" & <tag>', 'https://x/?a=1&b=2', 'g&1')];
      const xml: string = buildOpml(groups, feeds, 'A & B');
      expect(xml.indexOf('A &amp; B &lt;C&gt;') >= 0).assertTrue();
      expect(xml.indexOf('Title &quot;quoted&quot; &amp; &lt;tag&gt;') >= 0).assertTrue();
      expect(xml.indexOf('https://x/?a=1&amp;b=2') >= 0).assertTrue();
      expect(xml.indexOf('A & B') < 0).assertTrue();
    });

    it('falls back to the URL when a feed has no title', 0, () => {
      const xml: string = buildOpml([], [feed('f1', '', 'https://c.example/rss', '')], 'Subs');
      expect(xml.indexOf('text="https://c.example/rss"') >= 0).assertTrue();
    });

    it('produces a valid empty document when the account has no feeds', 0, () => {
      const xml: string = buildOpml([], [], 'Subs');
      expect(xml.indexOf('<?xml version="1.0" encoding="UTF-8"?>')).assertEqual(0);
      expect(xml.indexOf('<body>') >= 0).assertTrue();
      expect(xml.indexOf('</opml>') >= 0).assertTrue();
      expect(xml.indexOf('<outline ')).assertEqual(-1);
    });

    it('escapeOpmlAttribute covers all five XML entities', 0, () => {
      expect(escapeOpmlAttribute(`& < > " '`)).assertEqual('&amp; &lt; &gt; &quot; &apos;');
    });
  });
}
