import { XmlNode, XmlParser } from './XmlParser';
import { Article } from '../model/Models';
import { normalizeFeedText } from '../model/FeedDisplay';
import { ARTICLE_SUMMARY_MAX_CHARS } from '../common/Constants';
import { HtmlText } from './HtmlText';
import { parseEntryPublishedAt } from './EntryPublishedTime';

interface JsonFeedAuthor {
  name?: string;
  url?: string;
}

interface JsonFeedItem {
  id?: string;
  url?: string;
  external_url?: string;
  title?: string;
  content_html?: string;
  content_text?: string;
  summary?: string;
  image?: string;
  banner_image?: string;
  date_published?: string;
  date_modified?: string;
  authors?: JsonFeedAuthor[];
  author?: JsonFeedAuthor;
}

interface JsonFeedDoc {
  version?: string;
  title?: string;
  home_page_url?: string;
  feed_url?: string;
  description?: string;
  icon?: string;
  favicon?: string;
  items?: JsonFeedItem[];
}

export interface ParsedFeed {
  title: string;
  siteUrl: string;
  description: string;
  /** Absolute http(s) icon declared by the feed (<image><url>, Atom icon/logo),
   *  or '' when the feed does not advertise one. */
  iconUrl: string;
  articles: Article[];
}

/** Converts RSS 0.9x/2.0, RSS 1.0 (RDF), Atom XML and JSON Feed (1.0/1.1)
 *  into the same Article shape used by the local DB. */
export class RssParser {
  parse(xml: string, feedId: string, fallbackTitle: string): ParsedFeed {
    if (xml.trim().startsWith('{')) {
      return this.parseJsonFeed(xml.trim(), feedId, fallbackTitle);
    }
    const document: XmlNode = new XmlParser().parse(xml);
    const root: XmlNode | undefined = this.rootElement(document);
    const rootName: string = root ? XmlParser.localName(root.name).toLowerCase() : '';
    if (root !== undefined && rootName === 'rdf') {
      return this.parseRdf(root, feedId, fallbackTitle);
    }
    if (root !== undefined && rootName === 'feed') {
      return this.parseAtom(root, feedId, fallbackTitle);
    }
    if (root !== undefined && rootName === 'rss') {
      return this.parseRss2(root, feedId, fallbackTitle);
    }
    // Wrapped/non-standard root: fall back to locating the known containers.
    const rdf: XmlNode | undefined = XmlParser.firstDescendant(document, 'RDF');
    if (rdf !== undefined) {
      return this.parseRdf(rdf, feedId, fallbackTitle);
    }
    const feed: XmlNode | undefined = XmlParser.firstDescendant(document, 'feed');
    if (feed !== undefined) {
      return this.parseAtom(feed, feedId, fallbackTitle);
    }
    const channel: XmlNode | undefined = XmlParser.firstDescendant(document, 'channel');
    if (channel !== undefined) {
      return this.parseRss2(channel, feedId, fallbackTitle);
    }
    throw new Error('Unsupported feed format (expected RSS, Atom or JSON Feed)');
  }

  /** JSON Feed 1.0/1.1 (https://jsonfeed.org/version/1.1). Mirrors the RSS /
   *  Atom mapping: content_html wins over content_text (escaped to HTML),
   *  summary falls back to the body text, authors[0].name / author.name. */
  private parseJsonFeed(text: string, feedId: string, fallbackTitle: string): ParsedFeed {
    let doc: JsonFeedDoc;
    try {
      doc = JSON.parse(text) as JsonFeedDoc;
    } catch (error) {
      throw new Error('Unsupported feed format (invalid JSON)');
    }
    if (doc === null || typeof doc !== 'object') {
      throw new Error('Unsupported feed format (invalid JSON Feed)');
    }
    const version: string = doc.version ?? '';
    const items: JsonFeedItem[] = doc.items ?? [];
    if (version.length === 0 && items.length === 0) {
      throw new Error('Unsupported feed format (not a JSON Feed)');
    }
    const title: string = normalizeFeedText((doc.title ?? '') || fallbackTitle);
    const articles: Article[] = [];
    for (const item of items) {
      const link: string = this.firstNonEmpty([
        this.absoluteHttp(item.url ?? ''),
        this.absoluteHttp(item.external_url ?? ''),
      ]);
      const itemId: string = this.firstNonEmpty([
        item.id ?? '', link, item.title ?? '', title,
      ]);
      const contentHtmlRaw: string = item.content_html ?? '';
      const contentTextRaw: string = item.content_text ?? '';
      const content: string = contentHtmlRaw.length > 0
        ? contentHtmlRaw : this.plainTextToHtml(contentTextRaw);
      const summarySource: string = this.firstNonEmpty([
        item.summary ?? '', contentTextRaw, contentHtmlRaw,
      ]);
      const image: string = this.firstNonEmpty([
        this.absoluteHttp(item.image ?? ''),
        this.absoluteHttp(item.banner_image ?? ''),
        HtmlText.firstImage(contentHtmlRaw),
      ]);
      articles.push({
        id: `${feedId}|${itemId}`,
        feedId: feedId,
        feedTitle: title,
        title: (item.title ?? '') || title,
        author: this.jsonAuthor(item),
        link: link,
        summary: HtmlText.plainTextDecoded(summarySource).substring(0, ARTICLE_SUMMARY_MAX_CHARS),
        content: content,
        imageUrl: image,
        publishedAt: this.parseDate(this.firstNonEmpty([
          item.date_published ?? '', item.date_modified ?? '',
        ])),
        isRead: false,
        isStarred: false,
        fullContent: '',
      });
    }
    return {
      title: title,
      siteUrl: doc.home_page_url ?? '',
      description: doc.description ?? '',
      iconUrl: this.firstNonEmpty([
        this.absoluteHttp(doc.icon ?? ''),
        this.absoluteHttp(doc.favicon ?? ''),
      ]),
      articles: articles,
    };
  }

  private jsonAuthor(item: JsonFeedItem): string {
    const authors: JsonFeedAuthor[] = item.authors ?? [];
    if (authors.length > 0) {
      const name: string = authors[0].name ?? '';
      if (name.length > 0) {
        return name;
      }
    }
    if (item.author !== undefined) {
      return item.author.name ?? '';
    }
    return '';
  }

  private plainTextToHtml(text: string): string {
    if (text.length === 0) {
      return '';
    }
    return this.escapeText(text).replace(/\r\n|\r|\n/g, '<br>');
  }

  /** First element child of the synthetic document node. */
  private rootElement(document: XmlNode): XmlNode | undefined {
    for (const child of document.children) {
      if (child.name.length > 0) {
        return child;
      }
    }
    return undefined;
  }

  private parseRss2(node: XmlNode, feedId: string, fallbackTitle: string): ParsedFeed {
    // `node` is either the <rss> root or the <channel> itself (fallback path).
    const channel: XmlNode = XmlParser.firstDescendant(node, 'channel') ?? node;
    return this.buildRssFeed(channel, node, XmlParser.descendants(channel, 'item'), feedId, fallbackTitle);
  }

  /** RSS 1.0 (RDF): <item> elements are siblings of <channel> under <rdf:RDF>. */
  private parseRdf(rdf: XmlNode, feedId: string, fallbackTitle: string): ParsedFeed {
    const channel: XmlNode = XmlParser.firstDescendant(rdf, 'channel') ?? rdf;
    return this.buildRssFeed(channel, rdf, XmlParser.descendants(rdf, 'item'), feedId, fallbackTitle);
  }

  private buildRssFeed(
    channel: XmlNode, root: XmlNode, items: XmlNode[], feedId: string, fallbackTitle: string
  ): ParsedFeed {
    const title: string = normalizeFeedText(
      XmlParser.text(XmlParser.child(channel, 'title')) || fallbackTitle
    );
    const siteUrl: string = XmlParser.text(XmlParser.child(channel, 'link'));
    const description: string = XmlParser.text(XmlParser.child(channel, 'description'));
    const articles: Article[] = [];
    for (const item of items) {
      const titleText: string = XmlParser.text(XmlParser.child(item, 'title')) || title;
      const link: string = XmlParser.text(XmlParser.child(item, 'link'));
      const guid: string =
        XmlParser.text(XmlParser.child(item, 'guid')) || link || titleText;
      const content: string = this.firstNonEmpty([
        XmlParser.text(XmlParser.child(item, 'encoded')),
        XmlParser.text(XmlParser.child(item, 'content')),
        XmlParser.text(XmlParser.child(item, 'description')),
      ]);
      const summary: string = this.firstNonEmpty([
        XmlParser.text(XmlParser.child(item, 'description')),
        XmlParser.text(XmlParser.child(item, 'summary')),
      ]);
      articles.push({
        id: `${feedId}|${guid}`,
        feedId: feedId,
        feedTitle: title,
        title: titleText,
        author: this.firstNonEmpty([
          XmlParser.text(XmlParser.child(item, 'creator')),
          XmlParser.text(XmlParser.child(item, 'author')),
        ]),
        link: link,
        summary: HtmlText.plainTextDecoded(summary).substring(0, ARTICLE_SUMMARY_MAX_CHARS),
        content: content,
        imageUrl: this.findImage(item, content),
        publishedAt: Math.min(
          this.parseDate(
            this.firstNonEmpty([
              XmlParser.text(XmlParser.child(item, 'pubDate')),
              XmlParser.text(XmlParser.child(item, 'date')),
            ])
          ),
          Date.now()
        ),
        isRead: false,
        isStarred: false,
        fullContent: '',
      });
    }
    return {
      title: title, siteUrl: siteUrl, description: description,
      iconUrl: this.rssIcon(root, channel), articles: articles,
    };
  }

  private parseAtom(feed: XmlNode, feedId: string, fallbackTitle: string): ParsedFeed {
    const title: string = normalizeFeedText(
      XmlParser.text(XmlParser.child(feed, 'title')) || fallbackTitle
    );
    const siteUrl: string = this.atomLink(feed);
    const description: string = XmlParser.text(XmlParser.child(feed, 'subtitle'));

    const articles: Article[] = [];
    const entries: XmlNode[] = XmlParser.descendants(feed, 'entry');
    for (const entry of entries) {
      const titleText: string = XmlParser.text(XmlParser.child(entry, 'title')) || title;
      const link: string = this.atomLink(entry);
      const id: string = XmlParser.text(XmlParser.child(entry, 'id')) || link || titleText;
      const contentNode: XmlNode | undefined = XmlParser.child(entry, 'content');
      const summaryNode: XmlNode | undefined = XmlParser.child(entry, 'summary');
      let content: string = this.atomContentHtml(contentNode);
      if (content.length === 0) {
        content = this.atomContentHtml(summaryNode);
      }
      articles.push({
        id: `${feedId}|${id}`,
        feedId: feedId,
        feedTitle: title,
        title: titleText,
        author: this.atomAuthor(entry),
        link: link,
        summary: HtmlText.plainTextDecoded(this.atomContentHtml(summaryNode))
          .substring(0, ARTICLE_SUMMARY_MAX_CHARS),
        content: content,
        imageUrl: this.findImage(entry, content),
        publishedAt: Math.min(
          this.parseDate(
            this.firstNonEmpty([
              XmlParser.text(XmlParser.child(entry, 'published')),
              XmlParser.text(XmlParser.child(entry, 'updated')),
            ])
          ),
          Date.now()
        ),
        isRead: false,
        isStarred: false,
        fullContent: '',
      });
    }
    return {
      title: title, siteUrl: siteUrl, description: description,
      iconUrl: this.atomIcon(feed), articles: articles,
    };
  }

  /**
   * Pick the navigational link of an Atom feed/entry. Atom allows several
   * <link> children; taking the first one returned rel="self" (the feed XML)
   * or rel="enclosure" whenever those were listed before rel="alternate".
   * Prefer rel="alternate" (or no rel), favouring HTML targets, then fall
   * back to any non-navigational-irrelevant rel as a last resort.
   */
  private atomLink(node: XmlNode): string {
    let anyAlternate: string = '';
    let htmlAlternate: string = '';
    let fallback: string = '';
    for (const child of node.children) {
      if (XmlParser.localName(child.name) !== 'link') {
        continue;
      }
      const href: string = XmlParser.attr(child, 'href');
      if (href.length === 0) {
        continue;
      }
      const rel: string = XmlParser.attr(child, 'rel').toLowerCase();
      if (rel === '' || rel === 'alternate') {
        if (anyAlternate.length === 0) {
          anyAlternate = href;
        }
        const type: string = XmlParser.attr(child, 'type').toLowerCase();
        if (htmlAlternate.length === 0 && (type.length === 0 || type.indexOf('html') >= 0)) {
          htmlAlternate = href;
        }
        continue;
      }
      if (rel === 'self' || rel === 'enclosure' || rel === 'replies' || rel === 'edit' ||
        rel === 'edit-media' || rel === 'via' || rel === 'hub' || rel === 'license') {
        continue;
      }
      if (fallback.length === 0) {
        fallback = href;
      }
    }
    if (htmlAlternate.length > 0) {
      return htmlAlternate;
    }
    return anyAlternate.length > 0 ? anyAlternate : fallback;
  }

  /** Atom author lives in <author><name>; <contributor> and dc:creator are
   *  accepted as fallbacks. The old direct child lookup for 'name' always
   *  missed the nested <name> and produced an empty author. */
  private atomAuthor(entry: XmlNode): string {
    const author: XmlNode | undefined = XmlParser.child(entry, 'author') ??
      XmlParser.child(entry, 'contributor');
    if (author !== undefined) {
      const name: string = XmlParser.text(XmlParser.child(author, 'name'));
      if (name.length > 0) {
        return name;
      }
      const email: string = XmlParser.text(XmlParser.child(author, 'email'));
      if (email.length > 0) {
        return email;
      }
    }
    return XmlParser.text(XmlParser.child(entry, 'creator'));
  }

  private atomIcon(feed: XmlNode): string {
    const icon: string = this.absoluteHttp(XmlParser.text(XmlParser.child(feed, 'icon')));
    if (icon.length > 0) {
      return icon;
    }
    return this.absoluteHttp(XmlParser.text(XmlParser.child(feed, 'logo')));
  }

  /** Atom content/summary: plain text nodes are returned as-is, while
   *  type="xhtml" (or any rich content carrying child elements) is serialised
   *  back to HTML instead of being silently dropped as an empty text node. */
  private atomContentHtml(node: XmlNode | undefined): string {
    if (node === undefined) {
      return '';
    }
    if (node.children.length > 0) {
      return this.serializeChildren(node);
    }
    return XmlParser.text(node);
  }

  private serializeChildren(node: XmlNode): string {
    let out: string = '';
    for (const child of node.children) {
      out += this.serializeNode(child);
    }
    return out;
  }

  private serializeNode(node: XmlNode): string {
    const tag: string = XmlParser.localName(node.name).toLowerCase();
    let attrs: string = '';
    node.attributes.forEach((value: string, key: string): void => {
      attrs += ` ${XmlParser.localName(key).toLowerCase()}="${this.escapeAttribute(value)}"`;
    });
    const isVoid: boolean = tag === 'br' || tag === 'img' || tag === 'hr' || tag === 'meta' ||
      tag === 'link' || tag === 'input' || tag === 'source' || tag === 'wbr' || tag === 'col' ||
      tag === 'area' || tag === 'base' || tag === 'embed' || tag === 'param' || tag === 'track';
    if (isVoid) {
      return `<${tag}${attrs}>`;
    }
    return `<${tag}${attrs}>${this.escapeText(node.text)}${this.serializeChildren(node)}</${tag}>`;
  }

  private escapeText(text: string): string {
    return text.replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
  }

  private escapeAttribute(text: string): string {
    return this.escapeText(text).replace(/"/g, '&quot;');
  }

  private absoluteHttp(value: string): string {
    const trimmed: string = value.trim();
    return /^https?:\/\//i.test(trimmed) ? trimmed : '';
  }

  /** Feed-declared icon: RSS <image><url>, media/itunes image href or the
   *  RDF top-level <image><url> block. */
  private rssIcon(root: XmlNode, channel: XmlNode): string {
    const direct: string = this.imageUrlFrom(XmlParser.child(channel, 'image'));
    if (direct.length > 0) {
      return direct;
    }
    for (const image of XmlParser.descendants(root, 'image')) {
      const url: string = this.imageUrlFrom(image);
      if (url.length > 0) {
        return url;
      }
    }
    return '';
  }

  private imageUrlFrom(node: XmlNode | undefined): string {
    if (node === undefined) {
      return '';
    }
    const url: string = this.absoluteHttp(XmlParser.text(XmlParser.child(node, 'url')));
    if (url.length > 0) {
      return url;
    }
    return this.absoluteHttp(XmlParser.attr(node, 'href'));
  }

  private firstNonEmpty(values: string[]): string {
    for (const value of values) {
      if (value.length > 0) {
        return value;
      }
    }
    return '';
  }

  /** Android parity (buildArticleFromSyndEntry): an absent/unparseable date
   *  falls back to the sync moment, and any future timestamp (even clock
   *  skew) clamps to it — `takeIf { !it.isFuture(preDate) } ?: preDate`.
   *  parseEntryPublishedAt additionally handles numeric-second values. */
  private parseDate(value: string): number {
    const now: number = Date.now();
    return Math.min(parseEntryPublishedAt(value, now, now), now);
  }

  private findImage(item: XmlNode, content: string): string {
    const enclosure: string = XmlParser.attr(XmlParser.child(item, 'enclosure'), 'url');
    if (enclosure.length > 0 && enclosure.startsWith('http')) {
      return enclosure;
    }
    const thumbnail: string = XmlParser.attr(XmlParser.child(item, 'thumbnail'), 'url');
    if (thumbnail.length > 0 && thumbnail.startsWith('http')) {
      return thumbnail;
    }
    const mediaContent: string = XmlParser.attr(XmlParser.child(item, 'content'), 'url');
    if (mediaContent.length > 0 && mediaContent.startsWith('http')) {
      return mediaContent;
    }
    // Content fallback matches Android's `findThumbnail(syndEntry) ?:
    // findThumbnail(content ?: desc)`: enclosure in the HTML body first, then
    // the first <img> src, skipping inline data: URIs.
    return HtmlText.firstImage(content);
  }
}
