import { HdsNavDestination } from '@kit.UIDesignKit';
import { webview } from '@kit.ArkWeb';
import { common } from '@kit.AbilityKit';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { navDestinationTitleBar } from '../common/NavTitleBar';
import { HeaderTitleRow } from './HeaderTitleRow';
import {
  Account,
  AccountType,
  EMPTY_SECURITY_KEY,
  RemoteCredentials,
  accountTypeName,
  defaultAccountFields,
  dbId,
} from '../account/AccountModels';
import { accountRepository } from '../account/AccountRepository';
import { database } from '../data/Database';
import { settingsStore } from '../data/SettingsStore';
import { isSafeFetchUrl } from '../common/NetworkPolicy';
import { rssRepository } from '../rss/RssRepository';
import { syncServiceFor } from '../rss/SyncServiceFactory';
import { bumpTick } from '../common/AppTicks';
import { goBack } from '../common/NavigationService';
import { Logger } from '../common/Logger';
import { t } from '../common/I18n';
import { uiFontSize, uiFont, themePrimaryColor, themeBackgroundColor, themeSurfaceColor, themeTextColor, themeSecondaryColor, themeOnPrimaryColor, themeDividerColor } from '../common/UiKit';
import { DANGER_COLOR } from '../common/ThemePalette';
import { ToastUtil } from '../common/ToastUtil';
import { MinifluxSyncService } from '../rss/MinifluxSyncService';
import { GoogleReaderSyncService } from '../rss/GoogleReaderSyncService';
import { OpmlDocument, OpmlFeedEntry, parseOpml } from '../rss/OpmlImport';
import { normalizeFeedUrl } from '../rss/SubscribeSupport';
import {
  INOREADER_BASE_URL,
  INOREADER_DEFAULT_REDIRECT_URI,
  buildInoreaderAuthUrl,
  exchangeInoreaderCode,
  fetchInoreaderUserEmail,
  isInoreaderCallbackUrl,
  isInoreaderRedirectUri,
  parseInoreaderCallback,
} from '../rss/InoreaderOAuth';
import { isSecureServerUrl, normalizeGReaderServerUrl, serverUrlRejection } from '../common/NetworkPolicy';
import { FeedSyncState, setFeedSyncState } from '../rss/FeedSyncStatus';
import { scheduleAccount } from '../rss/BackgroundSyncScheduler';
import { backgroundIntervalMinutes } from '../rss/BackgroundScheduleRules';
import { CenterMenuView, CenterMenuItem } from './CenterMenuView';
import { accountTypeIcon } from '../common/AccountTypeArtwork';
import { Feed, FeedGroup } from '../model/Models';

/** Reject pathological OPML picks: the document is decoded into ONE string and
 *  parsed synchronously, so a huge .xml (the picker allows .xml too) would OOM
 *  or freeze the UI. Real-world OPML files are far below this. */
const MAX_OPML_BYTES: number = 10 * 1024 * 1024;

interface IntervalChoice {
  minutes: number;
}

interface RetentionChoice {
  ms: number;
  labelKey: string;
}

interface OpmlImportOutcome {
  imported: number;
  failed: number;
}

/** Android's interval list, but HarmonyOS delay tasks are throttled: anything
 *  below ~2h still runs at ≈2h (the hint explains this). 0 = manual only. */
const INTERVALS: IntervalChoice[] = [
  { minutes: 0 },
  { minutes: 120 },
  { minutes: 240 },
  { minutes: 480 },
  { minutes: 720 },
  { minutes: 1440 },
];

const MENU_ACCOUNT_TYPE: string = 'type';
const MENU_INTERVAL: string = 'interval';
const MENU_RETENTION: string = 'retention';

const RETENTIONS: RetentionChoice[] = [
  { ms: 0, labelKey: 'account_retention_forever' },
  { ms: 86400000, labelKey: 'account_retention_1d' },
  { ms: 172800000, labelKey: 'account_retention_2d' },
  { ms: 259200000, labelKey: 'account_retention_3d' },
  { ms: 604800000, labelKey: 'account_retention_1w' },
  { ms: 1209600000, labelKey: 'account_retention_2w' },
  { ms: 2592000000, labelKey: 'account_retention_1m' },
];

const TYPES: AccountType[] = [
  AccountType.LOCAL,
  AccountType.FEVER,
  AccountType.MINIFLUX,
  AccountType.FRESH_RSS,
  AccountType.GOOGLE_READER,
  AccountType.INOREADER,
];

/** Add/edit account form with credential validation. */
@Component
export struct AccountEditorView {
  @StorageProp('fontScale') uiFontScale: number = 1;
  // Scale fixed UI font sizes with the system font size setting.
  private fs(size: number): number { return uiFontSize(size, this.uiFontScale); }

  @Prop accountId: string = '';
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('topInset') topInset: number = 0;
  @State type: AccountType = AccountType.GOOGLE_READER;
  @State name: string = '';
  @State serverUrl: string = '';
  @State username: string = '';
  @State password: string = '';
  @State clientCertificateAlias: string = '';
  // Inoreader OAuth 2.0: the user registers their own application at
  // Inoreader (Preferences > Developer API) and authorises it once here.
  @State oauthClientId: string = '';
  @State oauthClientSecret: string = '';
  @State oauthRedirectUri: string = INOREADER_DEFAULT_REDIRECT_URI;
  @State oauthRefreshToken: string = '';
  @State authVisible: boolean = false;
  @State authUrl: string = '';
  @State authState: string = '';
  @State authManualUrl: string = '';
  @State authError: string = '';
  @State authBusy: boolean = false;
  @State errorMessage: string = '';
  @State isSaving: boolean = false;
  // OPML import (local accounts only): parsed entries staged until save.
  @State importFeeds: OpmlFeedEntry[] = [];
  @State importGroups: string[] = [];
  @State importFileName: string = '';
  @State importRaw: string = '';
  @State isPickingOpml: boolean = false;
  // Per-account sync settings (Android parity). Defaults match add()/DB.
  @State syncInterval: number = 0;
  @State syncOnStart: boolean = false;
  @State syncOnlyOnWiFi: boolean = false;
  @State syncOnlyWhenCharging: boolean = false;
  @State keepArchived: number = 604800000;
  @State openMenu: string = '';
  private authController: webview.WebviewController = new webview.WebviewController();

  private isNew(): boolean {
    return this.accountId.length === 0;
  }

  private textColor(): string {
    return themeTextColor(this.themeIndex, this.darkMode);
  }

  private secondaryColor(): string {
    return themeSecondaryColor(this.themeIndex, this.darkMode);
  }

  private surfaceColor(): string {
    return themeSurfaceColor(this.themeIndex, this.darkMode);
  }

  private primaryColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  private bgColor(): string {
    return themeBackgroundColor(this.themeIndex, this.darkMode);
  }

  aboutToAppear(): void {
    if (!this.isNew()) {
      this.load();
    }
  }

  private async load(): Promise<void> {
    const account: Account | undefined = await database.getAccount(this.accountId);
    if (!account) {
      this.errorMessage = t('account_not_found');
      return;
    }
    this.type = account.type;
    this.name = account.name;
    // Old rows may still hold Android's sub-2h values; show the interval the
    // system will actually use instead of a chip that no longer exists.
    this.syncInterval = backgroundIntervalMinutes(account.syncInterval);
    this.syncOnStart = account.syncOnStart;
    this.syncOnlyOnWiFi = account.syncOnlyOnWiFi;
    this.syncOnlyWhenCharging = account.syncOnlyWhenCharging;
    this.keepArchived = account.keepArchived;
    if (account.type !== AccountType.LOCAL) {
      const credentials: RemoteCredentials = accountRepository.credentials(account);
      this.serverUrl = credentials.serverUrl;
      this.username = credentials.username;
      this.password = credentials.password;
      this.clientCertificateAlias = credentials.clientCertificateAlias;
      this.oauthClientId = credentials.oauthClientId ?? '';
      this.oauthClientSecret = credentials.oauthClientSecret ?? '';
      this.oauthRefreshToken = credentials.oauthRefreshToken ?? '';
      this.oauthRedirectUri = (credentials.oauthRedirectUri ?? '').length > 0
        ? (credentials.oauthRedirectUri ?? '') : INOREADER_DEFAULT_REDIRECT_URI;
    }
  }


  /** Stage all feeds from a picked OPML file; the account is created on save. */
  private async pickOpmlFile(): Promise<void> {
    if (this.isPickingOpml) {
      return;
    }
    this.isPickingOpml = true;
    try {
      const context = this.getUIContext().getHostContext() as common.Context;
      const options: picker.DocumentSelectOptions = {
        fileSuffixFilters: ['.opml', '.xml'],
        maxSelectNumber: 1,
      };
      const uris: string[] = await new picker.DocumentViewPicker(context).select(options);
      if (uris.length === 0) {
        return;
      }
      const file = fs.openSync(uris[0], fs.OpenMode.READ_ONLY);
      let raw: string = '';
      try {
        const size: number = fs.statSync(file.fd).size;
        if (size > MAX_OPML_BYTES) {
          this.errorMessage = t('account_opml_too_large');
          return;
        }
        const buffer: ArrayBuffer = new ArrayBuffer(size);
        fs.readSync(file.fd, buffer, {});
        raw = new util.TextDecoder('utf-8').decodeToString(new Uint8Array(buffer));
      } finally {
        fs.closeSync(file);
      }
      const doc: OpmlDocument = parseOpml(raw);
      if (doc.feeds.length === 0) {
        this.errorMessage = t('account_opml_no_feeds');
        return;
      }
      this.importFeeds = doc.feeds;
      this.importGroups = doc.groups;
      this.importRaw = raw;
      const decoded: string = decodeURIComponent(uris[0]);
      const slash: number = decoded.lastIndexOf('/');
      this.importFileName = slash >= 0 ? decoded.substring(slash + 1) : decoded;
      this.errorMessage = '';
    } catch (error) {
      this.errorMessage = t('account_opml_read_failed', (error as Error).message);
    } finally {
      this.isPickingOpml = false;
    }
  }

  /** Server-side OPML import is available for the GReader-compatible
   *  protocols (FreshRSS / GReader), Miniflux and Inoreader (refused with a
   *  clear hint there: its API has no OPML endpoint). */
  private supportsRemoteOpml(): boolean {
    return this.type === AccountType.GOOGLE_READER || this.type === AccountType.FRESH_RSS
      || this.type === AccountType.INOREADER || this.type === AccountType.MINIFLUX;
  }

  /** Upload the staged OPML document to the server account. Failures are
   *  reported with a toast and counted as failed entries; the account itself
   *  is not rolled back for an import problem. */
  private async importRemoteOpml(account: Account): Promise<OpmlImportOutcome> {
    const total: number = this.importFeeds.length;
    if (total === 0 || this.importRaw.length === 0) {
      return { imported: 0, failed: 0 };
    }
    if (this.type === AccountType.INOREADER) {
      ToastUtil.show(this.getUIContext(), t('account_opml_inoreader_unsupported'));
      return { imported: 0, failed: total };
    }
    const service = syncServiceFor(account);
    if (service.importOpml === undefined) {
      ToastUtil.show(this.getUIContext(),
        t('account_opml_remote_failed', t('account_opml_remote_unsupported')));
      return { imported: 0, failed: total };
    }
    try {
      await service.importOpml(account, this.importRaw);
      return { imported: total, failed: 0 };
    } catch (error) {
      ToastUtil.show(this.getUIContext(),
        t('account_opml_remote_failed', (error as Error).message));
      return { imported: 0, failed: total };
    }
  }

  /** Create the imported groups (if any) and feed rows for a fresh local
   *  account. Article bodies are fetched by the initial syncAll(). */
  private async importOpmlFeeds(account: Account): Promise<OpmlImportOutcome> {
    const groupIds: Map<string, string> = new Map<string, string>();
    const groups: FeedGroup[] = [];
    const now: number = Date.now();
    for (let g: number = 0; g < this.importGroups.length; g++) {
      const name: string = this.importGroups[g];
      const group: FeedGroup = {
        id: dbId(account.id, `opml-group-${now.toString()}-${g.toString()}`),
        name: name,
        sortOrder: now + g,
      };
      groups.push(group);
      groupIds.set(name, group.id);
    }
    let failed: number = 0;
    // Build every row first, then write groups + feeds in ONE DB transaction
    // (the old loop paid a transaction per source and per group, so large OPML
    // files took minutes with no progress).
    const candidates: Feed[] = [];
    for (let i: number = 0; i < this.importFeeds.length; i++) {
      const entry: OpmlFeedEntry = this.importFeeds[i];
      try {
        const url: string = normalizeFeedUrl(entry.url);
        // Same fetch policy as a manual subscribe: OPML is untrusted input, so
        // private/local targets are skipped unless the user allowed them.
        if (!/^https?:\/\//i.test(url)
          || (!settingsStore.get().allowPrivateFeedHosts && !isSafeFetchUrl(url))) {
          failed += 1;
          continue;
        }
        candidates.push({
          id: dbId(account.id, `${now.toString()}-${i.toString()}`),
          title: entry.title.length > 0 ? entry.title : url,
          url: url,
          groupId: entry.group.length > 0 ? (groupIds.get(entry.group) ?? '') : '',
          iconUrl: '',
          sortOrder: now + i,
          unreadCount: 0,
          starredCount: 0,
        });
      } catch (error) {
        failed += 1;
        Logger.error(`OPML feed import failed for ${entry.url}: ${(error as Error).message}`);
      }
    }
    const insertedFeeds: Feed[] = await database.importOpmlRows(groups, candidates, account.id);
    // Show the imported sources immediately as "loading" in the drawer: they
    // have no unread count yet, so the unread filter would otherwise hide them
    // until the first articles land (the drawer kept looking empty right after
    // an OPML import). Only the rows that were actually inserted: a skipped
    // (already-subscribed) candidate has no DB row, and a Loading mark nobody
    // ever settles would leak in the state map.
    for (const feed of insertedFeeds) {
      setFeedSyncState(feed.id, FeedSyncState.Loading);
    }
    const imported: number = insertedFeeds.length;
    if (imported > 0) {
      // Publish the new rows before the initial sync starts. Use the lightweight
      // feed-refresh tick, NOT accountSwitchTick: add() already bumped that, and
      // a second onAccountSwitched runs concurrently with the first (the full
      // switch also re-reads accounts/selection for no reason). feedDataTick
      // re-reads feeds, picks up groups it has not seen yet, and re-projects the
      // drawer.
      bumpTick('feedDataTick');
    }
    return { imported: imported, failed: failed };
  }

  private credentials(): RemoteCredentials {
    if (this.type === AccountType.INOREADER) {
      return {
        serverUrl: INOREADER_BASE_URL,
        username: this.username.trim(),
        password: '',
        clientCertificateAlias: '',
        oauthClientId: this.oauthClientId.trim(),
        oauthClientSecret: this.oauthClientSecret.trim(),
        oauthRefreshToken: this.oauthRefreshToken,
        oauthRedirectUri: this.oauthRedirectUri.trim(),
      };
    }
    let url: string = this.serverUrl.trim();
    if (this.type === AccountType.GOOGLE_READER) {
      url = normalizeGReaderServerUrl(url, false);
    } else if (this.type === AccountType.FRESH_RSS) {
      url = normalizeGReaderServerUrl(url, true);
    }
    return {
      serverUrl: url,
      username: this.username,
      password: this.password,
      clientCertificateAlias: this.clientCertificateAlias,
    };
  }

  /** Verification failure text. FreshRSS used to show the API-password hint
   *  for every failure (including 400/404/503/network errors), which sent
   *  users chasing the wrong setting. */
  private verifyFailureMessage(detail: string): string {
    if (this.type === AccountType.INOREADER) {
      const lower: string = detail.toLowerCase();
      if (lower.indexOf('invalid_grant') >= 0 || lower.indexOf('unauthorized') >= 0
        || lower.indexOf('401') >= 0 || lower.indexOf('authorization is missing') >= 0) {
        return t('inoreader_verify_reauthorize');
      }
      if (lower.indexOf('invalid_client') >= 0) {
        return t('inoreader_verify_invalid_client');
      }
      if (lower.indexOf('redirect_uri') >= 0) {
        return t('inoreader_verify_redirect_mismatch');
      }
      if (detail.length > 0) {
        return t('inoreader_verify_failed_detail', detail.length > 160 ? detail.substring(0, 160) : detail);
      }
      return t('account_verify_failed');
    }
    if (this.type === AccountType.FRESH_RSS) {
      const lower: string = detail.toLowerCase();
      if (lower.indexOf('503') >= 0) {
        return t('account_verify_freshrss_api_disabled');
      }
      if (lower.indexOf('404') >= 0 || lower.indexOf('405') >= 0) {
        return t('account_verify_freshrss_not_found');
      }
      if (lower.indexOf('400') >= 0 || lower.indexOf('bad request') >= 0) {
        return t('account_verify_freshrss_bad_request');
      }
      if (detail.length > 0 && lower.indexOf('401') < 0 && detail !== 'Unauthorized') {
        const shortDetail: string = detail.length > 160 ? detail.substring(0, 160) : detail;
        return t('account_verify_freshrss_failed_detail', shortDetail);
      }
      return t('account_verify_freshrss_failed');
    }
    if (this.type === AccountType.MINIFLUX) {
      return detail.length > 0
        ? t('account_verify_miniflux_failed_detail', detail)
        : t('account_verify_miniflux_failed');
    }
    return t('account_verify_failed');
  }

  /** Start the OAuth authorization-code flow in the in-app WebView. */
  private beginInoreaderAuth(): void {
    const clientId: string = this.oauthClientId.trim();
    const redirectUri: string = this.oauthRedirectUri.trim();
    if (clientId.length === 0 || this.oauthClientSecret.trim().length === 0
      || redirectUri.length === 0) {
      this.errorMessage = t('inoreader_required_fields');
      return;
    }
    if (!isInoreaderRedirectUri(redirectUri)) {
      this.errorMessage = t('inoreader_redirect_uri_invalid');
      return;
    }
    this.errorMessage = '';
    this.authError = '';
    this.authManualUrl = '';
    this.authState = util.generateRandomUUID(false).replace(/-/g, '');
    this.authController = new webview.WebviewController();
    this.authUrl = buildInoreaderAuthUrl(clientId, redirectUri, this.authState);
    this.authVisible = true;
  }

  private closeInoreaderAuth(): void {
    this.authVisible = false;
    this.authUrl = '';
    this.authError = '';
    this.authBusy = false;
  }

  /** Open the consent page in the system browser for cases where the embedded
   *  view cannot complete sign-in (e.g. a social login provider refusing to
   *  run inside a WebView). The user then pastes the redirect URL back. */
  private openInoreaderAuthInBrowser(): void {
    if (this.authUrl.length === 0) {
      return;
    }
    try {
      const hostContext = this.getUIContext().getHostContext();
      if (hostContext) {
        const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
        context.startAbility({ action: 'ohos.want.action.viewData', uri: this.authUrl });
      }
    } catch (error) {
      this.authError = t('inoreader_auth_failed', (error as Error).message);
    }
  }

  /** Finish authorization: validate state, exchange the code for tokens and
   *  remember the refresh token plus the account's Inoreader email. */
  private async completeInoreaderAuth(rawUrl: string): Promise<void> {
    if (this.authBusy) {
      return;
    }
    const redirectUri: string = this.oauthRedirectUri.trim();
    if (!isInoreaderCallbackUrl(rawUrl, redirectUri)) {
      this.authError = t('inoreader_auth_no_code');
      return;
    }
    const callback = parseInoreaderCallback(rawUrl, redirectUri);
    if (callback.error.length > 0) {
      this.authError = callback.errorDescription.length > 0
        ? t('inoreader_auth_error', callback.errorDescription)
        : t('inoreader_auth_error', callback.error);
      return;
    }
    if (this.authState.length > 0 && callback.state.length > 0 && callback.state !== this.authState) {
      this.authError = t('inoreader_auth_state_mismatch');
      return;
    }
    if (callback.code.length === 0) {
      this.authError = t('inoreader_auth_no_code');
      return;
    }
    this.authBusy = true;
    this.authError = '';
    try {
      const tokens = await exchangeInoreaderCode(
        this.oauthClientId.trim(), this.oauthClientSecret.trim(), redirectUri, callback.code
      );
      if (tokens.refreshToken.length === 0) {
        throw new Error('OAuth response contained no refresh token');
      }
      const email: string = await fetchInoreaderUserEmail(tokens.accessToken);
      this.oauthRefreshToken = tokens.refreshToken;
      if (email.length > 0) {
        this.username = email;
      } else if (this.username.trim().length === 0) {
        this.username = 'Inoreader';
      }
      this.authVisible = false;
      this.authUrl = '';
      this.authState = '';
      this.authManualUrl = '';
      ToastUtil.show(this.getUIContext(), t('inoreader_auth_success'));
    } catch (error) {
      this.authError = t('inoreader_auth_failed', (error as Error).message);
    } finally {
      this.authBusy = false;
    }
  }

  private async save(): Promise<void> {
    if (this.isSaving) {
      return;
    }
    const credentials: RemoteCredentials = this.credentials();
    if (this.type === AccountType.INOREADER) {
      if (this.oauthClientId.trim().length === 0 || this.oauthClientSecret.trim().length === 0
        || this.oauthRedirectUri.trim().length === 0) {
        this.errorMessage = t('inoreader_required_fields');
        return;
      }
      if (!isInoreaderRedirectUri(this.oauthRedirectUri.trim())) {
        this.errorMessage = t('inoreader_redirect_uri_invalid');
        return;
      }
      if (this.oauthRefreshToken.length === 0 || this.username.trim().length === 0) {
        this.errorMessage = t('inoreader_need_authorize');
        return;
      }
    } else if (this.type !== AccountType.LOCAL) {
      const needsPassword: boolean = this.type !== AccountType.MINIFLUX;
      if (credentials.serverUrl.length === 0 || credentials.username.length === 0
        || (needsPassword && credentials.password.length === 0)) {
        this.errorMessage = this.type === AccountType.MINIFLUX
          ? t('account_required_token')
          : t('account_required_fields');
        return;
      }
      // Credentials are sent with every request: refuse cleartext HTTP to a
      // remote host before anything is persisted or validated.
      if (!isSecureServerUrl(credentials.serverUrl)) {
        this.errorMessage = serverUrlRejection(credentials.serverUrl);
        return;
      }
    }
    this.isSaving = true;
    this.errorMessage = '';
    // Fall back to the username when the optional display name is left blank.
    const resolvedName: string = this.name.trim().length > 0
      ? this.name.trim()
      : (this.type === AccountType.LOCAL ? t('account_type_local') : credentials.username);
    let importOutcome: OpmlImportOutcome = { imported: 0, failed: 0 };
    try {
      if (this.isNew()) {
        // Android inserts first, then validates, then rolls back on failure.
        const previousActive: string = settingsStore.get().activeAccountId;
        const added: Account = await accountRepository.add(this.type, resolvedName, credentials);
        this.applySyncSettingsTo(added);
        await accountRepository.update(added);
        try {
          // Import BEFORE validation so a failed import is rolled back with the
          // account: this call used to sit outside this try, leaving a created
          // (and active) account behind on a DB error, so retrying "保存"
          // silently created a second account.
          if (this.type === AccountType.LOCAL && this.importFeeds.length > 0) {
            importOutcome = await this.importOpmlFeeds(added);
          }
          const service = syncServiceFor(added);
          const valid: boolean = await service.validCredentials(added);
          if (!valid) {
            const detail: string = service instanceof MinifluxSyncService
              ? (service as MinifluxSyncService).lastError()
              : (service instanceof GoogleReaderSyncService
                ? (service as GoogleReaderSyncService).lastError() : '');
            throw new Error(this.verifyFailureMessage(detail));
          }
          // Validated remote account with a picked OPML file: upload the
          // document to the server (FreshRSS / GReader / Miniflux).
          if (this.type !== AccountType.LOCAL && this.importFeeds.length > 0) {
            importOutcome = await this.importRemoteOpml(added);
          }
          // Account is valid and persisted: register its background schedule.
          scheduleAccount(added);
          // Android's doSyncOneTime() only enqueues background work and returns immediately.
          // Do not block the save flow on a potentially long first sync.
          rssRepository.syncAll().catch((error: Error) => {
            Logger.error(`Account initial sync failed: ${error.message}`);
          });
        } catch (error) {
          await accountRepository.remove(added.id);
          await settingsStore.setActiveAccountId(previousActive);
          throw error as Error;
        }
      } else {
        const account: Account | undefined = await database.getAccount(this.accountId);
        if (!account) {
          throw new Error(t('account_not_found'));
        }
        // Snapshot for rollback: Android only clears authorization on edit, but
        // a changed server URL / credentials must be validated before we keep
        // them, otherwise the account silently breaks on the next refresh.
        const previous: Account = {
          id: account.id, name: account.name, type: account.type,
          securityKey: account.securityKey, updateAt: account.updateAt,
          lastArticleId: account.lastArticleId, syncInterval: account.syncInterval,
          syncOnStart: account.syncOnStart, syncOnlyOnWiFi: account.syncOnlyOnWiFi,
          syncOnlyWhenCharging: account.syncOnlyWhenCharging,
          keepArchived: account.keepArchived, syncBlockList: account.syncBlockList,
        };
        // Only re-validate against the server when connection settings actually
        // changed. Editing just the sync/retention settings must save instantly
        // and work offline instead of hitting the server again.
        const previousType: AccountType = account.type;
        const previousCredentials: RemoteCredentials | undefined = previousType === AccountType.LOCAL
          ? undefined : accountRepository.credentials(account);
        const oauthChanged: boolean = this.type === AccountType.INOREADER
          && (this.oauthClientId.trim() !== (previousCredentials?.oauthClientId ?? '')
            || this.oauthClientSecret.trim() !== (previousCredentials?.oauthClientSecret ?? '')
            || this.oauthRefreshToken !== (previousCredentials?.oauthRefreshToken ?? '')
            || this.oauthRedirectUri.trim() !== (previousCredentials?.oauthRedirectUri ?? ''));
        const credentialsChanged: boolean = this.type !== previousType || oauthChanged
          || (this.type !== AccountType.LOCAL && previousCredentials !== undefined
            && (this.serverUrl !== previousCredentials.serverUrl
              || this.username !== previousCredentials.username
              || this.password !== previousCredentials.password
              || this.clientCertificateAlias !== previousCredentials.clientCertificateAlias));
        account.type = this.type;
        account.name = resolvedName;
        this.applySyncSettingsTo(account);
        if (this.type === AccountType.LOCAL) {
          account.securityKey = EMPTY_SECURITY_KEY;
        }
        await accountRepository.update(
          account,
          this.type === AccountType.LOCAL ? undefined : (credentialsChanged ? credentials : undefined)
        );
        if (this.type !== AccountType.LOCAL && credentialsChanged) {
          const service = syncServiceFor(account);
          const valid: boolean = await service.validCredentials(account);
          if (!valid) {
            // Restore the previous row AND its credentials through the normal
            // update path: update() re-encrypts credentials and manages the
            // vault, so a failed validation cannot leave the new (invalid)
            // secret as the stored one.
            await accountRepository.update(
              previous,
              previousType === AccountType.LOCAL ? undefined : previousCredentials
            );
            const detail: string = service instanceof MinifluxSyncService
              ? (service as MinifluxSyncService).lastError()
              : (service instanceof GoogleReaderSyncService
                ? (service as GoogleReaderSyncService).lastError() : '');
            throw new Error(this.verifyFailureMessage(detail));
          }
          service.clearAuthorization();
        }
        scheduleAccount(account);
        // Editing an existing remote account: an OPML picked on this screen
        // is imported right away and followed by a sync to pull the feeds.
        if (this.type !== AccountType.LOCAL && this.importFeeds.length > 0) {
          importOutcome = await this.importRemoteOpml(account);
          if (importOutcome.imported > 0) {
            rssRepository.syncAll().catch((error: Error) => {
              Logger.error(`Account sync after OPML import failed: ${error.message}`);
            });
          }
        }
      }
      if (!this.isNew()) {
        // add() already publishes accountSwitchTick via setActiveAccountId().
        bumpTick('accountSwitchTick');
      }
      const savedMessage: string = importOutcome.imported > 0
        ? (importOutcome.failed > 0
          ? t('account_saved_imported_failed', importOutcome.imported, importOutcome.failed)
          : t('account_saved_imported', importOutcome.imported))
        : t('account_saved');
      ToastUtil.show(this.getUIContext(), savedMessage);
      goBack();
    } catch (error) {
      this.errorMessage = (error as Error).message;
    } finally {
      this.isSaving = false;
    }
  }

  /** Section header above a grouped settings card (same style as Settings). */
  @Builder
  sectionTitle(text: string): void {
    Text(text).fontFamily(this.appFont()).fontSize(this.fs(14)).fontColor(this.secondaryColor())
      .width('100%').textAlign(TextAlign.Start).padding({ bottom: 8 })
      .margin({ top: 24 })
  }

  /** Thin divider between items inside a grouped card. */
  @Builder
  cardDivider(): void {
    Row() {
      Row()
        .width('100%')
        .height(1)
        .backgroundColor(themeDividerColor(this.themeIndex, this.darkMode))
    }
    .width('100%')
    .padding({ left: 16 })
  }

  /** Copy the edited sync settings onto the account before it is persisted. */
  private applySyncSettingsTo(account: Account): void {
    account.syncInterval = this.syncInterval;
    account.syncOnStart = this.syncOnStart;
    account.syncOnlyOnWiFi = this.syncOnlyOnWiFi;
    account.syncOnlyWhenCharging = this.syncOnlyWhenCharging;
    account.keepArchived = this.keepArchived;
  }

  private typeLabel(): string {
    if (this.type === AccountType.LOCAL) {
      return t('account_type_local');
    }
    return accountTypeName(this.type);
  }

  private intervalChoiceLabel(minutes: number): string {
    if (minutes <= 0) {
      return t('account_interval_manual');
    }
    if (minutes % 60 === 0) {
      return t('account_interval_hours', Math.round(minutes / 60));
    }
    return t('account_interval_minutes', minutes);
  }

  private intervalLabel(): string {
    return this.intervalChoiceLabel(this.syncInterval);
  }

  private retentionLabel(): string {
    for (const choice of RETENTIONS) {
      if (choice.ms === this.keepArchived) {
        return t(choice.labelKey);
      }
    }
    return this.keepArchived <= 0
      ? t('account_retention_forever')
      : t('account_retention_days', Math.round(this.keepArchived / 86400000));
  }

  private openMenuItems(): CenterMenuItem[] {
    const items: CenterMenuItem[] = [];
    if (this.openMenu === MENU_ACCOUNT_TYPE) {
      for (const type of TYPES) {
        items.push(new CenterMenuItem(
          type === AccountType.LOCAL ? t('account_type_local') : accountTypeName(type),
          accountTypeIcon(type), this.primaryColor(),
          () => { this.type = type; }));
      }
    } else if (this.openMenu === MENU_INTERVAL) {
      for (const choice of INTERVALS) {
        items.push(new CenterMenuItem(this.intervalChoiceLabel(choice.minutes), undefined, undefined,
          () => { this.syncInterval = choice.minutes; }));
      }
    } else if (this.openMenu === MENU_RETENTION) {
      for (const choice of RETENTIONS) {
        items.push(new CenterMenuItem(t(choice.labelKey), undefined, undefined,
          () => { this.keepArchived = choice.ms; }));
      }
    }
    return items;
  }

  private setMenuVisible(menu: string): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.openMenu = menu;
    });
  }

  @Builder
  overlayCover(): void {
    if (this.authVisible) {
      this.authPanel()
    } else {
      this.menuCover()
    }
  }

  /** Full-screen OAuth panel: embedded Inoreader consent page plus a manual
   *  fallback (open in browser, paste the redirect URL) for WebView-hostile
   *  sign-in flows. */
  @Builder
  authPanel(): void {
    Column() {
      Row() {
        Text(t('inoreader_auth_title')).fontFamily(this.appFont())
          .fontSize(this.fs(17)).fontColor(this.textColor()).layoutWeight(1)
        Text(t('common_cancel')).fontFamily(this.appFont())
          .fontSize(this.fs(15)).fontColor(this.primaryColor())
          .padding({ left: 12, right: 4, top: 10, bottom: 10 })
          .accessibilityText(t('common_close'))
          .onClick((): void => { this.closeInoreaderAuth(); })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)
      .padding({ left: 16, right: 12, top: 8, bottom: 6 })

      if (this.authUrl.length > 0) {
        Web({ src: this.authUrl, controller: this.authController })
          .javaScriptAccess(true)
          .domStorageAccess(true)
          .fileAccess(false)
          .mixedMode(MixedMode.None)
          .width('100%')
          .layoutWeight(1)
          .onLoadIntercept((event) => {
            const target: string = event ? event.data.getRequestUrl() : '';
            if (isInoreaderCallbackUrl(target, this.oauthRedirectUri.trim())) {
              this.completeInoreaderAuth(target);
              return true;
            }
            return false;
          })
      }

      Column() {
        if (this.authBusy) {
          Text(t('inoreader_auth_exchanging')).fontFamily(this.appFont())
            .fontSize(this.fs(13)).fontColor(this.secondaryColor())
            .width('100%').margin({ bottom: 6 })
        }
        if (this.authError.length > 0) {
          Text(this.authError).fontFamily(this.appFont())
            .fontSize(this.fs(13)).fontColor(DANGER_COLOR)
            .width('100%').margin({ bottom: 6 })
        }
        Text(t('inoreader_auth_manual_hint')).fontFamily(this.appFont())
          .fontSize(this.fs(12)).fontColor(this.secondaryColor())
          .width('100%')
        Row() {
          TextInput({ text: this.authManualUrl, placeholder: t('inoreader_auth_callback_placeholder') })
            .layoutWeight(1).height(40)
            .fontSize(this.fs(13)).fontFamily(this.appFont())
            .backgroundColor(Color.Transparent)
            .fontColor(this.textColor()).placeholderColor(this.secondaryColor())
            .caretColor(this.primaryColor())
            .onChange((value: string): void => { this.authManualUrl = value; })
          Button(t('inoreader_auth_complete'))
            .fontFamily(this.appFont()).fontSize(this.fs(13))
            .height(36).margin({ left: 8 })
            .backgroundColor(this.primaryColor())
            .fontColor(themeOnPrimaryColor(this.darkMode))
            .enabled(!this.authBusy)
            .onClick((): void => { this.completeInoreaderAuth(this.authManualUrl.trim()); })
        }
        .width('100%').margin({ top: 8 })
        Button(t('inoreader_auth_open_browser'))
          .fontFamily(this.appFont()).fontSize(this.fs(13))
          .height(34).margin({ top: 10 })
          .backgroundColor(this.surfaceColor())
          .fontColor(this.primaryColor())
          .onClick((): void => { this.openInoreaderAuthInBrowser(); })
      }
      .width('100%')
      .padding({ left: 16, right: 16, top: 12, bottom: 16 })
      .backgroundColor(this.surfaceColor())
    }
    .width('100%')
    .height('100%')
    .padding({ top: this.topInset })
    .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
  }

  @Builder
  menuCover(): void {
    if (this.openMenu.length > 0) {
      CenterMenuView({
        items: this.openMenuItems(),
        alignStart: this.openMenu === MENU_ACCOUNT_TYPE,
        compactWidth: this.openMenu === MENU_ACCOUNT_TYPE,
        dialogWidth: this.openMenu === MENU_ACCOUNT_TYPE ? '80%' : '50%',
        onDismiss: (): void => { this.setMenuVisible(''); },
      })
        .width('100%')
        .height('100%')
    }
  }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
  }

  /** Pushed-page header hosted by HdsNavDestination.titleBar so its buttons
   *  get the system 沉浸光感 material (unavailable in the content area). */
  @Builder
  navTitleContent(): void {
    HeaderTitleRow({
      leadingIcon: $r('app.media.ic_back'),
      headerTitle: this.isNew() ? t('account_editor_title_add') : t('account_editor_title_edit'),
      padTop: 14,
      padBottom: 4,
      showActions: false,
      onLeadingClick: (): void => { goBack(); },
    })
  }

  /** 10vp strip below the title row: grows the system 56vp slot to the same
   *  66vp as the root article list bar, so bar heights match across pages. */
  @Builder
  navTitleBottomSpacer(): void {
    Column()
      .width('100%')
      .height(10)
      // The bottom strip sits outside the title bar's background plate; paint
      // it with the page background or a white 10vp block sweeps in with the
      // destination transition.
      .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
  }

  build() {
    HdsNavDestination() {
      Column() {

        Scroll() {
          Column() {
            this.sectionTitle(t('account_section_account'))
            Column() {
              Row() {
                Text(t('account_field_type')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  .layoutWeight(1)
                Row() {
                  Text(this.typeLabel()).fontFamily(this.appFont())
                    .fontSize(this.fs(15)).fontColor(this.secondaryColor())
                  Image($r('sys.media.ohos_ic_public_arrow_right'))
                    .width(18).height(18).fillColor(this.secondaryColor()).margin({ left: 4 })
                }
                .alignItems(VerticalAlign.Center)
                .onClick(() => { this.setMenuVisible(MENU_ACCOUNT_TYPE); })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              Row() {
                Text(t('account_field_name')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  .layoutWeight(1).maxLines(2)
                TextInput({ text: this.name, placeholder: t('common_optional') })
                  .layoutWeight(1.4)
                  .height(44)
                  .textAlign(TextAlign.End)
                  .fontSize(this.fs(15)).fontFamily(this.appFont())
                  .backgroundColor(Color.Transparent)
                  .fontColor(this.textColor())
                  .placeholderColor(this.secondaryColor())
                  .caretColor(this.primaryColor())
                  .onChange((value: string): void => { this.name = value; })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 8, bottom: 8 })

              if ((this.type === AccountType.LOCAL && this.isNew()) || this.supportsRemoteOpml()) {
                this.cardDivider()
                Row() {
                  Column() {
                    Text(t('account_import_opml')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                    Text(this.importFeeds.length > 0
                      ? t('account_import_summary', this.importFileName,
                        this.importFeeds.length, this.importGroups.length)
                      : (this.type === AccountType.LOCAL
                        ? t('account_import_opml_desc') : t('account_import_opml_desc_remote')))
                      .fontFamily(this.appFont()).fontSize(this.fs(13))
                      .fontColor(this.secondaryColor()).margin({ top: 3 })
                      .maxLines(3)
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  Button(this.isPickingOpml ? t('account_import_reading')
                      : (this.importFeeds.length > 0 ? t('account_import_reselect') : t('account_import_select')))
                    .fontFamily(this.appFont()).fontSize(this.fs(13))
                    .height(32)
                    .backgroundColor(themeSurfaceColor(this.themeIndex, this.darkMode))
                    .fontColor(this.primaryColor())
                    .enabled(!this.isPickingOpml)
                    .onClick(() => this.pickOpmlFile())
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              }
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            if (this.type === AccountType.INOREADER) {
              this.sectionTitle(t('account_section_inoreader'))
              Column() {
                Row() {
                  Text(t('inoreader_client_id')).fontFamily(this.appFont()).fontSize(this.fs(15))
                    .fontColor(this.textColor()).layoutWeight(1).maxLines(2)
                  TextInput({ text: this.oauthClientId })
                    .layoutWeight(1.4).height(44).textAlign(TextAlign.End)
                    .fontSize(this.fs(15)).fontFamily(this.appFont())
                    .backgroundColor(Color.Transparent)
                    .fontColor(this.textColor()).placeholderColor(this.secondaryColor())
                    .caretColor(this.primaryColor())
                    .onChange((value: string): void => { this.oauthClientId = value; })
                }
                .width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 })

                this.cardDivider()
                Row() {
                  Text(t('inoreader_client_secret')).fontFamily(this.appFont()).fontSize(this.fs(15))
                    .fontColor(this.textColor()).layoutWeight(1).maxLines(2)
                  TextInput({ text: this.oauthClientSecret })
                    .layoutWeight(1.4).height(44).textAlign(TextAlign.End)
                    .type(InputType.Password)
                    .fontSize(this.fs(15)).fontFamily(this.appFont())
                    .backgroundColor(Color.Transparent)
                    .fontColor(this.textColor()).placeholderColor(this.secondaryColor())
                    .caretColor(this.primaryColor())
                    .onChange((value: string): void => { this.oauthClientSecret = value; })
                }
                .width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 })

                this.cardDivider()
                Row() {
                  Text(t('inoreader_redirect_uri')).fontFamily(this.appFont()).fontSize(this.fs(15))
                    .fontColor(this.textColor()).layoutWeight(1).maxLines(2)
                  TextInput({
                    text: this.oauthRedirectUri,
                    placeholder: INOREADER_DEFAULT_REDIRECT_URI,
                  })
                    .layoutWeight(1.6).height(44).textAlign(TextAlign.End)
                    .fontSize(this.fs(15)).fontFamily(this.appFont())
                    .backgroundColor(Color.Transparent)
                    .fontColor(this.textColor()).placeholderColor(this.secondaryColor())
                    .caretColor(this.primaryColor())
                    .onChange((value: string): void => { this.oauthRedirectUri = value; })
                }
                .width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 })

                this.cardDivider()
                Row() {
                  Column() {
                    Text(this.oauthRefreshToken.length > 0
                      ? t('inoreader_status_authorized', this.username)
                      : t('inoreader_status_not_authorized'))
                      .fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                    Text(t('inoreader_setup_hint'))
                      .fontFamily(this.appFont()).fontSize(this.fs(13))
                      .fontColor(this.secondaryColor()).margin({ top: 3 })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)
                  Button(this.oauthRefreshToken.length > 0 ? t('inoreader_reauth') : t('inoreader_authorize'))
                    .fontFamily(this.appFont()).fontSize(this.fs(13))
                    .height(34)
                    .backgroundColor(this.primaryColor())
                    .fontColor(themeOnPrimaryColor(this.darkMode))
                    .enabled(!this.authBusy)
                    .onClick((): void => { this.beginInoreaderAuth(); })
                }
                .width('100%')
                .alignItems(VerticalAlign.Center)
                .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              }
              .width('100%')
              .backgroundColor(this.surfaceColor())
              .borderRadius(10)
            }

            if (this.type !== AccountType.LOCAL && this.type !== AccountType.INOREADER) {
              this.sectionTitle(t('account_section_server'))
              Column() {
                Row() {
                  Text(t('account_field_server_url')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                    .layoutWeight(1).maxLines(2)
                  TextInput({
                    text: this.serverUrl,
                    placeholder: this.type === AccountType.FEVER
                      ? 'https://demo.freshrss.org/api/fever.php'
                      : (this.type === AccountType.MINIFLUX
                        ? 'https://miniflux.example.org/v1'
                        : 'https://demo.freshrss.org/api/greader.php'),
                  })
                    .layoutWeight(1.6).height(44).textAlign(TextAlign.End)
                    .fontSize(this.fs(15)).fontFamily(this.appFont())
                    .backgroundColor(Color.Transparent)
                    .fontColor(this.textColor()).placeholderColor(this.secondaryColor())
                    .caretColor(this.primaryColor())
                    .onChange((value: string): void => { this.serverUrl = value; })
                }
                .width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 })

                this.cardDivider()
                Row() {
                  Text(this.type === AccountType.MINIFLUX ? t('account_field_username_api_key') : t('account_field_username'))
                    .fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                    .layoutWeight(1).maxLines(2)
                  TextInput({ text: this.username })
                    .layoutWeight(1.4).height(44).textAlign(TextAlign.End)
                    .fontSize(this.fs(15)).fontFamily(this.appFont())
                    .backgroundColor(Color.Transparent)
                    .fontColor(this.textColor()).placeholderColor(this.secondaryColor())
                    .caretColor(this.primaryColor())
                    .onChange((value: string): void => { this.username = value; })
                }
                .width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 })

                this.cardDivider()
                Row() {
                  Text(t('account_field_password')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                    .layoutWeight(1)
                  TextInput({ text: this.password })
                    .layoutWeight(1.4).height(44).textAlign(TextAlign.End)
                    .type(InputType.Password)
                    .fontSize(this.fs(15)).fontFamily(this.appFont())
                    .backgroundColor(Color.Transparent)
                    .fontColor(this.textColor()).placeholderColor(this.secondaryColor())
                    .caretColor(this.primaryColor())
                    .onChange((value: string): void => { this.password = value; })
                }
                .width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 })

                this.cardDivider()
                Row() {
                  Text(t('account_field_client_cert_alias')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                    .layoutWeight(1)
                  TextInput({ text: this.clientCertificateAlias, placeholder: t('common_optional') })
                    .layoutWeight(1.4).height(44).textAlign(TextAlign.End)
                    .fontSize(this.fs(15)).fontFamily(this.appFont())
                    .backgroundColor(Color.Transparent)
                    .fontColor(this.textColor()).placeholderColor(this.secondaryColor())
                    .caretColor(this.primaryColor())
                    .onChange((value: string): void => { this.clientCertificateAlias = value; })
                }
                .width('100%').padding({ left: 16, right: 16, top: 8, bottom: 8 })
              }
              .width('100%')
              .backgroundColor(this.surfaceColor())
              .borderRadius(10)
            }

            this.sectionTitle(t('account_section_sync'))
            Column() {
              Row() {
                Column() {
                  Text(t('account_sync_interval')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(this.syncInterval === 0
                    ? t('account_sync_interval_manual_desc')
                    : t('account_sync_interval_hint'))
                    .fontFamily(this.appFont()).fontSize(this.fs(13))
                    .fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Row() {
                  Text(this.intervalLabel()).fontFamily(this.appFont())
                    .fontSize(this.fs(15)).fontColor(this.secondaryColor())
                  Image($r('sys.media.ohos_ic_public_arrow_right'))
                    .width(18).height(18).fillColor(this.secondaryColor()).margin({ left: 4 })
                }
                .alignItems(VerticalAlign.Center)
                .onClick(() => { this.setMenuVisible(MENU_INTERVAL); })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              Row() {
                Column() {
                  Text(t('account_sync_on_start')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('account_sync_on_start_desc')).fontFamily(this.appFont()).fontSize(this.fs(13))
                    .fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.syncOnStart, type: ToggleType.Switch })
                  .selectedColor(this.primaryColor())
                  .switchPointColor('#FFFFFF')
                  .onChange((value: boolean): void => { this.syncOnStart = value; })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              this.cardDivider()
              Row() {
                Column() {
                  Text(t('account_wifi_only')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.syncOnlyOnWiFi, type: ToggleType.Switch })
                  .selectedColor(this.primaryColor())
                  .switchPointColor('#FFFFFF')
                  .onChange((value: boolean): void => { this.syncOnlyOnWiFi = value; })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              this.cardDivider()
              Row() {
                Column() {
                  Text(t('account_charging_only')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.syncOnlyWhenCharging, type: ToggleType.Switch })
                  .selectedColor(this.primaryColor())
                  .switchPointColor('#FFFFFF')
                  .onChange((value: boolean): void => { this.syncOnlyWhenCharging = value; })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              this.cardDivider()
              Row() {
                Column() {
                  Text(t('account_keep_archived')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('account_keep_archived_desc'))
                    .fontFamily(this.appFont()).fontSize(this.fs(13))
                    .fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Row() {
                  Text(this.retentionLabel()).fontFamily(this.appFont())
                    .fontSize(this.fs(15)).fontColor(this.secondaryColor())
                  Image($r('sys.media.ohos_ic_public_arrow_right'))
                    .width(18).height(18).fillColor(this.secondaryColor()).margin({ left: 4 })
                }
                .alignItems(VerticalAlign.Center)
                .onClick(() => { this.setMenuVisible(MENU_RETENTION); })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            if (this.errorMessage.length > 0) {
              Text(this.errorMessage).fontFamily(this.appFont())
                .fontSize(this.fs(13))
                .fontColor(DANGER_COLOR)
                .margin({ top: 16 })
                .alignSelf(ItemAlign.Start)
            }

            Button(this.isSaving ? t('account_saving') : t('common_save'))
              .fontFamily(this.appFont())
              .fontSize(this.fs(15))
              .width('100%')
              .height(44)
              .margin({ top: 24 })
              .backgroundColor(this.primaryColor())
              .fontColor(themeOnPrimaryColor(this.darkMode))
              .enabled(!this.isSaving)
              .onClick(() => this.save())

            if (this.type !== AccountType.LOCAL) {
              Text(t('account_privacy_note')).fontFamily(this.appFont())
                .fontSize(this.fs(12))
                .fontColor(this.secondaryColor())
                .margin({ top: 16 })
            }
          }
          .width('100%')
          .padding({ left: 16, right: 16, top: 8, bottom: 32 })
        }
        .width('100%')
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
      .bindContentCover(
        this.openMenu.length > 0 || this.authVisible,
        this.overlayCover(),
        {
          backgroundColor: Color.Transparent,
          transition: TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.EaseInOut }),
          onWillDismiss: (action: DismissContentCoverAction) => {
            if (this.authVisible) {
              this.closeInoreaderAuth();
            } else {
              this.setMenuVisible('');
            }
          },
        }
      )
    }
    // Paint the whole destination (including the area behind the title
    // bar) with the theme background: the push transition otherwise
    // reveals the window's default white plate as it slides in.
    .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
    .titleBar(navDestinationTitleBar(
      themeBackgroundColor(this.themeIndex, this.darkMode),
      themeTextColor(this.themeIndex, this.darkMode),
      (): void => { this.navTitleContent(); },
      (): void => { this.navTitleBottomSpacer(); }
    ))
    .hideBackButton(true)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }
}
