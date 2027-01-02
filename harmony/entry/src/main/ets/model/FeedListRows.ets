import { Feed, FeedGroup } from './Models';
import { t } from '../common/I18n';

/**
 * Row projection for the subscription drawer list (review fix 1.6).
 *
 * Extracted from FeedListView so the grouping logic is a pure, unit-tested
 * function instead of being recomputed inline in the component's build():
 * the old implementation re-scanned the whole feed array once per group
 * (feeds.filter per group + indexOf per ungrouped feed). This single-pass
 * version produces byte-identical output — same row order, same keys.
 */
export interface FeedListRow {
  key: string;
  groupName?: string;
  groupId?: string;
  feed?: Feed;
}

/**
 * Build the drawer rows: one header per non-empty group (in group order)
 * followed by that group's feeds (in feed order), then the ungrouped feeds
 * under a single "未分组" header. Empty groups emit no header.
 *
 * Keys carry the mutable display fields (articleRowKey pattern): a reused
 * same-key node is frozen by this ArkUI build, so a renamed feed or a
 * moved/renamed group would otherwise keep rendering stale text.
 */
export function buildFeedListRows(feeds: Feed[], groups: FeedGroup[]): FeedListRow[] {
  const rows: FeedListRow[] = [];
  const groupIds: Set<string> = new Set<string>();
  for (const group of groups) {
    groupIds.add(group.id);
  }
  // Single pass: bucket feeds by group, collecting everything that matches
  // no existing group for the ungrouped section.
  const membersByGroup: Map<string, Feed[]> = new Map<string, Feed[]>();
  const ungrouped: Feed[] = [];
  for (const feed of feeds) {
    if (!groupIds.has(feed.groupId)) {
      ungrouped.push(feed);
      continue;
    }
    let members: Feed[] | undefined = membersByGroup.get(feed.groupId);
    if (members === undefined) {
      members = [];
      membersByGroup.set(feed.groupId, members);
    }
    members.push(feed);
  }
  for (const group of groups) {
    const members: Feed[] | undefined = membersByGroup.get(group.id);
    if (members === undefined) {
      continue;
    }
    rows.push({ key: `g:${group.id}:${group.name}:${members.length}`, groupName: group.name, groupId: group.id });
    for (const feed of members) {
      rows.push({ key: `f:${feed.id}:${feed.title}:${feed.groupId}`, feed: feed });
    }
  }
  if (ungrouped.length > 0) {
    rows.push({ key: `g:ungrouped:${ungrouped.length}`, groupName: t('feed_ungrouped') });
    for (const feed of ungrouped) {
      rows.push({ key: `f:${feed.id}:${feed.title}:${feed.groupId}`, feed: feed });
    }
  }
  return rows;
}