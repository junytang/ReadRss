import { HdsNavDestination } from '@kit.UIDesignKit';
import { navDestinationTitleBar } from '../common/NavTitleBar';
import { HeaderTitleRow } from './HeaderTitleRow';
import { Account, accountTypeName } from '../account/AccountModels';
import { accountRepository } from '../account/AccountRepository';
import { goBack, openAccountEditor } from '../common/NavigationService';
import {
  uiFontSize, uiFont, themeBackgroundColor, themeDividerColor, themeOnPrimaryColor,
  themePrimaryColor, themeSecondaryColor, themeSurfaceColor, themeTextColor,
} from '../common/UiKit';
import { ToastUtil } from '../common/ToastUtil';
import { bumpTick } from '../common/AppTicks';
import { clearSyncCachesForAccount } from '../rss/SyncServiceFactory';
import { ConfirmDialogView } from './ConfirmDialogView';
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
      // Drop protocol-level caches kept by singleton sync services so a
      // re-created account cannot inherit another account's state signature.
      clearSyncCachesForAccount(account.id);
      await this.load();
    } catch (error) {
      ToastUtil.show(this.getUIContext(), (error as Error).message);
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

  /** Full-screen delete confirmation (bindContentCover) so the scrim covers
   *  the HDS title bar/status bar, not just the content below it. */
  @Builder
  confirmCover(): void {
    if (this.pendingDelete !== undefined) {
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
        } else {
          List() {
            ForEach(this.accounts, (account: Account) => {
              ListItem() {
                Row() {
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
                    Text(accountTypeName(account.type)).fontFamily(this.appFont())
                      .fontSize(this.fs(12))
                      .fontColor(this.secondaryColor())
                      .margin({ top: 5 })
                  }
                  .layoutWeight(1)
                  .alignItems(HorizontalAlign.Start)

                  Row() {
                    // Same 38vp circle + 19vp icon as the navigation bars.
                    Button() {
                      Image($r('sys.media.ohos_ic_public_edit'))
                        .width(19)
                        .height(19)
                        .fillColor(this.textColor())
                    }
                    .type(ButtonType.Circle)
                    .width(38)
                    .height(38)
                    .backgroundColor(this.surfaceColor())
                    .onClick(() => openAccountEditor(account.id))

                    if (this.accounts.length > 1) {
                      Button() {
                        Image($r('app.media.ic_delete'))
                          .width(19)
                          .height(19)
                          .fillColor(DANGER_COLOR)
                      }
                      .type(ButtonType.Circle)
                      .width(38)
                      .height(38)
                      // Space the destructive button away from edit.
                      .margin({ left: 16 })
                      .backgroundColor(this.surfaceColor())
                      .onClick(() => this.confirmDelete(account))
                    }
                  }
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

        // Text('本地账号直接抓取 RSS；Fever 与 Google Reader / FreshRSS 通过远程服务同步。').fontFamily(this.appFont())
        // Text('Fever / Google Reader / FreshRSS / Miniflux 通过远程服务同步。').fontFamily(this.appFont())
        //  .fontSize(this.fs(12))
        //  .fontColor(this.secondaryColor())
        //  .padding(16)

      }
      .width('100%')
      .height('100%')
      .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
      // Content-Stack host (not HdsNavDestination) so the title-bar material /
      // back-button color does not cross-fade when the cover opens.
      .bindContentCover(
        this.pendingDelete !== undefined,
        this.confirmCover(),
        {
          backgroundColor: Color.Transparent,
          transition: TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.EaseInOut }),
          onWillDismiss: (action: DismissContentCoverAction) => { this.dismissDelete(); },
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
