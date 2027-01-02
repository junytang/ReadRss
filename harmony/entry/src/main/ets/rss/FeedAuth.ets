import { util } from '@kit.ArkTS';
import { CredentialVault } from '../account/CredentialVault';
import { Feed } from '../model/Models';

/**
 * Per-feed HTTP authentication and custom request headers (local feeds).
 *
 * Sensitive values (Basic-auth password, custom header block which may carry
 * an Authorization token) are stored in the OS credential vault through
 * CredentialVault's named-secret API; the feed row only holds the vault
 * marker. Plaintext is read back only when a fetch is about to run or when
 * the edit dialog opens.
 */

const PASSWORD_ALIAS_PREFIX: string = 'readyou_feed_pw_';
const HEADERS_ALIAS_PREFIX: string = 'readyou_feed_hd_';
/** The vault caps a secret at ~1000 bytes; keep header blocks below that. */
export const MAX_CUSTOM_HEADERS_CHARS: number = 600;

/** Headers the fetch layer owns: user overrides would break conditional
 *  requests, size caps or the HTTP framing. */
const RESERVED_HEADERS: string[] = [
  'host', 'content-length', 'transfer-encoding', 'connection',
  'if-none-match', 'if-modified-since', 'accept-encoding',
];

export function isAllowedHeaderName(name: string): boolean {
  if (!/^[A-Za-z0-9!#$%&'*+.^_`|~-]+$/.test(name)) {
    return false;
  }
  return RESERVED_HEADERS.indexOf(name.toLowerCase()) < 0;
}

/** Parse a "Name: Value" per line block. Invalid or reserved lines are
 *  skipped so a malformed header can never break the whole request. */
export function parseCustomHeaders(text: string): Record<string, string> {
  const out: Record<string, string> = {};
  if (text.length === 0) {
    return out;
  }
  for (const raw of text.split(/\r?\n/)) {
    const line: string = raw.trim();
    if (line.length === 0 || line.startsWith('#')) {
      continue;
    }
    const colon: number = line.indexOf(':');
    if (colon <= 0) {
      continue;
    }
    const name: string = line.substring(0, colon).trim();
    const value: string = line.substring(colon + 1).trim();
    if (value.length === 0 || !isAllowedHeaderName(name)) {
      continue;
    }
    const keys: string[] = Object.keys(out);
    let duplicate: boolean = false;
    for (const key of keys) {
      if (key.toLowerCase() === name.toLowerCase()) {
        duplicate = true;
        break;
      }
    }
    if (duplicate || keys.length >= 24) {
      continue;
    }
    out[name] = value;
  }
  return out;
}

function base64Text(text: string): string {
  try {
    return new util.Base64Helper().encodeToStringSync(new util.TextEncoder().encodeInto(text));
  } catch (error) {
    return '';
  }
}

export function basicAuthValue(user: string, password: string): string {
  return `Basic ${base64Text(`${user}:${password}`)}`;
}

export interface FeedAuthInputs {
  password: string;
  headersText: string;
}

/** Persist the password / headers block (empty string clears the entry).
 *  Returns [passwordMarker, headersMarker] to store in the feed row. */
export function saveFeedSecrets(feedId: string, password: string, headersText: string): string[] {
  const passMarker: string = password.length > 0
    ? CredentialVault.putNamedSecret(`${PASSWORD_ALIAS_PREFIX}${feedId}`, password)
    : '';
  const headersMarker: string = headersText.length > 0
    ? CredentialVault.putNamedSecret(`${HEADERS_ALIAS_PREFIX}${feedId}`, headersText)
    : '';
  return [passMarker, headersMarker];
}

/** Read back the plaintext inputs for the edit dialog. */
export function loadFeedSecrets(feedId: string, feed: Feed): FeedAuthInputs {
  return {
    password: CredentialVault.getNamedSecret(`${PASSWORD_ALIAS_PREFIX}${feedId}`, feed.httpPass ?? ''),
    headersText: CredentialVault.getNamedSecret(`${HEADERS_ALIAS_PREFIX}${feedId}`, feed.customHeaders ?? ''),
  };
}

export function removeFeedSecrets(feedId: string): void {
  CredentialVault.removeNamedSecret(`${PASSWORD_ALIAS_PREFIX}${feedId}`);
  CredentialVault.removeNamedSecret(`${HEADERS_ALIAS_PREFIX}${feedId}`);
}

/** Request headers for one feed: the user's custom header block plus Basic
 *  auth derived from httpUser + the vault-held password (an explicit
 *  Authorization header wins over Basic auth). */
export function feedRequestHeaders(feed: Feed): Record<string, string> {
  const headers: Record<string, string> = {};
  const inputs: FeedAuthInputs = loadFeedSecrets(feed.id, feed);
  const parsed: Record<string, string> = parseCustomHeaders(inputs.headersText);
  let hasAuthorization: boolean = false;
  for (const name of Object.keys(parsed)) {
    headers[name] = parsed[name];
    if (name.toLowerCase() === 'authorization') {
      hasAuthorization = true;
    }
  }
  const user: string = feed.httpUser ?? '';
  if (user.length > 0 && inputs.password.length > 0 && !hasAuthorization) {
    headers['Authorization'] = basicAuthValue(user, inputs.password);
  }
  return headers;
}
