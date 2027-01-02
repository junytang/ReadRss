import { http } from '@kit.NetworkKit';

/**
 * Inoreader OAuth 2.0 support.
 *
 * Inoreader exposes the Google Reader API (`/reader/api/0/...`) but no longer
 * allows email/password ClientLogin for new integrations: every client must
 * register an OAuth application (Inoreader Pro/Team > Preferences > Developer
 * API) and authorise it through the standard authorization-code flow. The
 * access token is sent as `Authorization: Bearer <token>`; a long-lived
 * refresh token (kept in the credential vault) is exchanged for new access
 * tokens without user interaction.
 *
 * This module holds the pure URL/query helpers (unit-testable) and the three
 * network calls that live outside the GReader client: token exchange, token
 * refresh and user-info lookup. Endpoint layout and parameters follow the
 * official developer portal and RSS Guard's GReader/Inoreader implementation.
 */

export const INOREADER_BASE_URL: string = 'https://www.inoreader.com/';
export const INOREADER_AUTH_URL: string = 'https://www.inoreader.com/oauth2/auth';
export const INOREADER_TOKEN_URL: string = 'https://www.inoreader.com/oauth2/token';
export const INOREADER_USER_INFO_URL: string = 'https://www.inoreader.com/reader/api/0/user-info?output=json';
export const INOREADER_SCOPE: string = 'read write';
/** Inoreader requires an https redirect URI (http is only accepted for
 *  localhost). The value is never actually contacted: the in-app WebView
 *  intercepts the navigation and reads the code from the URL. */
export const INOREADER_DEFAULT_REDIRECT_URI: string = 'https://localhost/oauth2redirect';

const USER_AGENT: string = 'ReadYou-Harmony/0.1 (Inoreader)';
const FORM_CONTENT_TYPE: string = 'application/x-www-form-urlencoded';

export interface InoreaderTokens {
  accessToken: string;
  refreshToken: string;
  expiresIn: number;
  scope: string;
}

export interface InoreaderCallback {
  code: string;
  state: string;
  error: string;
  errorDescription: string;
}

interface TokenResponseDto {
  access_token?: string;
  refresh_token?: string;
  expires_in?: number;
  token_type?: string;
  scope?: string;
  error?: string;
  error_description?: string;
}

interface UserInfoDto {
  userEmail?: string;
  userName?: string;
  userId?: string;
}

/** Token-cache identity for an Inoreader account: the access token belongs to
 *  a (client app, user) pair, so accounts sharing the same email but using a
 *  different Inoreader application do not overwrite each other's cache. */
export function inoreaderTokenIdentity(clientId: string, username: string): string {
  return `inoreader:${clientId}:${username}`;
}

/** Inoreader accepts https redirect URIs; plain http only for localhost. */
export function isInoreaderRedirectUri(uri: string): boolean {
  const lower: string = uri.trim().toLowerCase();
  if (lower.startsWith('https://')) {
    return lower.length > 'https://'.length;
  }
  return lower.startsWith('http://localhost') || lower.startsWith('http://127.0.0.1');
}

/** Authorization page URL for the consent step. `prompt=consent` and
 *  `access_type=offline` mirror RSS Guard and make sure a refresh token is
 *  issued even when the user previously authorised the application. */
export function buildInoreaderAuthUrl(clientId: string, redirectUri: string, state: string): string {
  const parts: string[] = [
    `client_id=${encodeURIComponent(clientId)}`,
    `redirect_uri=${encodeURIComponent(redirectUri)}`,
    'response_type=code',
    `scope=${encodeURIComponent(INOREADER_SCOPE)}`,
    `state=${encodeURIComponent(state)}`,
    'prompt=consent',
    'access_type=offline',
  ];
  return `${INOREADER_AUTH_URL}?${parts.join('&')}`;
}

function stripQueryAndHash(url: string): string {
  let end: number = url.length;
  const q: number = url.indexOf('?');
  const h: number = url.indexOf('#');
  if (q >= 0 && q < end) {
    end = q;
  }
  if (h >= 0 && h < end) {
    end = h;
  }
  return url.substring(0, end);
}

function trimTrailingSlashes(url: string): string {
  let result: string = url;
  while (result.endsWith('/')) {
    result = result.substring(0, result.length - 1);
  }
  return result;
}

/** True when a navigation target is our OAuth redirect (scheme + host + port +
 *  path of the configured redirect URI), which carries `code` or `error`. */
export function isInoreaderCallbackUrl(url: string, redirectUri: string): boolean {
  const target: string = url.trim();
  const base: string = trimTrailingSlashes(stripQueryAndHash(redirectUri.trim()));
  if (target.length === 0 || base.length === 0) {
    return false;
  }
  if (target === base) {
    return true;
  }
  const next: string = target.charAt(base.length);
  return target.startsWith(base) && (next === '?' || next === '#' || next === '/' || next === '&');
}

function decodeFormValue(raw: string): string {
  const replaced: string = raw.replace(/\+/g, ' ');
  try {
    return decodeURIComponent(replaced);
  } catch (error) {
    return replaced;
  }
}

/** Extract OAuth parameters from the redirect URL. Empty fields mean the
 *  parameter was absent; callers check `error` then `code`. */
export function parseInoreaderCallback(url: string, redirectUri: string): InoreaderCallback {
  const result: InoreaderCallback = { code: '', state: '', error: '', errorDescription: '' };
  if (!isInoreaderCallbackUrl(url, redirectUri)) {
    return result;
  }
  const q: number = url.indexOf('?');
  const h: number = url.indexOf('#');
  let end: number = url.length;
  if (h >= 0 && h < end) {
    end = h;
  }
  if (q < 0 || q >= end) {
    return result;
  }
  const query: string = url.substring(q + 1, end);
  for (const pair of query.split('&')) {
    if (pair.length === 0) {
      continue;
    }
    const eq: number = pair.indexOf('=');
    const key: string = eq >= 0 ? pair.substring(0, eq) : pair;
    const value: string = eq >= 0 ? decodeFormValue(pair.substring(eq + 1)) : '';
    if (key === 'code' && result.code.length === 0) {
      result.code = value;
    } else if (key === 'state' && result.state.length === 0) {
      result.state = value;
    } else if (key === 'error' && result.error.length === 0) {
      result.error = value;
    } else if (key === 'error_description' && result.errorDescription.length === 0) {
      result.errorDescription = value;
    }
  }
  return result;
}

function short(text: string): string {
  const flat: string = text.replace(/\s+/g, ' ').trim();
  return flat.length > 180 ? flat.substring(0, 180) : flat;
}

/** Turn an OAuth error response into a concise message. The account form maps
 *  known codes (`invalid_grant`, `invalid_client`, ...) to localized hints. */
function describeTokenError(status: number, body: string): string {
  let code: string = '';
  let description: string = '';
  try {
    const dto: TokenResponseDto = JSON.parse(body) as TokenResponseDto;
    code = dto.error ?? '';
    description = dto.error_description ?? '';
  } catch (error) {
    // Non-JSON error page: fall through to raw text.
  }
  const detail: string = description.length > 0 ? `${code} (${description})` : code;
  if (detail.length > 0) {
    return short(`HTTP ${status}: ${detail}`);
  }
  return short(`HTTP ${status}: ${body}`);
}

async function tokenRequest(parts: string[]): Promise<InoreaderTokens> {
  const request: http.HttpRequest = http.createHttp();
  try {
    const response: http.HttpResponse = await request.request(INOREADER_TOKEN_URL, {
      method: http.RequestMethod.POST,
      header: {
        'User-Agent': USER_AGENT,
        'Content-Type': FORM_CONTENT_TYPE,
        'Accept': 'application/json',
      },
      body: parts.join('&'),
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 10000,
      readTimeout: 15000,
    });
    const text: string = String(response.result ?? '');
    if (response.responseCode < 200 || response.responseCode >= 300) {
      throw new Error(describeTokenError(response.responseCode, text));
    }
    let dto: TokenResponseDto;
    try {
      dto = JSON.parse(text) as TokenResponseDto;
    } catch (error) {
      throw new Error('Inoreader token response is not valid JSON');
    }
    const accessToken: string = dto.access_token ?? '';
    if (accessToken.length === 0) {
      throw new Error(short(`Inoreader token response has no access_token: ${text}`));
    }
    const expiresIn: number = typeof dto.expires_in === 'number' && dto.expires_in > 0
      ? dto.expires_in : 3600;
    return {
      accessToken: accessToken,
      refreshToken: dto.refresh_token ?? '',
      expiresIn: expiresIn,
      scope: dto.scope ?? '',
    };
  } finally {
    request.destroy();
  }
}

/** Exchange the authorization code for access + refresh tokens. */
export function exchangeInoreaderCode(
  clientId: string, clientSecret: string, redirectUri: string, code: string
): Promise<InoreaderTokens> {
  const parts: string[] = [
    `code=${encodeURIComponent(code)}`,
    `redirect_uri=${encodeURIComponent(redirectUri)}`,
    `client_id=${encodeURIComponent(clientId)}`,
    `client_secret=${encodeURIComponent(clientSecret)}`,
    'scope=',
    'grant_type=authorization_code',
  ];
  return tokenRequest(parts);
}

/** Refresh an access token with the stored refresh token. Inoreader may rotate
 *  the refresh token; a non-empty `refreshToken` in the result replaces it. */
export function refreshInoreaderAccessToken(
  clientId: string, clientSecret: string, refreshToken: string
): Promise<InoreaderTokens> {
  const parts: string[] = [
    `client_id=${encodeURIComponent(clientId)}`,
    `client_secret=${encodeURIComponent(clientSecret)}`,
    'grant_type=refresh_token',
    `refresh_token=${encodeURIComponent(refreshToken)}`,
  ];
  return tokenRequest(parts);
}

/** Read the authorised account's email (used as the account's display name
 *  and cache identity). Returns a fallback identity when the endpoint omits
 *  the address, and '' when the request fails (authorization itself stands). */
export async function fetchInoreaderUserEmail(accessToken: string): Promise<string> {
  const request: http.HttpRequest = http.createHttp();
  try {
    const response: http.HttpResponse = await request.request(INOREADER_USER_INFO_URL, {
      method: http.RequestMethod.GET,
      header: {
        'User-Agent': USER_AGENT,
        'Authorization': `Bearer ${accessToken}`,
        'Accept': 'application/json',
      },
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 10000,
      readTimeout: 10000,
    });
    if (response.responseCode < 200 || response.responseCode >= 300) {
      return '';
    }
    const dto: UserInfoDto = JSON.parse(String(response.result ?? '')) as UserInfoDto;
    return dto.userEmail ?? dto.userName ?? dto.userId ?? '';
  } catch (error) {
    return '';
  } finally {
    request.destroy();
  }
}
