import { Feed, FeedGroup } from '../model/Models';

/** Escape text for use inside an OPML/XML attribute. */
export function escapeOpmlAttribute(value: string): string {
  return value
    .replace(/&/g, '&amp;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;')
    .replace(/'/g, '&apos;');
}

/**
 * Build an OPML 2.0 document for one account.
 *
 * Feeds are emitted inside an `<outline>` per group (nested groups are not
 * modelled by the app), with ungrouped feeds at the body root — the same
 * shape Android's OPML export produces, so imports into ReadYou / other
 * readers keep their folders.
 */
export function buildOpml(groups: FeedGroup[], feeds: Feed[], title: string): string {
  const lines: string[] = [];
  lines.push('<?xml version="1.0" encoding="UTF-8"?>');
  lines.push('<opml version="2.0">');
  lines.push('  <head>');
  lines.push(`    <title>${escapeOpmlAttribute(title)}</title>`);
  lines.push('  </head>');
  lines.push('  <body>');

  const groupedFeedIds: Set<string> = new Set<string>();
  for (const group of groups) {
    const groupFeeds: Feed[] = feeds.filter((feed: Feed): boolean => feed.groupId === group.id);
    if (groupFeeds.length === 0) {
      continue;
    }
    const groupName: string = escapeOpmlAttribute(group.name);
    lines.push(`    <outline text="${groupName}" title="${groupName}">`);
    for (const feed of groupFeeds) {
      lines.push(feedOutline(feed, '      '));
      groupedFeedIds.add(feed.id);
    }
    lines.push('    </outline>');
  }

  for (const feed of feeds) {
    if (groupedFeedIds.has(feed.id)) {
      continue;
    }
    lines.push(feedOutline(feed, '    '));
  }

  lines.push('  </body>');
  lines.push('</opml>');
  return lines.join('\n');
}

function feedOutline(feed: Feed, indent: string): string {
  const label: string = escapeOpmlAttribute(feed.title.length > 0 ? feed.title : feed.url);
  const url: string = escapeOpmlAttribute(feed.url);
  return `${indent}<outline type="rss" text="${label}" title="${label}" xmlUrl="${url}" />`;
}
