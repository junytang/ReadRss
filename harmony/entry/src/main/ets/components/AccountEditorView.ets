import { HdsNavDestination } from '@kit.UIDesignKit';
import { common } from '@kit.AbilityKit';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { navDestinationTitleBar } from '../common/NavTitleBar';
import { HeaderTitleRow } from './HeaderTitleRow';
import {
  Account,
  AccountType,
  CredentialCodec,
  EMPTY_SECURITY_KEY,
  RemoteCredentials,
  accountTypeName,
  defaultAccountFields,
  dbId,
} from '../account/AccountModels';
import { accountRepository } from '../account/AccountRepository';
import { database } from '../data/Database';
import { settingsStore } from '../data/SettingsStore';
import { rssRepository } from '../rss/RssRepository';
import { syncServiceFor } from '../rss/SyncServiceFactory';
import { bumpTick } from '../common/AppTicks';
import { goBack } from '../common/NavigationService';
import { Logger } from '../common/Logger';
import { uiFontSize, uiFont, themePrimaryColor, themeBackgroundColor, themeSurfaceColor, themeTextColor, themeSecondaryColor, themeOnPrimaryColor } from '../common/UiKit';
import { DANGER_COLOR } from '../common/ThemePalette';
import { ToastUtil } from '../common/ToastUtil';
import { MinifluxSyncService } from '../rss/MinifluxSyncService';
import { OpmlDocument, OpmlFeedEntry, parseOpml } from '../rss/OpmlImport';
import { normalizeFeedUrl } from '../rss/SubscribeSupport';
import { FeedSyncState, setFeedSyncState } from '../rss/FeedSyncStatus';
import { Feed, FeedGroup } from '../model/Models';

/** Reject pathological OPML picks: the document is decoded into ONE string and
 *  parsed synchronously, so a huge .xml (the picker allows .xml too) would OOM
 *  or freeze the UI. Real-world OPML files are far below this. */
const MAX_OPML_BYTES: number = 10 * 1024 * 1024;

interface TypeChoice {
  type: AccountType;
  label: string;
}

const TYPES: TypeChoice[] = [
  { type: AccountType.LOCAL, label: '本地' },
  { type: AccountType.FEVER, label: 'Fever' },
  { type: AccountType.MINIFLUX, label: 'Miniflux' },
  { type: AccountType.FRESH_RSS, label: 'FreshRSS' },
  { type: AccountType.GOOGLE_READER, label: 'Google Reader' },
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
  @State errorMessage: string = '';
  @State isSaving: boolean = false;
  // OPML import (local accounts only): parsed entries staged until save.
  @State importFeeds: OpmlFeedEntry[] = [];
  @State importGroups: string[] = [];
  @State importFileName: string = '';
  @State isPickingOpml: boolean = false;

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
      this.errorMessage = '账号不存在';
      return;
    }
    this.type = account.type;
    this.name = account.name;
    if (account.type !== AccountType.LOCAL) {
      const credentials: RemoteCredentials = accountRepository.credentials(account);
      this.serverUrl = credentials.serverUrl;
      this.username = credentials.username;
      this.password = credentials.password;
      this.clientCertificateAlias = credentials.clientCertificateAlias;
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
          this.errorMessage = 'OPML 文件过大（上限 10MB）';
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
        this.errorMessage = '所选 OPML 中没有找到订阅源';
        return;
      }
      this.importFeeds = doc.feeds;
      this.importGroups = doc.groups;
      const decoded: string = decodeURIComponent(uris[0]);
      const slash: number = decoded.lastIndexOf('/');
      this.importFileName = slash >= 0 ? decoded.substring(slash + 1) : decoded;
      this.errorMessage = '';
    } catch (error) {
      this.errorMessage = `读取 OPML 失败：${(error as Error).message}`;
    } finally {
      this.isPickingOpml = false;
    }
  }

  /** Create the imported groups (if any) and feed rows for a fresh local
   *  account. Article bodies are fetched by the initial syncAll(). */
  private async importOpmlFeeds(account: Account): Promise<string> {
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
    if (failed > 0) {
      return `，已导入 ${imported} 个订阅（${failed} 个失败）`;
    }
    return `，已导入 ${imported} 个订阅`;
  }

  private credentials(): RemoteCredentials {
    let url: string = this.serverUrl;
    if ((this.type === AccountType.GOOGLE_READER || this.type === AccountType.FRESH_RSS)
      && url.length > 0 && !url.endsWith('/')) {
      url += '/';
    }
    return {
      serverUrl: url,
      username: this.username,
      password: this.password,
      clientCertificateAlias: this.clientCertificateAlias,
    };
  }

  private async save(): Promise<void> {
    if (this.isSaving) {
      return;
    }
    const credentials: RemoteCredentials = this.credentials();
    if (this.type !== AccountType.LOCAL) {
      const needsPassword: boolean = this.type !== AccountType.MINIFLUX;
      if (credentials.serverUrl.length === 0 || credentials.username.length === 0
        || (needsPassword && credentials.password.length === 0)) {
        this.errorMessage = this.type === AccountType.MINIFLUX
          ? '请填写服务器地址和 API 令牌（或用户名+密码）'
          : '服务器地址、用户名和密码均为必填项';
        return;
      }
    }
    this.isSaving = true;
    this.errorMessage = '';
    // Fall back to the username when the optional display name is left blank.
    const resolvedName: string = this.name.trim().length > 0
      ? this.name.trim()
      : (this.type === AccountType.LOCAL ? '本地' : credentials.username);
    try {
      if (this.isNew()) {
        // Android inserts first, then validates, then rolls back on failure.
        const previousActive: string = settingsStore.get().activeAccountId;
        const added: Account = await accountRepository.add(this.type, resolvedName, credentials);
        try {
          // Import BEFORE validation so a failed import is rolled back with the
          // account: this call used to sit outside this try, leaving a created
          // (and active) account behind on a DB error, so retrying "保存"
          // silently created a second account.
          let importSummary: string = '';
          if (this.type === AccountType.LOCAL && this.importFeeds.length > 0) {
            importSummary = await this.importOpmlFeeds(added);
          }
          const service = syncServiceFor(added);
          const valid: boolean = await service.validCredentials(added);
          if (!valid) {
            const detail: string = service instanceof MinifluxSyncService
              ? (service as MinifluxSyncService).lastError() : '';
            // FreshRSS needs its dedicated API password (Settings > API
            // management), not the normal login password. Surface that hint
            // instead of a bare "Unauthorized".
            throw new Error(this.type === AccountType.FRESH_RSS
              ? '验证失败：请填写 FreshRSS 的 API 密码（设置 > API 管理中重置），不是登录密码'
              : this.type === AccountType.MINIFLUX
                ? `Miniflux 验证失败${detail.length > 0 ? `：${detail}` : '，请检查服务器地址与凭据'}`
                : '验证失败：请检查服务器地址、用户名和密码');
          }
          // Android's doSyncOneTime() only enqueues background work and returns immediately.
          // Do not block the save flow on a potentially long first sync.
          rssRepository.syncAll().catch((error: Error) => {
            Logger.error(`Account initial sync failed: ${error.message}`);
          });
          if (importSummary.length > 0) {
            ToastUtil.show(this.getUIContext(), `账号已保存${importSummary}`);
            goBack();
            return;
          }
        } catch (error) {
          await accountRepository.remove(added.id);
          await settingsStore.setActiveAccountId(previousActive);
          throw error as Error;
        }
      } else {
        const account: Account | undefined = await database.getAccount(this.accountId);
        if (!account) {
          throw new Error('账号不存在');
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
        account.type = this.type;
        account.name = resolvedName;
        if (this.type === AccountType.LOCAL) {
          account.securityKey = EMPTY_SECURITY_KEY;
        }
        await accountRepository.update(account, this.type === AccountType.LOCAL ? undefined : credentials);
        if (this.type !== AccountType.LOCAL) {
          const service = syncServiceFor(account);
          const valid: boolean = await service.validCredentials(account);
          if (!valid) {
            await database.updateAccount(previous);
            const detail: string = service instanceof MinifluxSyncService
              ? (service as MinifluxSyncService).lastError() : '';
            throw new Error(this.type === AccountType.FRESH_RSS
              ? '验证失败：请填写 FreshRSS 的 API 密码（设置 > API 管理中重置），不是登录密码'
              : this.type === AccountType.MINIFLUX
                ? `Miniflux 验证失败${detail.length > 0 ? `：${detail}` : '，请检查服务器地址与凭据'}`
                : '验证失败：请检查服务器地址、用户名和密码');
          }
          service.clearAuthorization();
        }
      }
      if (!this.isNew()) {
        // add() already publishes accountSwitchTick via setActiveAccountId().
        bumpTick('accountSwitchTick');
      }
      ToastUtil.show(this.getUIContext(), '账号已保存');
      goBack();
    } catch (error) {
      this.errorMessage = (error as Error).message;
    } finally {
      this.isSaving = false;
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
      headerTitle: this.isNew() ? '添加账号' : '编辑账号',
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
            Text('账号类型').fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor()).alignSelf(ItemAlign.Start)
            // Wrap instead of a single Row: five type chips (~420vp with
            // "Google Reader") overflow a narrow phone's content width, which
            // clipped the trailing "本地" chip. Flex wrap keeps every type
            // reachable on one or more lines.
            Flex({ wrap: FlexWrap.Wrap }) {
              ForEach(TYPES, (choice: TypeChoice) => {
                Text(choice.label).fontFamily(this.appFont())
                  .fontSize(this.fs(13))
                  .maxLines(1)
                  .fontColor(this.type === choice.type ? themeOnPrimaryColor(this.darkMode) : this.textColor())
                  .backgroundColor(this.type === choice.type ? this.primaryColor() : themeSurfaceColor(this.themeIndex, this.darkMode))
                  .borderRadius(16)
                  .padding({ left: 12, right: 12, top: 7, bottom: 7 })
                  .margin({ right: 8, bottom: 8 })
                  .onClick(() => { this.type = choice.type; })
              })
            }
            .width('100%')
            .margin({ top: 10 })

            Column() {
              Text('名称').fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor()).alignSelf(ItemAlign.Start)
              TextInput({ text: this.name, placeholder: '可选' })
                .width('100%').height(44).margin({ top: 8 }).fontSize(this.fs(15)).fontFamily(this.appFont())
                .backgroundColor(themeSurfaceColor(this.themeIndex, this.darkMode))
                .fontColor(this.textColor())
                .placeholderColor(this.secondaryColor())
                .caretColor(this.primaryColor())
                .onChange((value: string) => { this.name = value; })
            }
            .width('100%').margin({ top: 16 })

            if (this.type === AccountType.LOCAL && this.isNew()) {
              Column() {
                Text('导入 OPML（可选）').fontFamily(this.appFont()).fontSize(this.fs(13))
                  .fontColor(this.secondaryColor()).alignSelf(ItemAlign.Start)
                Text(this.importFeeds.length > 0
                  ? `${this.importFileName}：${this.importFeeds.length} 个订阅，${this.importGroups.length} 个分组`
                  : '选择一个 OPML 文件，保存账号后自动添加其中的订阅与分组')
                  .fontFamily(this.appFont()).fontSize(this.fs(13))
                  .fontColor(this.secondaryColor())
                  .margin({ top: 6 })
                  .alignSelf(ItemAlign.Start)
                Button(this.isPickingOpml ? '正在读取…' : (this.importFeeds.length > 0 ? '重新选择' : '选择 OPML 文件'))
                  .fontFamily(this.appFont()).fontSize(this.fs(15))
                  .height(40)
                  .margin({ top: 10 })
                  .backgroundColor(themeSurfaceColor(this.themeIndex, this.darkMode))
                  .fontColor(this.primaryColor())
                  .enabled(!this.isPickingOpml)
                  .alignSelf(ItemAlign.Start)
                  .onClick(() => this.pickOpmlFile())
              }
              .width('100%').margin({ top: 16 })
            }

            if (this.type !== AccountType.LOCAL) {
              Column() {
                Text('服务器地址').fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor()).alignSelf(ItemAlign.Start)
                TextInput({
                  text: this.serverUrl,
                  placeholder: this.type === AccountType.FEVER
                    ? 'https://demo.freshrss.org/api/fever.php'
                    : this.type === AccountType.MINIFLUX
                      ? 'https://miniflux.example.org/v1'
                      : 'https://demo.freshrss.org/api/greader.php',
                })
                  .width('100%').height(44).margin({ top: 8 }).fontSize(this.fs(15)).fontFamily(this.appFont())
                  .backgroundColor(themeSurfaceColor(this.themeIndex, this.darkMode))
                  .fontColor(this.textColor())
                  .placeholderColor(this.secondaryColor())
                  .caretColor(this.primaryColor())
                  .onChange((value: string) => { this.serverUrl = value; })
              }
              .width('100%').margin({ top: 16 })

              Column() {
                Text(this.type === AccountType.MINIFLUX ? '用户名 / API Key（密码留空时）' : '用户名')
                  .fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor()).alignSelf(ItemAlign.Start)
                TextInput({ text: this.username })
                  .width('100%').height(44).margin({ top: 8 }).fontSize(this.fs(15)).fontFamily(this.appFont())
                  .backgroundColor(themeSurfaceColor(this.themeIndex, this.darkMode))
                  .fontColor(this.textColor())
                  .placeholderColor(this.secondaryColor())
                  .caretColor(this.primaryColor())
                  .onChange((value: string) => { this.username = value; })
              }
              .width('100%').margin({ top: 16 })

              Column() {
                Text('密码').fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor()).alignSelf(ItemAlign.Start)
                TextInput({ text: this.password })
                  .width('100%').height(44).margin({ top: 8 }).fontSize(this.fs(15)).fontFamily(this.appFont())
                  .type(InputType.Password)
                  .backgroundColor(themeSurfaceColor(this.themeIndex, this.darkMode))
                  .fontColor(this.textColor())
                  .placeholderColor(this.secondaryColor())
                  .caretColor(this.primaryColor())
                  .onChange((value: string) => { this.password = value; })
              }
              .width('100%').margin({ top: 16 })

              // if (this.type === AccountType.MINIFLUX) {
              //  Text('密码留空时，用户名栏填写 API 令牌（设置 > API Keys）')
              //    .fontFamily(this.appFont()).fontSize(this.fs(13))
              //    .fontColor(this.secondaryColor())
              //    .alignSelf(ItemAlign.Start)
              //    .padding({ top: 5 })
              //}

              Column() {
                Text('客户端证书别名（可选）').fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor())
                  .alignSelf(ItemAlign.Start)
                TextInput({ text: this.clientCertificateAlias })
                  .width('100%').height(44).margin({ top: 8 }).fontSize(this.fs(15)).fontFamily(this.appFont())
                  .backgroundColor(themeSurfaceColor(this.themeIndex, this.darkMode))
                  .fontColor(this.textColor())
                  .placeholderColor(this.secondaryColor())
                  .caretColor(this.primaryColor())
                  .onChange((value: string) => { this.clientCertificateAlias = value; })
              }
              .width('100%').margin({ top: 16 })
            }

            if (this.errorMessage.length > 0) {
              Text(this.errorMessage).fontFamily(this.appFont())
                .fontSize(this.fs(13))
                .fontColor(DANGER_COLOR)
                .margin({ top: 16 })
                .alignSelf(ItemAlign.Start)
            }

            Button(this.isSaving ? '正在验证…' : '保存')
              .fontFamily(this.appFont())
              .fontSize(this.fs(15))
              .width('100%')
              .height(44)
              .margin({ top: 28 })
              .backgroundColor(this.primaryColor())
              .fontColor(themeOnPrimaryColor(this.darkMode))
              .enabled(!this.isSaving)
              .onClick(() => this.save())

            if (this.type !== AccountType.LOCAL) {
              Text('用户信息仅在本地加密保存，不会上传到任何第三方服务器').fontFamily(this.appFont())
                .fontSize(this.fs(12))
                .fontColor(this.secondaryColor())
                .margin({ top: 20 })
            }
          }
          .width('100%')
          .padding({ left: 20, right: 20, top: 12, bottom: 32 })
        }
        .width('100%')
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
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
