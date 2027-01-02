import { http } from '@kit.NetworkKit';
import { Logger } from '../common/Logger';
import { gReaderTokenStore } from './GReaderTokenStore';
import { inoreaderTokenIdentity, refreshInoreaderAccessToken } from './InoreaderOAuth';

export interface GReaderCategory { id: string; label: string }
export interface GReaderSubscription {
  id: string;
  title: string;
  categories?: GReaderCategory[];
  url?: string;
  htmlUrl?: string;
  iconUrl?: string;
}
interface SubscriptionListDto { subscriptions?: GReaderSubscription[] }
interface ItemRef { id: string }
export interface ItemIdsDto { itemRefs?: ItemRef[]; continuation?: string }
export interface GReaderSummary { content?: string }
export interface GReaderOrigin { streamId?: string; htmlUrl?: string; title?: string }
export interface GReaderLink { href?: string }
export interface GReaderItem {
  id: string;
  /** Stream ids including read/starred tags, when the server provides them. */
  categories?: string[];
  published?: number;
  updated?: number;
  crawlTimeMsec?: string;
  title?: string;
  summary?: GReaderSummary;
  author?: string;
  origin?: GReaderOrigin;
  canonical?: GReaderLink[];
  alternate?: GReaderLink[];
}
interface ItemsContentsDto { items?: GReaderItem[]; updated?: number }
export interface ItemsContentsResult { items: GReaderItem[]; updated: number | undefined }
export interface GReaderUser { userId?: string; userName?: string; userEmail?: string }
export interface QuickAddDto { streamId?: string; streamName?: string; numResults?: number }

/** Explicit parameter bag. ArkTS forbids untyped object literals / Record literals. */
export interface ApiParams {
  output?: string;
  Email?: string;
  Passwd?: string;
  client?: string;
  accountType?: string;
  service?: string;
  Auth?: string;
  auth?: string;
  s?: string;
  xt?: string;
  it?: string;
  ot?: string;
  n?: string;
  c?: string;
  quickadd?: string;
  ac?: string;
  a?: string;
  r?: string;
  t?: string;
  dest?: string;
}

interface RequestHeaders {
  'User-Agent': string;
  'Authorization'?: string;
  'Content-Type'?: string;
}

const NO_PARAMS: ApiParams = {};
const USER_AGENT: string = 'ReadYou-Harmony/0.1 (GReader)';
const FORM_CONTENT_TYPE: string = 'application/x-www-form-urlencoded';

function isUnauthorized(error: Error): boolean {
  const message: string = error.message ?? '';
  // rawRequest emits the exact 'Unauthorized' sentinel on HTTP 401; matching
  // any text containing "401" would clear tokens on arbitrary server errors.
  return message === 'Unauthorized' || message.startsWith('HTTP 401');
}

/** Two attempts with 1s/2s backoff. Only a 401 invalidates the cached token;
 *  429/5xx/timeouts keep it, otherwise a throttled server triggers a wave of
 *  ClientLogin requests from the parallel sync workers. */
async function withRetry<T>(
  action: () => Promise<T>, onUnauthorized: () => Promise<void>
): Promise<T> {
  let delay: number = 1000;
  for (let attempt = 0; attempt < 2; attempt++) {
    try {
      return await action();
    } catch (error) {
      if (attempt === 1) {
        throw error as Error;
      }
      if (isUnauthorized(error as Error)) {
        await onUnauthorized();
      }
      await new Promise<void>((resolve: () => void) => setTimeout(resolve, delay));
      delay = Math.min(delay * 2, 5000);
    }
  }
  throw new Error('unreachable');
}

/** OAuth 2.0 configuration for Inoreader (the only GReader-compatible service
 *  here that does not accept ClientLogin). `refreshToken` is the long-lived
 *  secret stored in the account's credential vault; `onRefreshToken` lets the
 *  owner persist a rotated refresh token. */
export interface GReaderOAuthOptions {
  clientId: string;
  clientSecret: string;
  refreshToken: string;
  onRefreshToken?: (refreshToken: string) => void;
}

/** HTTP client for the Google Reader API (also used by FreshRSS and Inoreader).
 *  Mirrors GoogleReaderAPI.kt. In ClientLogin mode the login tokens are persisted via
 *  gReaderTokenStore; Inoreader OAuth mode sends `Authorization: Bearer` and
 *  refreshes its short-lived access token with the vault-held refresh token. */
export class GoogleReaderApi {
  private serverUrl: string;
  private username: string;
  private password: string;
  private loginToken: string = '';
  private actionToken: string = '';
  private tokensLoaded: boolean = false;
  private lastErrorMessage: string = '';
  private oauth: GReaderOAuthOptions | undefined = undefined;
  private accessToken: string = '';
  private accessTokenExpiresAt: number = 0;
  private oauthRefreshInFlight: Promise<void> | undefined = undefined;

  /** Last credential-check failure (for the account form's error hint). */
  lastError(): string {
    return this.lastErrorMessage;
  }

  constructor(
    serverUrl: string, username: string, password: string, oauth?: GReaderOAuthOptions
  ) {
    this.serverUrl = serverUrl;
    this.username = username;
    this.password = password;
    this.oauth = oauth;
  }

  /** Cache key for persisted tokens: OAuth tokens are scoped to the user's own
   *  Inoreader application as well as the account, so two accounts on the same
   *  email with different client ids never share an access token. */
  private tokenKey(): string {
    if (this.oauth) {
      return inoreaderTokenIdentity(this.oauth.clientId, this.username);
    }
    return this.username;
  }

  private authorization(): string {
    if (this.oauth) {
      return `Bearer ${this.accessToken}`;
    }
    return `GoogleLogin auth=${this.loginToken}`;
  }

  /** Google Reader requires a write token (`T=`) on mutating calls; Inoreader's
   *  OAuth API accepts plain Bearer POSTs and documents no T parameter. */
  private includeActionToken(): boolean {
    return this.oauth === undefined;
  }

  /** True when this client authenticates with an Inoreader OAuth token. */
  usesOAuth(): boolean {
    return this.oauth !== undefined;
  }

  /** Load persisted tokens once, on first auth check. */
  private async loadTokens(): Promise<void> {
    if (this.tokensLoaded) {
      return;
    }
    const cached = await gReaderTokenStore.load(this.serverUrl, this.tokenKey());
    // Set only after the await: setting it first lets concurrent callers see
    // true while the first load is still in flight and skip it entirely.
    this.tokensLoaded = true;
    if (cached) {
      this.loginToken = cached.loginToken;
      this.actionToken = cached.actionToken;
    }
  }

  // ------------------------------- auth -----------------------------------

  private reauthInFlight?: Promise<void>;

  /** All parallel workers share one ClientLogin while a token is being renewed. */
  private async reAuthenticate(): Promise<void> {
    if (this.reauthInFlight !== undefined) {
      return this.reauthInFlight;
    }
    this.reauthInFlight = this.doReAuthenticate();
    try {
      await this.reauthInFlight;
    } finally {
      this.reauthInFlight = undefined;
    }
  }

  private async doReAuthenticate(): Promise<void> {
    const url: string = `${this.serverUrl}accounts/ClientLogin`;
    const form: ApiParams = {
      output: 'json',
      Email: this.username,
      Passwd: this.password,
      client: 'ReadYou',
      accountType: 'HOSTED_OR_GOOGLE',
      service: 'reader',
    };
    let text: string = '';
    try {
      text = await this.rawRequest(
        url, http.RequestMethod.POST, this.formBody(form, false), FORM_CONTENT_TYPE
      );
    } catch (error) {
      Logger.error(`ClientLogin failed for ${this.serverUrl}: ${(error as Error).message}`);
      throw error as Error;
    }
    let token: string = '';
    try {
      const json: ApiParams = JSON.parse(text) as ApiParams;
      token = json.Auth ?? json.auth ?? '';
    } catch (error) {
      for (const line of text.split('\n')) {
        if (line.startsWith('Auth=')) {
          token = line.substring(5).trim();
          break;
        }
      }
    }
    if (token.length === 0) {
      throw new Error('Unable to obtain ClientLogin token');
    }
    this.loginToken = token;
    // The action token is optional. Android deliberately ignores failures from
    // this endpoint (GoogleReaderAPI.kt:144-150) and still sends T= empty;
    // FreshRSS greader.php can reject it. Treating it as fatal made otherwise
    // valid credentials fail on refresh with "Invalid credentials".
    let actionToken: string = '';
    try {
      const tokenText: string = await this.rawRequest(
        `${this.serverUrl}reader/api/0/token`, http.RequestMethod.GET, '', '',
        `GoogleLogin auth=${this.loginToken}`
      );
      actionToken = tokenText.trim();
    } catch (error) {
      Logger.warn(`Action token unavailable, continuing with empty T: ${(error as Error).message}`);
      // rawRequest clears auth on 401; the ClientLogin token itself is still
      // valid, so restore it for the real API requests.
      this.loginToken = token;
    }
    this.actionToken = actionToken;
    await gReaderTokenStore.save(this.serverUrl, this.tokenKey(), this.loginToken, this.actionToken);
  }

  private async ensureAuth(): Promise<void> {
    if (this.oauth) {
      await this.ensureOAuth();
      return;
    }
    await this.loadTokens();
    if (this.loginToken.length === 0) {
      await this.reAuthenticate();
    }
  }

  /** OAuth access tokens live ~1 hour. Reuse this instance's token, then the
   *  shared persisted cache (so every per-method API instance in one sync does
   *  not refresh), and only then call the token endpoint. */
  private async ensureOAuth(): Promise<void> {
    if (this.accessToken.length > 0 && Date.now() < this.accessTokenExpiresAt - 30000) {
      return;
    }
    const cached = await gReaderTokenStore.load(this.serverUrl, this.tokenKey());
    if (cached && cached.loginToken.length > 0 && cached.expiresAt - 30000 > Date.now()) {
      this.accessToken = cached.loginToken;
      this.accessTokenExpiresAt = cached.expiresAt;
      return;
    }
    await this.refreshOAuth();
  }

  private async refreshOAuth(): Promise<void> {
    if (this.oauthRefreshInFlight !== undefined) {
      return this.oauthRefreshInFlight;
    }
    this.oauthRefreshInFlight = this.doRefreshOAuth();
    try {
      await this.oauthRefreshInFlight;
    } finally {
      this.oauthRefreshInFlight = undefined;
    }
  }

  private async doRefreshOAuth(): Promise<void> {
    const oauth: GReaderOAuthOptions | undefined = this.oauth;
    if (oauth === undefined) {
      throw new Error('OAuth is not configured');
    }
    if (oauth.clientId.length === 0 || oauth.refreshToken.length === 0) {
      throw new Error('Inoreader authorization is missing; authorize the account again');
    }
    const tokens = await refreshInoreaderAccessToken(
      oauth.clientId, oauth.clientSecret, oauth.refreshToken
    );
    const lifetimeMs: number = Math.max(60, tokens.expiresIn) * 1000;
    this.accessToken = tokens.accessToken;
    this.accessTokenExpiresAt = Date.now() + lifetimeMs;
    if (tokens.refreshToken.length > 0 && tokens.refreshToken !== oauth.refreshToken) {
      oauth.refreshToken = tokens.refreshToken;
      if (oauth.onRefreshToken) {
        oauth.onRefreshToken(tokens.refreshToken);
      }
    }
    // Persist with the real lifetime so another API instance hits the cache
    // instead of burning another token-endpoint request (Inoreader quotas).
    await gReaderTokenStore.save(
      this.serverUrl, this.tokenKey(), this.accessToken, '', Math.max(60000, lifetimeMs - 60000)
    );
  }

  private async clearAuth(): Promise<void> {
    if (this.oauth) {
      // Drop only the short-lived access token; the refresh token lives in the
      // credential vault and must survive so the next ensureAuth can refresh.
      this.accessToken = '';
      this.accessTokenExpiresAt = 0;
      await gReaderTokenStore.clear(this.serverUrl, this.tokenKey());
      return;
    }
    this.loginToken = '';
    this.actionToken = '';
    await gReaderTokenStore.clear(this.serverUrl, this.tokenKey());
  }

  /** True when a persisted login token has been loaded. */
  hasAuth(): boolean {
    if (this.oauth) {
      return this.accessToken.length > 0;
    }
    return this.loginToken.length > 0;
  }

  /** Like Android's GoogleReaderAPI.validCredentials(): always perform a real
   *  authentication. Trusting a cached token here made adding an account appear
   *  to succeed with a stale/wrong token, but the first real request (refresh)
   *  then failed with "Invalid credentials". For Inoreader this forces a token
   *  refresh and a user-info call, so a revoked/expired authorization or a
   *  wrong client id/secret is reported before the account is kept. */
  async validCredentials(): Promise<boolean> {
    try {
      if (this.oauth) {
        await this.refreshOAuth();
        const user = await this.getUserInfo();
        if ((user.userEmail ?? '').length === 0 && (user.userName ?? '').length === 0) {
          throw new Error('Inoreader user-info returned no user');
        }
        this.lastErrorMessage = '';
        return true;
      }
      await this.reAuthenticate();
      this.lastErrorMessage = '';
      return true;
    } catch (error) {
      this.lastErrorMessage = (error as Error).message;
      Logger.error(`validCredentials failed for ${this.serverUrl}: ${this.lastErrorMessage}`);
      return false;
    }
  }

  /** Sync uses the cached token when present and re-authenticates on 401 via
   *  withRetry, matching Android's refreshCredentialsIfNeeded(). */
  async ensureAuthIfNeeded(): Promise<void> {
    await this.ensureAuth();
  }

  // ---------------------------- HTTP plumbing -----------------------------

  private async rawRequest(
    url: string,
    method: http.RequestMethod,
    body: string,
    contentType: string,
    authorization?: string,
    readTimeoutMs: number = 10000
  ): Promise<string> {
    const request: http.HttpRequest = http.createHttp();
    // ArkTS forbids indexed access on fields, so build the header object explicitly.
    let header: RequestHeaders = { 'User-Agent': USER_AGENT };
    if (authorization && contentType.length > 0) {
      header = { 'User-Agent': USER_AGENT, 'Authorization': authorization, 'Content-Type': contentType };
    } else if (authorization) {
      header = { 'User-Agent': USER_AGENT, 'Authorization': authorization };
    } else if (contentType.length > 0) {
      header = { 'User-Agent': USER_AGENT, 'Content-Type': contentType };
    }
    const options: http.HttpRequestOptions = {
      method: method,
      header: header,
      expectDataType: http.HttpDataType.STRING,
      connectTimeout: 10000,
      readTimeout: readTimeoutMs,
    };
    if (body.length > 0) {
      options.body = body;
    }
    try {
      const response: http.HttpResponse = await request.request(url, options);
      if (response.responseCode === 401) {
        await this.clearAuth();
        throw new Error('Unauthorized');
      }
      if (response.responseCode < 200 || response.responseCode >= 300) {
        // Keep the detail short: an HTML 404/502 page can be tens of KB and
        // this message reaches logs and the account form's error text.
        const detail: string = String(response.result ?? '').replace(/\s+/g, ' ').trim();
        throw new Error(`HTTP ${response.responseCode}: ${detail.substring(0, 180)}`);
      }
      return response.result as string;
    } catch (error) {
      // request() is @throws; rethrow so callers can distinguish HTTP/auth
      // failures from transport errors.
      throw error as Error;
    } finally {
      request.destroy();
    }
  }

  private addParam(parts: string[], key: string, value: string | undefined): void {
    if (value !== undefined && value.length > 0) {
      parts.push(`${key}=${encodeURIComponent(value)}`);
    }
  }

  private queryString(params: ApiParams): string {
    const parts: string[] = ['output=json'];
    this.addParam(parts, 's', params.s);
    this.addParam(parts, 'xt', params.xt);
    this.addParam(parts, 'it', params.it);
    this.addParam(parts, 'ot', params.ot);
    this.addParam(parts, 'n', params.n);
    this.addParam(parts, 'c', params.c);
    this.addParam(parts, 'quickadd', params.quickadd);
    return parts.join('&');
  }

  private formBody(params: ApiParams, withToken: boolean): string {
    const parts: string[] = [];
    this.addParam(parts, 'output', params.output);
    this.addParam(parts, 'Email', params.Email);
    this.addParam(parts, 'Passwd', params.Passwd);
    this.addParam(parts, 'client', params.client);
    this.addParam(parts, 'accountType', params.accountType);
    this.addParam(parts, 'service', params.service);
    this.addParam(parts, 'ac', params.ac);
    this.addParam(parts, 's', params.s);
    this.addParam(parts, 'a', params.a);
    this.addParam(parts, 'r', params.r);
    this.addParam(parts, 't', params.t);
    this.addParam(parts, 'dest', params.dest);
    if (withToken) {
      parts.push(`T=${encodeURIComponent(this.actionToken)}`);
    }
    return parts.join('&');
  }

  private async get<T>(endpoint: string, params: ApiParams): Promise<T> {
    return withRetry<T>(async (): Promise<T> => {
      await this.ensureAuth();
      const url: string = `${this.serverUrl}${endpoint}?${this.queryString(params)}`;
      const text: string = await this.rawRequest(
        url, http.RequestMethod.GET, '', '', this.authorization()
      );
      return JSON.parse(text) as T;
    }, async () => this.clearAuth());
  }

  /** Query-string form of subscription/tag mutation fields. Inoreader's API
   *  documents these as URL query parameters even for POST (and RSS Guard sends
   *  them there); the body carries them too so FreshRSS keeps working. */
  private mutationQuery(form: ApiParams): string {
    const parts: string[] = [];
    this.addParam(parts, 'ac', form.ac);
    this.addParam(parts, 's', form.s);
    this.addParam(parts, 'a', form.a);
    this.addParam(parts, 'r', form.r);
    this.addParam(parts, 't', form.t);
    this.addParam(parts, 'dest', form.dest);
    return parts.join('&');
  }

  private async post(endpoint: string, form: ApiParams): Promise<string> {
    return withRetry<string>(async (): Promise<string> => {
      await this.ensureAuth();
      let url: string = `${this.serverUrl}${endpoint}?output=json`;
      if (this.oauth) {
        const query: string = this.mutationQuery(form);
        if (query.length > 0) {
          url += `&${query}`;
        }
      }
      return this.rawRequest(
        url, http.RequestMethod.POST, this.formBody(form, this.includeActionToken()), FORM_CONTENT_TYPE,
        this.authorization()
      );
    }, async () => this.clearAuth());
  }

  // ------------------------------ endpoints -------------------------------

  getUserInfo(): Promise<GReaderUser> {
    return this.get<GReaderUser>('reader/api/0/user-info', NO_PARAMS);
  }

  async getSubscriptionList(): Promise<GReaderSubscription[]> {
    const body: SubscriptionListDto = await this.get<SubscriptionListDto>(
      'reader/api/0/subscription/list', NO_PARAMS
    );
    return body.subscriptions ?? [];
  }

  getItemIds(params: ApiParams): Promise<ItemIdsDto> {
    return this.get<ItemIdsDto>('reader/api/0/stream/items/ids', params);
  }

  async getItemsContents(ids: string[]): Promise<ItemsContentsResult> {
    // No inner withRetry: a large batch that fails is retried by the caller's
    // adaptive split (fetchItemsContentsResilient), which halves the batch.
    // An inner retry stacked on top multiplied requests on a size-limited
    // server (2 x (1+2+4+8) per original batch). A 401 still clears auth via
    // the surrounding sync flow.
    await this.ensureAuth();
    const bodyParts: string[] = ids.map((id: string) => `i=${encodeURIComponent(id)}`);
    if (this.includeActionToken()) {
      bodyParts.push(`T=${encodeURIComponent(this.actionToken)}`);
    }
    // Inoreader needs an explicit large `n`: without it a batch could be
    // capped at the default 20 items and silently drop the rest (RSS Guard
    // sends n=200000 for the same reason). Other servers ignore the param.
    const contentsEndpoint: string = this.oauth
      ? 'reader/api/0/stream/items/contents?output=json&n=200000'
      : 'reader/api/0/stream/items/contents?output=json';
    const url: string = `${this.serverUrl}${contentsEndpoint}`;
    // A full batch (fetchBatchSize, default 100) of article bodies can be
    // several MB; allow a longer read window than the 10s default.
    const text: string = await this.rawRequest(
      url, http.RequestMethod.POST, bodyParts.join('&'), FORM_CONTENT_TYPE,
      this.authorization(), 30000
    );
    let dto: ItemsContentsDto;
    try {
      dto = JSON.parse(text) as ItemsContentsDto;
    } catch (error) {
      Logger.error(`GReader contents JSON parse failed, response: ${text.substring(0, 300)}`);
      throw error as Error;
    }
    return { items: dto.items ?? [], updated: dto.updated };
  }

  /** Android sends quickadd in BOTH the query string and the POST form. */
  async quickAdd(url: string): Promise<QuickAddDto> {
    return withRetry<QuickAddDto>(async (): Promise<QuickAddDto> => {
      await this.ensureAuth();
      const endpoint: string = 'reader/api/0/subscription/quickadd';
      const query: string = `quickadd=${encodeURIComponent(url)}&output=json`;
      const parts: string[] = [`quickadd=${encodeURIComponent(url)}`];
      if (this.includeActionToken()) {
        parts.push(`T=${encodeURIComponent(this.actionToken)}`);
      }
      const text: string = await this.rawRequest(
        `${this.serverUrl}${endpoint}?${query}`, http.RequestMethod.POST,
        parts.join('&'), FORM_CONTENT_TYPE, this.authorization()
      );
      return JSON.parse(text) as QuickAddDto;
    }, async () => this.clearAuth());
  }

  subscriptionEdit(
    action: string,
    feedStreamId: string,
    categoryStreamId: string,
    originStreamId: string,
    title: string
  ): Promise<string> {
    const form: ApiParams = { ac: action, s: feedStreamId };
    if (categoryStreamId.length > 0) {
      form.a = categoryStreamId;
    }
    if (originStreamId.length > 0) {
      form.r = originStreamId;
    }
    if (title.length > 0) {
      form.t = title;
    }
    return this.post('reader/api/0/subscription/edit', form);
  }

  editTag(ids: string[], mark?: string, unmark?: string): Promise<string> {
    const parts: string[] = ids.map((id: string) => `i=${encodeURIComponent(id)}`);
    if (mark) {
      parts.push(`a=${encodeURIComponent(mark)}`);
    }
    if (unmark) {
      parts.push(`r=${encodeURIComponent(unmark)}`);
    }
    return this.postForm('reader/api/0/edit-tag', parts);
  }

  private async postForm(endpoint: string, parts: string[]): Promise<string> {
    await this.ensureAuth();
    if (this.includeActionToken()) {
      parts.push(`T=${encodeURIComponent(this.actionToken)}`);
    }
    return this.rawRequest(
      `${this.serverUrl}${endpoint}?output=json`, http.RequestMethod.POST,
      parts.join('&'), FORM_CONTENT_TYPE, this.authorization()
    );
  }

  markAllAsRead(streamId: string, since?: number): Promise<string> {
    const parts: string[] = [`s=${encodeURIComponent(streamId)}`];
    if (since !== undefined) {
      parts.push(`ts=${since}`);
    }
    return this.postForm('reader/api/0/mark-all-as-read', parts);
  }

  /**
   * Import an OPML document server-side (FreshRSS / Google Reader compatible
   * servers expose POST reader/api/0/subscription/import with the OPML XML as
   * the raw request body; the action token travels in the query string).
   * Inoreader has no such API endpoint, so OAuth mode fails fast with a clear
   * message instead of sending a request that would 404.
   */
  async importOpml(opmlXml: string): Promise<void> {
    if (this.oauth) {
      throw new Error('Inoreader does not support OPML import through its API');
    }
    await withRetry<void>(async (): Promise<void> => {
      await this.ensureAuth();
      const url: string = `${this.serverUrl}reader/api/0/subscription/import?output=json` +
        `&T=${encodeURIComponent(this.actionToken)}`;
      await this.rawRequest(
        url, http.RequestMethod.POST, opmlXml, 'application/xml', this.authorization(), 30000
      );
    }, async () => this.clearAuth());
  }

  renameTag(oldStreamId: string, newStreamId: string): Promise<string> {
    const form: ApiParams = { s: oldStreamId, dest: newStreamId };
    return this.post('reader/api/0/rename-tag', form);
  }

  disableTag(streamId: string): Promise<string> {
    const form: ApiParams = { s: streamId };
    return this.post('reader/api/0/disable-tag', form);
  }
}
