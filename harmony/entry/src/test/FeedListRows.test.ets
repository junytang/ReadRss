import { describe, it, expect } from '@ohos/hypium';
import { Feed, FeedGroup } from '../main/ets/model/Models';
import { buildFeedListRows, FeedListRow } from '../main/ets/model/FeedListRows';

function feed(id: string, groupId: string, title: string): Feed {
  return {
    id: id, title: title, url: `https://x/${id}`, groupId: groupId, iconUrl: '',
    sortOrder: 0, unreadCount: 0, starredCount: 0,
  };
}

function group(id: string, name: string): FeedGroup {
  return { id: id, name: name, sortOrder: 0 };
}

/**
 * Review fix 1.6: the drawer row projection was extracted from FeedListView
 * into this pure function. These tests pin the exact output contract the
 * component relied on: row order, empty-group skipping, the ungrouped
 * section and the mutable-field keys (articleRowKey pattern).
 */
export default function feedListRowsTest(): void {
  describe('buildFeedListRows', () => {
    it('emits group headers with member counts, then member feeds in order', 0, () => {
      const feeds: Feed[] = [
        feed('f1', 'g1', 'A'), feed('f2', 'g1', 'B'), feed('f3', 'g2', 'C'),
      ];
      const groups: FeedGroup[] = [group('g1', 'News'), group('g2', 'Tech')];
      const rows: FeedListRow[] = buildFeedListRows(feeds, groups);
      expect(rows.length).assertEqual(5);
      expect(rows[0].key).assertEqual('g:g1:News:2');
      expect(rows[0].groupName).assertEqual('News');
      expect(rows[0].groupId).assertEqual('g1');
      expect(rows[1].key).assertEqual('f:f1:A:g1');
      expect((rows[1].feed as Feed).id).assertEqual('f1');
      expect(rows[2].key).assertEqual('f:f2:B:g1');
      expect(rows[3].key).assertEqual('g:g2:Tech:1');
      expect(rows[4].key).assertEqual('f:f3:C:g2');
    });

    it('skips groups without feeds', 0, () => {
      const feeds: Feed[] = [feed('f1', 'g1', 'A')];
      const groups: FeedGroup[] = [group('g1', 'News'), group('g2', 'Empty')];
      const rows: FeedListRow[] = buildFeedListRows(feeds, groups);
      expect(rows.length).assertEqual(2);
      expect(rows[0].key).assertEqual('g:g1:News:1');
      expect(rows[1].key).assertEqual('f:f1:A:g1');
    });

    it('collects feeds of unknown groups under the ungrouped header last', 0, () => {
      const feeds: Feed[] = [
        feed('f1', 'g1', 'A'), feed('ghost1', 'gone', 'X'),
        feed('f2', 'g2', 'B'), feed('ghost2', 'gone', 'Y'),
      ];
      const groups: FeedGroup[] = [group('g1', 'News'), group('g2', 'Tech')];
      const rows: FeedListRow[] = buildFeedListRows(feeds, groups);
      // g1 header, f1, g2 header, f2, ungrouped header, ghost1, ghost2.
      expect(rows.length).assertEqual(7);
      expect(rows[4].key).assertEqual('g:ungrouped:2');
      // I18n is uninitialised under Hypium, so t() returns the resource key.
      expect(rows[4].groupName).assertEqual('feed_ungrouped');
      expect(rows[5].key).assertEqual('f:ghost1:X:gone');
      expect(rows[6].key).assertEqual('f:ghost2:Y:gone');
    });

    it('keys carry mutable display fields so renames re-key the row', 0, () => {
      const feeds: Feed[] = [feed('f1', 'g1', 'Old Title')];
      const groups: FeedGroup[] = [group('g1', 'Old Name')];
      const before: FeedListRow[] = buildFeedListRows(feeds, groups);
      expect(before[0].key).assertEqual('g:g1:Old Name:1');
      expect(before[1].key).assertEqual('f:f1:Old Title:g1');
      // Rename the feed title / group name: keys must change.
      feeds[0].title = 'New Title';
      groups[0].name = 'New Name';
      const after: FeedListRow[] = buildFeedListRows(feeds, groups);
      expect(after[0].key).assertEqual('g:g1:New Name:1');
      expect(after[1].key).assertEqual('f:f1:New Title:g1');
    });

    it('empty inputs produce no rows', 0, () => {
      expect(buildFeedListRows([], []).length).assertEqual(0);
      expect(buildFeedListRows([feed('f1', 'g1', 'A')], []).length).assertEqual(2);
      expect(buildFeedListRows([], [group('g1', 'News')]).length).assertEqual(0);
    });

    it('returns a fresh array on every call (ForEach key semantics)', 0, () => {
      const feeds: Feed[] = [feed('f1', 'g1', 'A')];
      const groups: FeedGroup[] = [group('g1', 'News')];
      const a: FeedListRow[] = buildFeedListRows(feeds, groups);
      const b: FeedListRow[] = buildFeedListRows(feeds, groups);
      expect(a === b).assertFalse();
      expect(a.length).assertEqual(b.length);
    });
  });
}