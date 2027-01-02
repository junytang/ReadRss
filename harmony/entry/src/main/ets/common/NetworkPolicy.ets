import { t } from './I18n';

/**
 * Transport policy for remote account servers.
 *
 * Account passwords / API tokens are sent on every sync request (Fever api_key,
 * GReader ClientLogin + Authorization header, Miniflux Basic auth). Those
 * requests must not travel in cleartext to a remote host, so the account form
 * only accepts HTTPS server URLs; plain HTTP is tolerated solely for loopback
 * development servers where the traffic never leaves the device.
 */
export function isSecureServerUrl(url: string): boolean {
  const lower: string = url.trim().toLowerCase();
  if (lower.startsWith('https://')) {
    return lower.length > 'https://'.length;
  }
  if (!lower.startsWith('http://')) {
    return false;
  }
  const rest: string = lower.substring('http://'.length);
  const slash: number = rest.indexOf('/');
  const authority: string = slash >= 0 ? rest.substring(0, slash) : rest;
  if (authority.length === 0) {
    return false;
  }
  let host: string = authority;
  if (host.startsWith('[')) {
    const close: number = host.indexOf(']');
    host = close > 0 ? host.substring(0, close + 1) : host;
    return host === '[::1]';
  }
  const colon: number = host.indexOf(':');
  if (colon >= 0) {
    host = host.substring(0, colon);
  }
  return host === 'localhost' || host === '127.0.0.1';
}

/**
 * Normalise a Google Reader / FreshRSS API address before saving it.
 *
 * Users paste any of: the FreshRSS site root (`https://rss.example.com`), a
 * subdirectory base (`https://example.com/freshrss`), the `/api` prefix, the
 * GReader endpoint (`/api/greader.php`), or — confusingly — the Fever endpoint
 * (`/api/fever.php`) that works with the Fever account type on the same
 * server. FreshRSS exposes the Google Reader API at `/api/greader.php/` on the
 * same host, so rewrite those known shapes to the canonical endpoint and
 * always keep the trailing slash the client appends paths to. Custom endpoint
 * paths ending in `.php` are kept verbatim.
 */
export function normalizeGReaderServerUrl(raw: string, freshRss: boolean): string {
  let url: string = raw.trim();
  if (url.length === 0) {
    return '';
  }
  let suffix: string = '';
  const q: number = url.indexOf('?');
  const h: number = url.indexOf('#');
  let cut: number = -1;
  if (q >= 0 && h >= 0) {
    cut = Math.min(q, h);
  } else {
    cut = Math.max(q, h);
  }
  if (cut >= 0) {
    suffix = url.substring(cut);
    url = url.substring(0, cut);
  }
  const scheme: number = url.indexOf('://');
  const keep: number = scheme >= 0 ? scheme + 3 : 0;
  while (url.length > keep && url.endsWith('/')) {
    url = url.substring(0, url.length - 1);
  }
  // Leave malformed inputs (missing scheme / empty host) untouched so
  // isSecureServerUrl() can reject them with the proper hint instead of
  // synthesising a URL that happens to look valid.
  if (scheme < 0 || url.length <= keep) {
    return url;
  }
  if (!freshRss) {
    return url.length > 0 ? url + '/' + suffix : '';
  }
  const lower: string = url.toLowerCase();
  if (lower.endsWith('/api/fever.php')) {
    url = url.substring(0, url.length - 'fever.php'.length) + 'greader.php';
  } else if (lower.endsWith('/api/greader.php')) {
    // Canonical endpoint already.
  } else if (lower.endsWith('/api')) {
    url += '/greader.php';
  } else {
    const pathStart: number = lower.indexOf('/', keep);
    const path: string = pathStart >= 0 ? url.substring(pathStart) : '';
    if (path.length === 0 || path.lastIndexOf('.') < 0) {
      url += '/api/greader.php';
    }
  }
  return url + '/' + suffix;
}

/** Human-readable reason for a rejected server URL, for the account form. */
export function serverUrlRejection(url: string): string {
  const lower: string = url.trim().toLowerCase();
  if (lower.startsWith('http://') && !isSecureServerUrl(lower)) {
    return t('error_url_https_required_hint');
  }
  return t('error_url_https_scheme_required');
}

/** Extract the lowercase host from an http(s) URL ('' when unparseable).
 *  Userinfo, port and fragments are stripped; IPv6 hosts keep their brackets. */
export function hostOfUrl(url: string): string {
  const lower: string = url.trim().toLowerCase();
  const scheme: number = lower.indexOf('://');
  if (scheme < 0) {
    return '';
  }
  let authority: string = lower.substring(scheme + 3);
  const slash: number = authority.indexOf('/');
  const query: number = authority.indexOf('?');
  const hash: number = authority.indexOf('#');
  let end: number = authority.length;
  if (slash >= 0 && slash < end) {
    end = slash;
  }
  if (query >= 0 && query < end) {
    end = query;
  }
  if (hash >= 0 && hash < end) {
    end = hash;
  }
  authority = authority.substring(0, end);
  const at: number = authority.lastIndexOf('@');
  if (at >= 0) {
    authority = authority.substring(at + 1);
  }
  if (authority.startsWith('[')) {
    const close: number = authority.indexOf(']');
    return close > 0 ? authority.substring(0, close + 1) : '';
  }
  const colon: number = authority.indexOf(':');
  let host: string = colon >= 0 ? authority.substring(0, colon) : authority;
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  return host;
}

function parseIpv4Part(part: string): number {
  if (/^0x[0-9a-f]+$/.test(part)) {
    return Number.parseInt(part.substring(2), 16);
  }
  if (/^0[0-7]+$/.test(part)) {
    // Leading-zero decimal notation is interpreted as octal by inet_aton;
    // 0177.0.0.1 is another spelling of 127.0.0.1.
    return Number.parseInt(part.substring(1), 8);
  }
  if (/^(0|[1-9]\d{0,2})$/.test(part)) {
    return Number.parseInt(part, 10);
  }
  return -1;
}

function isNumericLabel(label: string): boolean {
  return /^(0x[0-9a-f]+|\d+)$/.test(label);
}

function isPrivateIpv4(a: number, b: number): boolean {
  if (a === 0 || a === 10 || a === 127) {
    return true;
  }
  if (a === 100 && b >= 64 && b <= 127) {
    return true; // carrier-grade NAT 100.64.0.0/10
  }
  if (a === 169 && b === 254) {
    return true; // link-local
  }
  if (a === 172 && b >= 16 && b <= 31) {
    return true;
  }
  if (a === 192 && b === 168) {
    return true;
  }
  if (a === 192 && b === 0) {
    return true; // 192.0.0.0/24, 192.0.2.0/24
  }
  if (a === 198 && (b === 18 || b === 19)) {
    return true; // benchmarking range
  }
  if (a >= 224) {
    return true; // multicast + reserved/broadcast
  }
  return false;
}

function isPrivateIpv6(hostWithBrackets: string): boolean {
  let host: string = hostWithBrackets.substring(1, hostWithBrackets.length - 1);
  const zone: number = host.indexOf('%');
  if (zone >= 0) {
    host = host.substring(0, zone);
  }
  if (host.length === 0 || host === '::' || host === '::1') {
    return true;
  }
  // Reject any IPv4-mapped/compatible form (::ffff:127.0.0.1 etc.) — they are
  // almost exclusively used to smuggle a loopback/private IPv4 past checks.
  if (host.indexOf(':ffff:') >= 0 || host.startsWith('::ffff')) {
    return true;
  }
  const first: string = host.split(':')[0];
  const value: number = first.length === 0 ? 0 : Number.parseInt(first, 16);
  if (!Number.isFinite(value)) {
    return true;
  }
  if ((value & 0xfe00) === 0xfc00) {
    return true; // unique local fc00::/7
  }
  if ((value & 0xffc0) === 0xfe80) {
    return true; // link-local fe80::/10
  }
  if ((value & 0xff00) === 0xff00) {
    return true; // multicast
  }
  return false;
}

function isPublicHost(host: string): boolean {
  if (host.length === 0) {
    return false;
  }
  if (host.startsWith('[')) {
    return !isPrivateIpv6(host);
  }
  if (host === 'localhost' || host.endsWith('.localhost') || host.endsWith('.local')
    || host.endsWith('.internal') || host.endsWith('.home.arpa')) {
    return false;
  }
  const labels: string[] = host.split('.');
  let allNumeric: boolean = labels.length > 0;
  for (const label of labels) {
    if (!isNumericLabel(label)) {
      allNumeric = false;
      break;
    }
  }
  if (allNumeric) {
    // Numeric hosts must be a full dotted-quad; shorthand (127.1), decimal
    // integers (2130706433) and hex forms would otherwise bypass range checks.
    if (labels.length !== 4) {
      return false;
    }
    const octets: number[] = [];
    for (const label of labels) {
      const value: number = parseIpv4Part(label);
      if (value < 0 || value > 255) {
        return false;
      }
      octets.push(value);
    }
    return !isPrivateIpv4(octets[0], octets[1]);
  }
  // Single-label intranet names (http://router/) resolve on the local network.
  return labels.length >= 2;
}

/**
 * Safe-target check for URLs taken from untrusted feed content (article links
 * for full-text fetching, article images, feed icons): http(s) only and the
 * host must not be loopback, private, link-local, CGNAT or a single-label
 * intranet name. Redirects/DNS rebinding are not re-validated here.
 */
export function isSafeFetchUrl(url: string): boolean {
  const lower: string = url.trim().toLowerCase();
  if (!(lower.startsWith('http://') || lower.startsWith('https://'))) {
    return false;
  }
  return isPublicHost(hostOfUrl(lower));
}
