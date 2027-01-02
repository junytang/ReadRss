/**
 * Sanitises untrusted article HTML before it is handed to the reader WebView.
 *
 * The reader renders content from arbitrary RSS/Atom/Fever/GReader/Miniflux
 * sources inside an ArkWeb instance that keeps JavaScript enabled (the reader's
 * own page script needs it) and exposes a small native bridge. Without this
 * filter a malicious feed could run script, fire inline event handlers or use
 * `javascript:` URLs with the bridge's privileges.
 *
 * The sanitiser is a pure string transform so it can be unit-tested without a
 * WebView. It is defence in depth: WebViewHtml also ships a nonce-based CSP and
 * the WebView itself disables file access, DOM storage and mixed content.
 */

/** Tags whose entire subtree (including text) must be dropped. */
const DROP_WITH_CONTENT: string[] = ['script', 'noscript', 'object', 'applet', 'template'];

/** Tags that are removed while keeping their text/inner markup. */
const DROP_TAG_ONLY: string[] = [
  'meta', 'base', 'link', 'embed', 'input', 'button', 'textarea', 'select',
  'option', 'form', 'frame', 'frameset', 'param', 'marquee',
];

/** Attributes carrying URLs whose schemes must be validated. */
const URL_ATTRS: string[] = [
  'href', 'src', 'action', 'formaction', 'poster', 'background', 'cite',
  'data', 'xlink:href', 'srcset',
];

/** Attributes that are always dropped regardless of value. */
const ALWAYS_DROP_ATTRS: string[] = ['srcdoc', 'ping'];

/** Only these https hosts may keep their embed iframe (video players). */
const ALLOWED_FRAME_PREFIXES: string[] = [
  'https://www.youtube.com/',
  'https://www.youtube-nocookie.com/',
  'https://player.bilibili.com/',
  'https://player.vimeo.com/',
];

/** True for an absolute http(s) URL (used for links, images and bridge args). */
export function isHttpUrl(url: string): boolean {
  const text: string = url.trim().toLowerCase();
  return text.startsWith('http://') || text.startsWith('https://');
}

/**
 * Main-frame navigation policy for the reader WebView: allow http(s) links
 * (in-article navigation), about:blank for loadData, and the data:text/html
 * document the base64 loadData path produces; reject everything else.
 */
export function isAllowedWebNavigation(url: string): boolean {
  if (url.length === 0) {
    return true;
  }
  const text: string = url.trim().toLowerCase();
  return isHttpUrl(text) || text === 'about:blank' || text.startsWith('data:text/html');
}

function decodeEntities(value: string): string {
  return value.replace(/&(#x[0-9a-fA-F]+|#\d+|[a-zA-Z]+);/g,
    (match: string, token: string): string => {
      if (token.startsWith('#x') || token.startsWith('#X')) {
        const code: number = Number.parseInt(token.substring(2), 16);
        return Number.isFinite(code) ? String.fromCodePoint(Math.min(code, 0x10FFFF)) : match;
      }
      if (token.startsWith('#')) {
        const code: number = Number.parseInt(token.substring(1), 10);
        return Number.isFinite(code) ? String.fromCodePoint(Math.min(code, 0x10FFFF)) : match;
      }
      const lower: string = token.toLowerCase();
      if (lower === 'colon') return ':';
      if (lower === 'tab') return '\t';
      if (lower === 'newline') return '\n';
      if (lower === 'lt') return '<';
      if (lower === 'gt') return '>';
      if (lower === 'amp') return '&';
      return match;
    });
}

/**
 * True when a URL attribute carries a script-capable or local-file scheme.
 * Entity-encoded and control-character-obfuscated forms are normalised first
 * because browsers resolve those before checking the scheme.
 */
export function isDangerousUrl(value: string): boolean {
  const decoded: string = decodeEntities(value);
  const compact: string = decoded.replace(/[\u0000-\u0020\u007f]+/g, '').toLowerCase();
  if (compact.startsWith('javascript:') || compact.startsWith('vbscript:')
    || compact.startsWith('livescript:') || compact.startsWith('file:')) {
    return true;
  }
  return compact.startsWith('data:text/html') || compact.startsWith('data:image/svg');
}

function isDangerousStyle(value: string): boolean {
  const compact: string = decodeEntities(value).replace(/\s+/g, '').toLowerCase();
  return compact.indexOf('expression(') >= 0
    || compact.indexOf('javascript:') >= 0
    || compact.indexOf('vbscript:') >= 0
    || compact.indexOf('behavior:') >= 0
    || compact.indexOf('-moz-binding') >= 0;
}

function attributeValue(rawAttrs: string, wanted: string): string {
  const tokenRe: RegExp = /\s+[a-zA-Z_:][\w:.-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?/g;
  let match: RegExpExecArray | null = tokenRe.exec(rawAttrs);
  while (match !== null) {
    const token: string = match[0];
    const eq: number = token.indexOf('=');
    if (eq > 0) {
      const name: string = token.substring(0, eq).trim().toLowerCase();
      if (name === wanted) {
        let value: string = token.substring(eq + 1).trim();
        if (value.length >= 2 && ((value.startsWith('"') && value.endsWith('"'))
          || (value.startsWith("'") && value.endsWith("'")))) {
          value = value.substring(1, value.length - 1);
        }
        return value;
      }
    }
    match = tokenRe.exec(rawAttrs);
  }
  return '';
}

function sanitizeAttributes(rawAttrs: string): string {
  const kept: string[] = [];
  const tokenRe: RegExp = /\s+[a-zA-Z_:][\w:.-]*(?:\s*=\s*(?:"[^"]*"|'[^']*'|[^\s"'=<>`]+))?/g;
  let match: RegExpExecArray | null = tokenRe.exec(rawAttrs);
  while (match !== null) {
    const token: string = match[0];
    const eq: number = token.indexOf('=');
    const name: string = (eq < 0 ? token : token.substring(0, eq)).trim();
    const lower: string = name.toLowerCase();
    match = tokenRe.exec(rawAttrs);
    if (name.length === 0) {
      continue;
    }
    // Inline event handlers, with or without a value, never survive.
    if (lower.startsWith('on') || ALWAYS_DROP_ATTRS.indexOf(lower) >= 0) {
      continue;
    }
    if (eq < 0) {
      kept.push(` ${name}`);
      continue;
    }
    let value: string = token.substring(eq + 1).trim();
    let quote: string = '"';
    if (value.length >= 2 && ((value.startsWith('"') && value.endsWith('"'))
      || (value.startsWith("'") && value.endsWith("'")))) {
      quote = value.charAt(0);
      value = value.substring(1, value.length - 1);
    }
    if (lower === 'style') {
      if (!isDangerousStyle(value)) {
        kept.push(` ${name}=${quote}${value}${quote}`);
      }
      continue;
    }
    if (URL_ATTRS.indexOf(lower) >= 0 && isDangerousUrl(value)) {
      continue;
    }
    kept.push(` ${name}=${quote}${value}${quote}`);
  }
  return kept.join('');
}

function isAllowedFrameSrc(src: string): boolean {
  const lower: string = decodeEntities(src).trim().toLowerCase();
  if (isDangerousUrl(lower)) {
    return false;
  }
  for (const prefix of ALLOWED_FRAME_PREFIXES) {
    if (lower.startsWith(prefix)) {
      return true;
    }
  }
  return false;
}

function sanitizeStyleBlocks(html: string): string {
  return html.replace(/<style\b([^>]*)>([\s\S]*?)<\/style\s*>/gi,
    (whole: string, attrs: string, css: string): string => {
      const cleaned: string = css
        .replace(/@import\b[^;]*;?/gi, '')
        .replace(/expression\s*\(/gi, 'blocked(')
        .replace(/javascript\s*:/gi, 'blocked:')
        .replace(/vbscript\s*:/gi, 'blocked:')
        .replace(/behavior\s*:/gi, 'blocked:')
        .replace(/-moz-binding/gi, 'blocked');
      const cleanAttrs: string = sanitizeAttributes(attrs);
      return `<style${cleanAttrs}>${cleaned}</style>`;
    });
}

function cleanIframeOpen(rawAttrs: string): string {
  const src: string = attributeValue(rawAttrs, 'src');
  if (!isAllowedFrameSrc(src)) {
    return '';
  }
  let attrs: string = rawAttrs.trimEnd();
  if (attrs.endsWith('/')) {
    attrs = attrs.substring(0, attrs.length - 1);
  }
  return `<iframe${sanitizeAttributes(attrs)}></iframe>`;
}

/** Whitelist-embed pass: keep only https video iframes, drop every other one. */
function sanitizeIframes(html: string): string {
  let result: string = html.replace(/<iframe\b([^>]*)>[\s\S]*?<\/iframe\s*>/gi,
    (whole: string, rawAttrs: string): string => cleanIframeOpen(rawAttrs));
  // Self-closing or unclosed iframes (malformed HTML): same policy. Consume
  // an immediately following closing tag so an already-normalised allowed
  // iframe is not rewritten twice into a duplicated </iframe>.
  result = result.replace(/<iframe\b([^>]*)>(?:<\/iframe\s*>)?/gi,
    (whole: string, rawAttrs: string): string => cleanIframeOpen(rawAttrs));
  return result;
}

function sanitizeTags(html: string): string {
  // Tag pattern tolerates `>` inside quoted attribute values.
  return html.replace(/<([a-zA-Z][\w:-]*)((?:[^>"']|"[^"]*"|'[^']*')*)>/g,
    (whole: string, rawName: string, rawAttrs: string): string => {
      const name: string = rawName.toLowerCase();
      if (DROP_TAG_ONLY.indexOf(name) >= 0) {
        return '';
      }
      if (name === 'iframe') {
        // Already normalised by sanitizeIframes(); keep the trusted embed as-is.
        return whole;
      }
      let attrs: string = rawAttrs;
      let selfClosing: boolean = false;
      const trimmed: string = attrs.trimEnd();
      if (trimmed.endsWith('/')) {
        selfClosing = true;
        attrs = trimmed.substring(0, trimmed.length - 1);
      }
      const clean: string = sanitizeAttributes(attrs);
      return `<${rawName}${clean}${selfClosing ? '/' : ''}>`;
    });
}

function stripDangerousBlocks(html: string, tag: string): string {
  const paired: RegExp = new RegExp(`<${tag}\\b[^>]*>[\\s\\S]*?<\\/${tag}\\s*>`, 'gi');
  // An unclosed dangerous tag swallows the rest of the document in a browser's
  // HTML parser, so drop everything from that tag to the end instead of only
  // the opening tag (which left script source as visible text).
  const unclosed: RegExp = new RegExp(`<${tag}\\b[\\s\\S]*$`, 'i');
  return html.replace(paired, '').replace(unclosed, '');
}

/** Sanitise untrusted article body HTML for the reader WebView. */
export function sanitizeArticleHtml(body: string): string {
  if (body.length === 0) {
    return '';
  }
  let result: string = body;
  for (const tag of DROP_WITH_CONTENT) {
    result = stripDangerousBlocks(result, tag);
  }
  result = sanitizeStyleBlocks(result);
  // SVG animation elements can rewrite href/attribute values without an
  // on* handler (e.g. <animate attributeName="href" to="javascript:...">);
  // they have no place in an article body.
  result = result.replace(/<foreignObject\b[^>]*>[\s\S]*?<\/foreignObject\s*>/gi, '');
  result = result.replace(/<\/?(animate|animatemotion|animatetransform|set)\b[^>]*>/gi, '');
  result = sanitizeIframes(result);
  result = sanitizeTags(result);
  // Closing tags of removed elements (their opening tag is gone) are dropped.
  for (const tag of DROP_TAG_ONLY) {
    result = result.replace(new RegExp(`<\\/${tag}\\s*>`, 'gi'), '');
  }
  result = result.replace(/<\/(script|noscript|object|applet|template)\s*>/gi, '');
  return result;
}

/** Sanitise the `style` attribute of an element (kept for reuse/testing). */
export function sanitizeStyleAttribute(value: string): string {
  return isDangerousStyle(value) ? '' : value;
}
