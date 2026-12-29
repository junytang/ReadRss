import { HdsNavDestination } from '@kit.UIDesignKit';
import { common } from '@kit.AbilityKit';
import { picker, fileIo as fs } from '@kit.CoreFileKit';
import { util } from '@kit.ArkTS';
import { navDestinationTitleBar } from '../common/NavTitleBar';
import { HeaderTitleRow } from './HeaderTitleRow';
import { Account, accountTypeShortName } from '../account/AccountModels';
import { accountRepository } from '../account/AccountRepository';
import { goBack, openAccountEditor } from '../common/NavigationService';
import {
  uiFontSize, uiFont, themeBackgroundColor, themeDividerColor, themeOnPrimaryColor,
  themePrimaryColor, themeSecondaryColor, themeSurfaceColor, themeTextColor,
} from '../common/UiKit';
import { Logger } from '../common/Logger';
import { ToastUtil } from '../common/ToastUtil';
import { bumpTick } from '../common/AppTicks';
import { clearSyncCachesForAccount } from '../rss/SyncServiceFactory';
import { cancelAccount as cancelBackgroundSync } from '../rss/BackgroundSyncScheduler';
import { accountTypeIcon } from '../common/AccountTypeArtwork';
import { ConfirmDialogView } from './ConfirmDialogView';
import { CenterMenuView, CenterMenuItem } from './CenterMenuView';
import { database } from '../data/Database';
import { Feed, FeedGroup } from '../model/Models';
import { buildOpml } from '../rss/OpmlExport';
import { DANGER_COLOR } from '../common/ThemePalette';

/** Account list: switch, edit, add and remove accounts. */
@Component
export struct AccountsView {
  @StorageProp('fontScale') uiFontScale: number = 1;
  // Scale fixed UI font sizes with the system font size setting.
  private fs(size: number): number { return uiFontSize(size, this.uiFontScale); }

  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('topInset') topInset: number = 0;
  @StorageLink('activeAccountId') activeAccountId: string = '1';
  // The editor bumps this tick after a save. onShown is not reliable when
  // returning from another destination, so watch the tick to reload the list.
  @StorageProp('accountSwitchTick') @Watch('load') accountSwitchTick: number = 0;
  @State accounts: Account[] = [];
  @State isLoading: boolean = true;
  @State pendingDelete: Account | undefined = undefined;
  // Account whose per-row "more" menu is open ('' = none).
  @State menuAccount: Account | undefined = undefined;

  private surfaceColor(): string {
    return themeSurfaceColor(this.themeIndex, this.darkMode);
  }

  private textColor(): string {
    return themeTextColor(this.themeIndex, this.darkMode);
  }

  private secondaryColor(): string {
    return themeSecondaryColor(this.themeIndex, this.darkMode);
  }

  private primaryColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  aboutToAppear(): void {
    this.load();
  }

  private async load(): Promise<void> {
    this.accounts = await accountRepository.list();
    this.isLoading = false;
  }

  private async switchTo(account: Account): Promise<void> {
    await accountRepository.switchTo(account.id);
    this.activeAccountId = account.id;
    bumpTick('accountSwitchTick');
    ToastUtil.show(this.getUIContext(), `已切换到 ${account.name}`);
    goBack();
  }

  private confirmDelete(account: Account): void {
    // Mount inside animateTo so ConfirmDialogView's scrim/scale transitions
    // actually run — toggling the state bare skips them (the dialog pops).
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.pendingDelete = account;
    });
  }

  private dismissDelete(): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.pendingDelete = undefined;
    });
  }

  private async doDelete(): Promise<void> {
    const account: Account | undefined = this.pendingDelete;
    this.dismissDelete();
    if (!account) {
      return;
    }
    try {
      await accountRepository.remove(account.id);
      cancelBackgroundSync(account.id);
      // Drop protocol-level caches kept by singleton sync services so a
      // re-created account cannot inherit another account's state signature.
      clearSyncCachesForAccount(account.id);
      await this.load();
    } catch (error) {
      ToastUtil.show(this.getUIContext(), (error as Error).message);
    }
  }


  private openAccountMenu(account: Account): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.menuAccount = account;
    });
  }

  private dismissAccountMenu(): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.menuAccount = undefined;
    });
  }

  private accountMenuItems(): CenterMenuItem[] {
    const account: Account | undefined = this.menuAccount;
    const items: CenterMenuItem[] = [];
    if (account === undefined) {
      return items;
    }
    items.push(new CenterMenuItem('编辑账户', $r('app.media.ic_edit'), this.primaryColor(), () => {
      openAccountEditor(account.id);
    }));
    items.push(new CenterMenuItem('删除账户', $r('app.media.ic_delete'), DANGER_COLOR, () => {
      this.confirmDelete(account);
    }));
    items.push(new CenterMenuItem('导出 OPML', $r('app.media.ic_share'), this.primaryColor(), () => {
      this.exportAccount(account);
    }));
    return items;
  }

  /** Save every feed of this account (with its groups) as an OPML file via
   *  the system document picker. */
  private async exportAccount(account: Account): Promise<void> {
    try {
      const feeds: Feed[] = await database.listFeeds(account.id);
      if (feeds.length === 0) {
        ToastUtil.show(this.getUIContext(), '该账号还没有订阅源');
        return;
      }
      const groups: FeedGroup[] = await database.listGroups(account.id);
      const xml: string = buildOpml(groups, feeds, `${account.name} subscriptions`);
      const context = this.getUIContext().getHostContext() as common.Context;
      const options: picker.DocumentSaveOptions = {
        newFileNames: [this.opmlFileName(account)],
      };
      const uris: string[] = await new picker.DocumentViewPicker(context).save(options);
      if (uris.length === 0) {
        return; // user cancelled
      }
      const file: fs.File = await fs.open(uris[0],
        fs.OpenMode.READ_WRITE | fs.OpenMode.CREATE | fs.OpenMode.TRUNC);
      try {
        // write may write fewer bytes than requested (it returns the count);
        // keep writing the remainder so a partial write cannot truncate the
        // export. Encoded to bytes first: string writes cannot resume mid-way.
        const bytes: Uint8Array = new util.TextEncoder().encodeInto(xml);
        let offset: number = 0;
        while (offset < bytes.length) {
          const rest: ArrayBuffer = bytes.buffer.slice(
            bytes.byteOffset + offset, bytes.byteOffset + bytes.length);
          const written: number = await fs.write(file.fd, rest);
          if (written <= 0) {
            throw new Error('文件写入中断');
          }
          offset += written;
        }
      } finally {
try {
          await fs.close(file.fd);
        } catch (closeError) {
          Logger.warn(`File close failed: ${(closeError as Error).message}`);
        }
      }
      ToastUtil.show(this.getUIContext(), 'OPML 已导出');
    } catch (error) {
      ToastUtil.show(this.getUIContext(), `导出失败：${(error as Error).message}`);
    }
  }

  private opmlFileName(account: Account): string {
    const safe: string = account.name.replace(/[\\/:*?"<>|]/g, '_').trim();
    return `${safe.length > 0 ? safe : 'subscriptions'}.opml`;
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
      headerTitle: '账号管理',
      padTop: 14,
      padBottom: 4,
      showActions: false,
      showAdd: true,
      onAddClick: (): void => { openAccountEditor(''); },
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

  /** Full-screen layer for the per-account menu and the delete confirmation
   *  (bindContentCover), so the scrim covers the HDS title bar too. */
  @Builder
  accountCover(): void {
    if (this.menuAccount !== undefined) {
      CenterMenuView({
        items: this.accountMenuItems(),
        alignStart: true,
        onDismiss: () => { this.dismissAccountMenu(); },
      })
        .width('100%')
        .height('100%')
    } else if (this.pendingDelete !== undefined) {
      ConfirmDialogView({
        title: '删除账号',
        description: `确定删除「${this.pendingDelete.name}」吗？`,
        confirmLabel: '删除',
        onCancel: () => { this.dismissDelete(); },
        onConfirm: () => { this.doDelete(); },
        onScrimClick: () => { this.dismissDelete(); },
      })
        .width('100%')
        .height('100%')
    }
  }

  build() {
    HdsNavDestination() {
      Column() {

        if (this.accounts.length === 0 && !this.isLoading) {
          Text('暂无账号').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.secondaryColor())
            .padding(16)
        } else {
          List() {
            ForEach(this.accounts, (account: Account) => {
              ListItem() {
                Row() {
                  Image(accountTypeIcon(account.type))
                    .width(26).height(26)
                    .fillColor(this.primaryColor())
                    .margin({ right: 12 })
                  Column() {
                    Row() {
                      Text(account.name).fontFamily(this.appFont())
                        .fontSize(this.fs(16))
                        .fontWeight(FontWeight.Medium)
                        .fontColor(this.textColor())
                      if (this.activeAccountId === account.id) {
                        Text('当前').fontFamily(this.appFont())
                          .fontSize(this.fs(11))
                          .fontColor(themeOnPrimaryColor(this.darkMode))
                          .backgroundColor(this.primaryColor())
                          .borderRadius(8)
                          .padding({ left: 6, right: 6, top: 2, bottom: 2 })
                          .margin({ left: 8 })
                      }
                    }
                    Text(accountTypeShortName(account.type)).fontFamily(this.appFont())
                      .fontSize(this.fs(12))
                      .fontColor(this.secondaryColor())
                      .margin({ top: 5 })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  // One standard "more" button: edit / delete / export OPML.
                  Button() {
                    Image($r('app.media.ic_more'))
                      .width(19)
                      .height(19)
                      .fillColor(this.textColor())
                  }
                  .type(ButtonType.Circle)
                  .width(38)
                  .height(38)
                  .backgroundColor(this.surfaceColor())
                  .onClick(() => this.openAccountMenu(account))
                }
                .width('100%')
                .padding({ left: 16, right: 12, top: 14, bottom: 14 })
                .backgroundColor(this.surfaceColor())
              }
              .onClick(() => this.switchTo(account))
            // Include the name in the key: editing only a name keeps the id
            // unchanged, and ArkUI reuses the ListItem without re-rendering its
            // Text unless the key changes. Exiting/re-entering rebuilt it, which
            // is why the new name appeared only then.
            }, (account: Account) => `${account.id}|${account.name}`)
          }
          .width('100%')
          .layoutWeight(1)
          .padding({ top: 12 })
          .divider({ strokeWidth: 1, color: themeDividerColor(this.themeIndex, this.darkMode) })
        }

      }
      .width('100%')
      .height('100%')
      .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
      // Content-Stack host (not HdsNavDestination) so the title-bar material /
      // back-button color does not cross-fade when the cover opens.
      .bindContentCover(
        this.menuAccount !== undefined || this.pendingDelete !== undefined,
        this.accountCover(),
        {
          backgroundColor: Color.Transparent,
          transition: TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.EaseInOut }),
          onWillDismiss: (action: DismissContentCoverAction) => {
            if (this.menuAccount !== undefined) {
              this.dismissAccountMenu();
            } else {
              this.dismissDelete();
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
    .onShown(() => this.load())
  }
}
