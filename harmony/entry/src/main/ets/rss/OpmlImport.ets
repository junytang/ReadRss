/** One feed found in an OPML document. `group` is '' for ungrouped feeds and
 *  "Parent / Child" for feeds nested inside multiple outlines. */
export interface OpmlFeedEntry {
  title: string;
  url: string;
  group: string;
}

export interface OpmlDocument {
  feeds: OpmlFeedEntry[];
  /** Distinct non-empty group paths, in first-seen order. */
  groups: string[];
}

interface OutlineAttributes {
  title: string;
  url: string;
}

/** Decode one XML numeric entity. Supplementary-plane characters (emoji, e.g.
 *  a feed titled "😀 News") are a SINGLE code point above 0xFFFF: feeding them
 *  to String.fromCharCode emitted a lone surrogate (garbled glyph). Invalid
 *  entities are kept literal instead of throwing. */
function decodeCodePoint(match: string, codePoint: number): string {
  if (Number.isNaN(codePoint) || codePoint < 0 || codePoint > 0x10FFFF) {
    return match;
  }
  return String.fromCodePoint(codePoint);
}

function decodeEntities(value: string): string {
  return value
    .replace(/&#x([0-9a-fA-F]+);/g, (match: string, hex: string): string =>
      decodeCodePoint(match, Number.parseInt(hex, 16)))
    .replace(/&#([0-9]+);/g, (match: string, dec: string): string =>
      decodeCodePoint(match, Number.parseInt(dec, 10)))
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&apos;/g, `'`)
    .replace(/&amp;/g, '&');
}

function readAttributes(raw: string): OutlineAttributes {
  let text: string = '';
  let title: string = '';
  let xmlUrl: string = '';
  const attributeRe: RegExp = /([A-Za-z_:][\w:.-]*)\s*=\s*("([^"]*)"|'([^']*)')/g;
  let match: RegExpExecArray | null = attributeRe.exec(raw);
  while (match !== null) {
    const name: string = match[1].toLowerCase();
    const value: string = decodeEntities(match[3] !== undefined ? match[3] : match[4]);
    if (name === 'text') {
      text = value;
    } else if (name === 'title') {
      title = value;
    } else if (name === 'xmlurl') {
      xmlUrl = value;
    }
    match = attributeRe.exec(raw);
  }
  return { title: title.length > 0 ? title : text, url: xmlUrl.trim() };
}

/**
 * Parse RFC-style OPML 2.0 into feeds plus their folder paths.
 *
 * Handles both self-closing and nested `<outline>` trees, single/double quoted
 * attributes, XML entities, and skips outlines without `xmlUrl` (plain folders).
 * Duplicate URLs are kept once (first wins), matching ReadYou's import.
 */
export function parseOpml(xml: string): OpmlDocument {
  const feeds: OpmlFeedEntry[] = [];
  const groups: string[] = [];
  const seenUrls: Set<string> = new Set<string>();
  const stack: string[] = [];
  const tagRe: RegExp = /<outline\b([^>]*?)(\/?)>|<\/outline\s*>/gi;

  let match: RegExpExecArray | null = tagRe.exec(xml);
  while (match !== null) {
    const token: string = match[0];
    if (token.startsWith('</')) {
      if (stack.length > 0) {
        stack.pop();
      }
      match = tagRe.exec(xml);
      continue;
    }
    const selfClosing: boolean = match[2] === '/';
    const attributes: OutlineAttributes = readAttributes(match[1]);
    if (attributes.url.length > 0) {
      if (!seenUrls.has(attributes.url)) {
        seenUrls.add(attributes.url);
        const group: string = stack.filter((name: string): boolean => name.length > 0).join(' / ');
        feeds.push({
          title: attributes.title.length > 0 ? attributes.title : attributes.url,
          url: attributes.url,
          group: group,
        });
        if (group.length > 0 && groups.indexOf(group) < 0) {
          groups.push(group);
        }
      }
    } else if (!selfClosing) {
      // Folder outline: its label becomes the current group for descendants.
      stack.push(attributes.title);
    }
    match = tagRe.exec(xml);
  }
  return { feeds: feeds, groups: groups };
}
