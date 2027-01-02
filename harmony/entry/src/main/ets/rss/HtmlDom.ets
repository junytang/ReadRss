/** Minimal HTML DOM used for Readability-like article extraction. */
export interface HtmlNode {
  tag: string;
  attrs: string;
  children: HtmlNode[];
  text: string;
  /** Memoized subtree stats; scoring visits many nodes repeatedly. */
  statsCache?: ContentStats;
}

/** Signals used by the generic content-scoring algorithm. */
export interface ContentStats {
  text: number;
  linkText: number;
  paragraphs: number;
  images: number;
  breaks: number;
}

/** Lenient HTML parser: enough structure for article-body extraction. */
export class HtmlDom {
  /** Guard for recursive scoring/serialization on deeply nested markup. */
  private static readonly MAX_DEPTH: number = 200;
  /** Node budget for parse(): a page that needs more nodes is pathological
   *  chrome (nav tables, thousands of empty divs), not an article body. Each
   *  node costs an object + children array on the shared JS heap, so without
   *  this cap one huge page could materialize hundreds of thousands of nodes
   *  (shared-heap OOM during scroll prefetch). */
  private static readonly MAX_NODES: number = 50000;

  static parse(html: string): HtmlNode {
    const root: HtmlNode = HtmlDom.node('#document');
    const stack: HtmlNode[] = [root];
    let i: number = 0;
    let nodeCount: number = 1;
    // figure is a container (it wraps images/captions), NOT a void tag.
    const voidTags: string[] = ['br', 'hr', 'img', 'input', 'meta', 'link', 'source', 'wbr'];
    while (i < html.length) {
      if (nodeCount >= HtmlDom.MAX_NODES) {
        break; // node budget exhausted: the rest is pathological chrome
      }
      if (html.startsWith('<!--', i)) {
        const end: number = html.indexOf('-->', i + 4);
        i = end < 0 ? html.length : end + 3;
        continue;
      }
      if (html.charAt(i) !== '<') {
        const next: number = html.indexOf('<', i);
        const raw: string = next < 0 ? html.substring(i) : html.substring(i, next);
        const text: string = raw.replace(/\s+/g, ' ').trim();
        if (text.length > 0) {
          // Keep text as an ordered child so inline <br>/<a> keep their position.
          const textNode: HtmlNode = HtmlDom.node('#text');
          textNode.text = text;
          stack[stack.length - 1].children.push(textNode);
          nodeCount++;
        }
        i = next < 0 ? html.length : next;
        continue;
      }
      const gt: number = html.indexOf('>', i + 1);
      if (gt < 0) {
        break;
      }
      let rawTag: string = html.substring(i + 1, gt).trim();
      i = gt + 1;
      if (rawTag.startsWith('/')) {
        // Pop up to the matching open tag instead of blindly popping one level.
        // Lenient HTML often has skipped or stray closing tags; a blind pop can
        // prematurely close an ancestor such as the article container.
        const closeTag: string = rawTag.substring(1).trim().toLowerCase();
        for (let s: number = stack.length - 1; s > 0; s--) {
          if (stack[s].tag === closeTag) {
            stack.length = s;
            break;
          }
        }
        continue;
      }
      if (rawTag.startsWith('!') || rawTag.startsWith('?')) continue;
      const selfClosing: boolean = rawTag.endsWith('/');
      if (selfClosing) rawTag = rawTag.substring(0, rawTag.length - 1).trim();
      const space: number = HtmlDom.firstSpace(rawTag);
      const tag: string = (space < 0 ? rawTag : rawTag.substring(0, space)).toLowerCase();
      const attrs: string = space < 0 ? '' : rawTag.substring(space);
      const node: HtmlNode = HtmlDom.node(tag, attrs);
      stack[stack.length - 1].children.push(node);
      nodeCount++;
      if (!selfClosing && voidTags.indexOf(tag) < 0) stack.push(node);
    }
    return root;
  }

  private static node(tag: string, attrs: string = ''): HtmlNode {
    return { tag: tag, attrs: attrs, children: [], text: '' };
  }

  private static firstSpace(value: string): number {
    for (let i = 0; i < value.length; i++) {
      const c: string = value.charAt(i);
      if (c === ' ' || c === '\t' || c === '\n' || c === '\r') return i;
    }
    return -1;
  }

  /** Total text length of a node including descendants. */
  static textLength(node: HtmlNode, depth: number = 0): number {
    if (depth > HtmlDom.MAX_DEPTH) {
      return 0;
    }
    let total: number = node.text.length;
    for (const child of node.children) {
      total += HtmlDom.textLength(child, depth + 1);
    }
    return total;
  }

  /** Count images inside a node (including descendants). */
  static imageCount(node: HtmlNode, depth: number = 0): number {
    if (depth > HtmlDom.MAX_DEPTH) {
      return 0;
    }
    let count: number = node.tag === 'img' ? 1 : 0;
    for (const child of node.children) {
      count += HtmlDom.imageCount(child, depth + 1);
    }
    return count;
  }

  /** Android-style CMS content hints, supporting both "-" and "_" separators. */
  private static isContentNode(node: HtmlNode): boolean {
    if (node.tag === 'article') return true;
    const hints: string = node.attrs.toLowerCase();
    return /entry[-_]content|post[-_]content|post[-_]single[-_]content|article[-_]content|content[-_]body|rich_media_content|articlebody|post[-_]body|main[-_]content|post[-_]text|p[-_]mainnew/.test(hints);
  }

  /**
   * Collect ALL content containers at the first level that has any, because
   * article bodies are often split into several sibling divs/p nodes.
   */
  static findContentContainers(node: HtmlNode): HtmlNode[] {
    const matched: HtmlNode[] = [];
    for (const child of node.children) {
      if (HtmlDom.isContentNode(child) && HtmlDom.textLength(child) > 120) {
        matched.push(child);
      }
    }
    if (matched.length > 0) return matched;
    for (const child of node.children) {
      const found: HtmlNode[] = HtmlDom.findContentContainers(child);
      if (found.length > 0) return found;
    }
    return [];
  }

  /**
   * Fallback Readability-like heuristic: keep the child with the most text and
   * discard siblings, but stop once the node holds multiple images so a photo
   * sequence is preserved.
   */
  static selectArticle(root: HtmlNode): HtmlNode {
    let current: HtmlNode = root;
    for (;;) {
      if (current.tag === 'article' || HtmlDom.imageCount(current) >= 2) break;
      let best: HtmlNode | undefined = undefined;
      let bestLength: number = 0;
      for (const child of current.children) {
        const length: number = HtmlDom.textLength(child);
        if (length > bestLength) {
          bestLength = length;
          best = child;
        }
      }
      if (!best || bestLength < 200) break;
      current = best;
    }
    return current;
  }

  /** Accumulate the signals used by the generic content-scoring algorithm.
   *  Memoized on the node: bestContentNode and drillToContent revisit the same
   *  subtrees several times, which was O(N²) on long articles. */
  private static stats(node: HtmlNode, depth: number = 0): ContentStats {
    if (node.statsCache !== undefined) {
      return node.statsCache;
    }
    // Maliciously nested markup must not overflow the JS stack.
    if (depth > HtmlDom.MAX_DEPTH) {
      return { text: 0, linkText: 0, paragraphs: 0, images: 0, breaks: 0 };
    }
    let text: number = node.text.length;
    let linkText: number = 0;
    let paragraphs: number = 0;
    let images: number = 0;
    let breaks: number = 0;
    if (node.tag === 'a') {
      linkText = HtmlDom.textLength(node);
    }
    if (node.tag === 'p') {
      paragraphs = 1;
    }
    if (node.tag === 'img') {
      images = 1;
    }
    if (node.tag === 'br') {
      breaks = 1;
    }
    for (const child of node.children) {
      const childStats: ContentStats = HtmlDom.stats(child, depth + 1);
      text += childStats.text;
      linkText += childStats.linkText;
      paragraphs += childStats.paragraphs;
      images += childStats.images;
      breaks += childStats.breaks;
    }
    const result: ContentStats = {
      text: text, linkText: linkText, paragraphs: paragraphs,
      images: images, breaks: breaks,
    };
    node.statsCache = result;
    return result;
  }

  private static classAndId(node: HtmlNode): string {
    let result: string = '';
    const matcher: RegExp = /\b(?:class|id)\s*=\s*(["'])([^"']*)\1/gi;
    let match: Array<string> | null = matcher.exec(node.attrs);
    while (match !== null) {
      result += ` ${match[2]}`;
      match = matcher.exec(node.attrs);
    }
    return result.toLowerCase();
  }

  /** Drop WordPress-style taxonomy tokens (`category-online-tools`, `tag-…`,
   *  `author-…`, `format-…`) before chrome keyword matching. Appinn wraps the
   *  whole article in `class="... category-online-tools ..."`; the `tools`
   *  keyword used to match that wrapper and the extractor discarded the body. */
  static withoutTaxonomyClasses(classes: string): string {
    return classes.replace(/\b(?:category|tag|post_tag|author|type|status|format|has)-[a-z0-9_-]+/g, ' ');
  }

  /** Readability-like score: dense text and paragraphs win, link-heavy chrome loses. */
  private static contentScore(node: HtmlNode): number {
    const stats: ContentStats = HtmlDom.stats(node);
    const chrome: string = HtmlDom.withoutTaxonomyClasses(HtmlDom.classAndId(node));
    let penalty: number =
      /header|footer|nav|sidebar|rightbar|leftbar|menu|comment|share|related|recommend|advert|promo|download|pagination|breadcrumb|toolbar|login|copyright|meta|notice|guide|ads|tools|pro-campaign|pro-unit|campaign|adsbygoogle/.test(chrome)
        ? 200 : 0;
    const linkRatio: number = stats.text > 0 ? stats.linkText / stats.text : 0;
    // A block whose text is almost entirely anchor text is a recommendation /
    // video / related-link list, even when each item wraps its title in <p>
    // and an <img> thumbnail (which otherwise collects the paragraph/image
    // bonuses and can outscore the real article body). Penalise it again by
    // the link-text volume so those bonuses can never lift a link list to the
    // top. Threshold 0.65 sits above the most link-heavy article body in the
    // fixture set (V2EX link post: 0.51).
    if (linkRatio > 0.65) {
      penalty += Math.floor(stats.linkText * 1.5);
    }
    // Rich-text signals: <p> paragraphs, several <br>, or multiple images.
    // Link-heavy nodes with none of these are chrome (nav/footer). A single
    // small icon in a footer is not enough to count as article content.
    const rich: boolean = stats.paragraphs > 0 || stats.breaks >= 2 || stats.images >= 2;
    if (!rich) {
      if (stats.paragraphs === 0 && linkRatio > 0.2) {
        penalty += 200;
      }
    }
    const breakBonus: number = stats.breaks >= 2 ? stats.breaks * 15 : 0;
    return stats.text - stats.linkText * 2 + stats.paragraphs * 30 +
      stats.images * 10 + breakBonus - penalty;
  }

  private static isBlock(node: HtmlNode): boolean {
    return node.tag === 'div' || node.tag === 'article' ||
      node.tag === 'section' || node.tag === 'main';
  }

  /** Pick the block container with the strongest article signal. */
  static bestContentNode(root: HtmlNode): HtmlNode | undefined {
    let best: HtmlNode | undefined = undefined;
    let bestScore: number = -1e18;
    const stack: HtmlNode[] = [root];
    while (stack.length > 0) {
      const node: HtmlNode = stack.pop() as HtmlNode;
      if (HtmlDom.isBlock(node)) {
        const stats: ContentStats = HtmlDom.stats(node);
        // One-character posts ("？") and image-only posts are valid articles;
        // let text OR images into the candidate set and let scoring decide.
        if (stats.text >= 1 || stats.images >= 1) {
          const score: number = HtmlDom.contentScore(node);
          if (score > bestScore) {
            bestScore = score;
            best = node;
          }
        }
      }
      for (const child of node.children) {
        stack.push(child);
      }
    }
    return best;
  }

  /** Walk inward while a child keeps most of the parent's score. */
  static drillToContent(node: HtmlNode): HtmlNode {
    let current: HtmlNode = node;
    let currentScore: number = HtmlDom.contentScore(current);
    for (;;) {
      let bestChild: HtmlNode | undefined = undefined;
      let bestScore: number = -1e18;
      for (const child of current.children) {
        const childStats: ContentStats = HtmlDom.stats(child);
        if (!HtmlDom.isBlock(child) ||
            (childStats.text < 1 && childStats.images < 1)) {
          continue;
        }
        const score: number = HtmlDom.contentScore(child);
        if (score > bestScore) {
          bestScore = score;
          bestChild = child;
        }
      }
      const childStats: ContentStats = bestChild === undefined
        ? { text: 0, linkText: 0, paragraphs: 0, images: 0, breaks: 0 }
        : HtmlDom.stats(bestChild);
      // If the best child is text-only but a sibling is a pure image block
      // (>=1 image, almost no text), stay on the parent: it already holds the
      // complete text+image article body. The <10-char text check excludes
      // author lines/avatars, so even a single article image is kept.
      if (childStats.images === 0) {
        let siblingImageGroup: boolean = false;
        for (const child of current.children) {
          if (!HtmlDom.isBlock(child)) {
            continue;
          }
          const sib: ContentStats = HtmlDom.stats(child);
          if (sib.images >= 1 && sib.text < 10) {
            siblingImageGroup = true;
            break;
          }
        }
        if (siblingImageGroup) {
          break;
        }
      }
      // A child holding multiple images is a strong sign of the real article
      // body; allow descending even when its score is somewhat lower. The
      // text-only threshold is 0.6 rather than 0.7 so a wrapper (title +
      // metadata header + body) still descends into the body container.
      const threshold: number = childStats.images >= 2 ? 0.5 : 0.6;
      if (bestChild === undefined || bestScore < currentScore * threshold) {
        break;
      }
      current = bestChild;
      currentScore = bestScore;
    }
    return current;
  }

  /** Wrap sibling nodes into a document node for serialization. */
  static wrap(nodes: HtmlNode[]): HtmlNode {
    const root: HtmlNode = HtmlDom.node('#document');
    root.children = nodes;
    return root;
  }

  private static readonly VOID_TAGS: string[] =
    ['br', 'hr', 'img', 'input', 'meta', 'link', 'source', 'wbr'];

  static toHtml(node: HtmlNode, depth: number = 0): string {
    if (depth > HtmlDom.MAX_DEPTH) {
      return '';
    }
    // Array + join avoids one intermediate string allocation per child.
    const parts: string[] = [];
    if (node.tag !== '#document' && node.tag !== '#text') {
      parts.push(`<${node.tag}${node.attrs}>`);
    }
    if (node.text.length > 0) {
      parts.push(node.text);
    }
    for (const child of node.children) {
      parts.push(HtmlDom.toHtml(child, depth + 1));
    }
    if (node.tag !== '#document' && node.tag !== '#text'
      && HtmlDom.VOID_TAGS.indexOf(node.tag) < 0) {
      parts.push(`</${node.tag}>`);
    }
    return parts.join('');
  }
}
