import { HtmlDom, HtmlNode } from './HtmlDom';

/** Bumped whenever the extraction algorithm changes so stale cached bodies are re-fetched. */
export const FULL_CONTENT_VERSION_MARKER: string = '<!--ry-extract-v19-->';

/**
 * Pure article-extraction pipeline (comment strip → script mask → DOM scoring).
 * Lives in its own module so the TaskPool @Concurrent entry in
 * FullContentFetcher can call it: concurrent functions may only use imported
 * bindings, never other functions from the same file.
 */

/** Only the values of class/id matter for junk detection, not URLs/titles in other attributes. */
export function classAndId(attrs: string): string {
  let result: string = '';
  const matcher: RegExp = /\b(?:class|id)\s*=\s*(["'])([^"']*)\1/gi;
  let match: Array<string> | null = matcher.exec(attrs);
  while (match) {
    result += ` ${match[2]}`;
    match = matcher.exec(attrs);
  }
  return result.toLowerCase();
}

function findBody(node: HtmlNode): HtmlNode | undefined {
  if (node.tag === 'body') return node;
  for (const child of node.children) {
    const found: HtmlNode | undefined = findBody(child);
    if (found) return found;
  }
  return undefined;
}

function stripChrome(node: HtmlNode): void {
  // NOTE: `iframe` is intentionally NOT stripped. Android's article grabber
  // treats a node holding an image/video/iframe as content, and video posts
  // (YouTube/Bilibili/Vimeo embeds) are iframes. Removing them here was why
  // full-text reading only ever showed images. Junk iframes are still caught
  // by the class/id filter below. (HtmlSanitizer later drops untrusted frames.)
  const chrome: string[] = [
    'script', 'style', 'noscript', 'nav', 'header', 'footer', 'aside',
    'form', 'svg', 'button',
  ];
  // Filter children by rebuilding the array (ArkTS-safe mutation).
  const kept: HtmlNode[] = [];
  for (const child of node.children) {
    if (chrome.indexOf(child.tag) >= 0) continue;
    const classes: string = HtmlDom.withoutTaxonomyClasses(classAndId(child.attrs));
    if (classes.length > 0 &&
      /header|footer|nav|sidebar|rightbar|leftbar|menu|breadcrumb|related|recommend|comment|share|advert|ads|promo|download|toolbar|pagination|guide|notice|tools|actions|meta|copyright|pro-campaign|pro-unit|campaign|adsbygoogle/.test(classes)) {
      continue;
    }
    stripChrome(child);
    kept.push(child);
  }
  node.children = kept;
}

/** Replace script/style/noscript bodies with spaces, keeping indices stable.
 *  Single regex pass: the previous implementation lowercased and rebuilt the
 *  whole document once per script tag, i.e. O(n²) on script-heavy pages. */
export function maskScripts(html: string): string {
  return html.replace(/<(script|style|noscript)\b[\s\S]*?<\/\1\s*>/gi, (match: string) => {
    return ' '.repeat(match.length);
  });
}

/** True when an extracted body holds real content instead of just empty
 *  wrapper divs (e.g. `<div id="content_box"></div>` left behind after a
 *  page's body was mistakenly stripped as chrome). Caching such a shell would
 *  replace the feed body with a blank reader page. */
function hasArticleSubstance(html: string): boolean {
  if (/<(?:img|video|iframe|picture|audio)\b/i.test(html)) {
    return true;
  }
  const text: string = html.replace(/<[^>]*>/g, ' ').replace(/&[a-z#0-9]+;/gi, ' ').trim();
  // Even a one-character post ("？") is a real article; only zero text is a shell.
  return text.length >= 1;
}

export function cleanArticleHtml(html: string, title: string): string {
  let cleaned: string = html.replace(/<!--[\s\S]*?-->/g, '');
  // Blank out script/style/noscript blocks while preserving string length:
  // their JS/CSS often contains '<div>' style text that breaks both div
  // counting and the lenient DOM parser.
  cleaned = maskScripts(cleaned);
  const root: HtmlNode = HtmlDom.parse(cleaned);
  const body: HtmlNode | undefined = findBody(root);
  if (!body) return '';
  stripChrome(body);
  // Site-agnostic: score every block by text/paragraph density minus link
  // noise and chrome keywords, then descend to the innermost strong container.
  const found: HtmlNode | undefined = HtmlDom.bestContentNode(body);
  const article: HtmlNode = HtmlDom.drillToContent(found ?? body);
  let result: string = HtmlDom.toHtml(article);
  if (title.length > 0) {
    const escaped: string = title.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
    result = result.replace(new RegExp(`<h1[^>]*>[\\s\\S]*?${escaped}[\\s\\S]*?<\\/h1>`, 'i'), '');
  }
  const finalHtml: string = result.trim();
  // Never cache an empty or wrapper-only body, otherwise the version marker
  // alone would suppress future re-fetches forever and the reader would show
  // a blank article (the feed body is still available as a fallback).
  if (finalHtml.length === 0 || !hasArticleSubstance(finalHtml)) {
    return '';
  }
  return FULL_CONTENT_VERSION_MARKER + finalHtml;
}
