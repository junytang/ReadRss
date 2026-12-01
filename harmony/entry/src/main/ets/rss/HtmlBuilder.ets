import { Article } from '../model/Models';
import { WebViewStyle } from './WebViewStyle';
import { WebViewHtml } from './WebViewHtml';
import { FULL_CONTENT_VERSION_MARKER } from './FullContentFetcher';

/** Body used by the reader-style live preview. It is rendered through the very
 *  same build() pipeline as a real article, so the preview cannot drift. */
const PREVIEW_BODY: string =
  '<h1>一级标题示例</h1>' +
  '<p>第一段占位文字，用来实时预览正文字号、行距、字体、字符间距和对齐方式。调整下方设置，这里会按照实际全文阅读的样式立即变化。</p>' +
  '<h2>二级标题示例</h2>' +
  '<p>第二段占位文字。全文阅读的正文会以设置的字号、页边距、行距和字符间距显示，段落之间保留一个字号的间距。</p>' +
  '<h3>三级标题示例</h3>' +
  '<p>第三段占位文字，用来观察两端对齐与字符间距在整段文字中的效果。</p>';

/** Builds the reader HTML using the same template/CSS system as Android's WebViewHtml. */
export class HtmlBuilder {
  /** Sample article for the settings preview — identical code path to build(). */
  static buildPreview(
    dark: boolean, fontSize: number, pageMargin: number, lineSpacing: number,
    fontFamily: string, letterSpacing: number, textAlign: number,
    extraCss: string = '', themeIndex: number = 0
  ): string {
    const sample: Article = {
      id: 'preview', feedId: '', feedTitle: '', title: '预览标题', author: '',
      link: '', summary: '', content: PREVIEW_BODY, fullContent: '', imageUrl: '',
      publishedAt: 0, isRead: true, isStarred: false,
    };
    return HtmlBuilder.build(
      sample, dark, fontSize, pageMargin, lineSpacing, fontFamily,
      letterSpacing, textAlign, extraCss, themeIndex
    );
  }

  static build(
    article: Article, dark: boolean, fontSize: number, pageMargin: number,
    lineSpacing: number, fontFamily: string,
    letterSpacing: number = 0.5, textAlign: number = 0, extraCss: string = '',
    themeIndex: number = 0
  ): string {
    // Android only renders the article body; title/time are native UI.
    // A fullContent that is only the version marker means extraction failed
    // (e.g. a JS-rendered site); fall back to the RSS content, which often has
    // the images and text the feed provided.
    let body: string = article.fullContent.replace(FULL_CONTENT_VERSION_MARKER, '');
    if (body.length === 0) {
      body = article.content;
    }
    if (body.length === 0) {
      body = HtmlBuilder.escape(article.summary).replace(/\n/g, '<br/>');
    }
    // Render the article title inside the WebView (centered, above the body).
    if (article.title.length > 0) {
      body = `<h1 class="article-title">${HtmlBuilder.escape(article.title)}</h1>` + body;
    }
    // Each pass is a full-body regex scan; most bodies never contain the
    // pattern, so a cheap one-shot test skips the scan (and the replace
    // machinery + string churn) on the common path.
    if (/\<img/i.test(body)) {
      // IT之家等站点用占位 src + data-original 保存真实图片地址。
      // 必须替换现有 src 的值，而不是追加第二个 src 属性（否则 WebView 取占位图）。
      body = HtmlBuilder.normalizeImages(body);
    }
    if (/padding-top/i.test(body)) {
      body = HtmlBuilder.removeAspectRatioPadding(body);
    }
    if (/\<p/i.test(body)) {
      body = HtmlBuilder.collapseEmptyBreaks(body);
    }
    if (/["']\/\//.test(body)) {
      body = body.replace(/(["'])(\/\/[^"']+)\1/g, '$1https:$2$1');
    }

    const style: string = WebViewStyle.get(
      dark, fontSize, fontFamily, pageMargin, lineSpacing,
      letterSpacing, textAlign, themeIndex
    ) + extraCss;
    const baseHref: string = article.link.length > 0
      ? HtmlBuilder.escape(article.link)
      : '';
    return WebViewHtml.fill(style, baseHref, body);
  }

  private static attribute(tag: string, name: string): string {
    const match: Array<string> | null = tag.match(
      new RegExp('\\s' + name + '\\s*=\\s*(["\'])([^"\']*)\\1', 'i')
    );
    return match && match.length > 2 ? match[2] : '';
  }

  private static normalizeImages(html: string): string {
    return html.replace(/<img\b[^>]*>/gi, (tag: string) => {
      const real: string = HtmlBuilder.attribute(tag, 'data-original') ||
        HtmlBuilder.attribute(tag, 'data-src') ||
        HtmlBuilder.attribute(tag, 'data-lazy-src');
      if (real.length === 0) {
        return tag;
      }
      let normalized: string = tag;
      if (/\ssrc\s*=\s*(["'])[^"']*\1/i.test(normalized)) {
        normalized = normalized.replace(/(\ssrc\s*=\s*)(["'])[^"']*\2/i, `$1$2${real}$2`);
      } else {
        normalized = normalized.replace(/^<img/, `<img src="${real}"`);
      }
      // Strip non-standard / lazy-load attributes that can confuse the WebView.
      normalized = normalized.replace(/\s(?:w|h|data-[\w-]+|srcset)\s*=\s*(["'])[^"']*\1/gi, '');
      return normalized;
    });
  }

  /**
   * Image wrappers use the "padding-top: X%" aspect-ratio trick, which needs
   * CSS (absolute positioning) the reader WebView doesn't apply. The padding
   * then renders as a huge empty gap above each image. Percentage padding is
   * only used for this trick, so strip it globally from inline styles.
   */
  private static removeAspectRatioPadding(html: string): string {
    return html.replace(/padding-top\s*:\s*[\d.]+%\s*;?/gi, '');
  }

  /**
   * Some feeds use <p ...><br></p> as a blank line. In ArkWeb the paragraph's
   * default margins plus the <br> render as roughly four lines of whitespace.
   * Collapse those empty paragraphs to a single <br/> so a blank line is one line.
   */
  private static collapseEmptyBreaks(html: string): string {
    // Avoid \\b assertions: on some ArkTS engines they do not match as in JS.
    const patterns: RegExp[] = [
      /<p[^>]*>\s*<br[^>]*>\s*(?:<\/br>)?\s*<\/p>/gi,
      /<p[^>]*>\s*(?:&nbsp;)+\s*<\/p>/gi,
      /<p[^>]*>\s*<\/p>/gi,
    ];
    let result: string = html;
    for (const pattern of patterns) {
      // Remove the empty paragraph entirely: adjacent paragraph margins then
      // collapse to a single ~one-line gap. Replacing it with <br/> would add
      // another full line on top of those margins (~2-3 lines of whitespace).
      result = result.replace(pattern, '');
    }
    return result;
  }

  static escape(value: string): string {
    return value
      .replace(/&/g, '&amp;')
      .replace(/</g, '&lt;')
      .replace(/>/g, '&gt;')
      .replace(/"/g, '&quot;')
      .replace(/'/g, '&#39;');
  }
}
