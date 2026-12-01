import { XmlParser } from './XmlParser';

/** Shared HTML text extraction for the sync services and the RSS parser.
 *  These are the regex approximations of Android RssHelper's Jsoup-based
 *  extraction (shortDescription uses Readability4J there); each variant
 *  preserves the exact chain of the service it was extracted from. Pure
 *  static functions so they can be unit-tested without a service instance. */
export class HtmlText {
  /** Strip script/style/noscript blocks and all tags, collapse whitespace and
   *  decode entities. Used for GReader and local-RSS article summaries. */
  static plainTextDecoded(html: string): string {
    const cleaned: string = html.replace(/<(script|style|noscript)\b[^>]*>[\s\S]*?<\/\1>/gi, ' ');
    return XmlParser.decode(cleaned.replace(/<[^>]*>/g, ' ').replace(/\s+/g, ' ')).trim();
  }

  /** Fever variant: keep block-element boundaries as newlines, strip the
   *  remaining tags without inserting spaces, then decode entities (exactly
   *  the previous Fever plainText + FeverApi.decodeHtml chain). */
  static plainTextWithBreaks(html: string): string {
    const cleaned: string = html.replace(/<(script|style|noscript)\b[^>]*>[\s\S]*?<\/\1>/gi, ' ');
    const withBreaks: string = cleaned
      .replace(/<\/(p|div|br|li|h[1-6])>/gi, '\n')
      .replace(/<br\s*\/?>/gi, '\n');
    return XmlParser.decode(withBreaks.replace(/<[^>]*>/g, '')).replace(/[^\S\n]+/g, ' ').trim();
  }

  /** Miniflux variant: strip tags WITHOUT decoding entities — the server
   *  already returns sanitized HTML and Miniflux summaries keep raw text. */
  static plainTextRaw(html: string): string {
    return html
      .replace(/<script[\s\S]*?<\/script>/gi, ' ')
      .replace(/<style[\s\S]*?<\/style>/gi, ' ')
      .replace(/<[^>]+>/g, ' ')
      .replace(/\s+/g, ' ')
      .trim();
  }

  /** First thumbnail candidate for a list row: the RSS enclosure url, else
   *  the first <img> src, skipping inline data: URIs (Android
   *  RssHelper.findThumbnail parity). */
  static firstImage(html: string): string {
    const enclosure: Array<string> | null =
      html.match(/<enclosure\s+url="([^"]+)"\s+type="[^"]*"\s*\/>/);
    if (enclosure && enclosure.length > 1 && enclosure[1].trim().length > 0) {
      return enclosure[1];
    }
    const match: Array<string> | null = html.match(/img.*?src=(["'])((?!data)[\s\S]*?)\1/i);
    return match && match.length > 2 && !match[2].startsWith('data:') ? match[2] : '';
  }
}
