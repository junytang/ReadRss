import { HdsNavDestination } from '@kit.UIDesignKit';
import { navDestinationTitleBar } from '../common/NavTitleBar';
import { HeaderTitleRow } from './HeaderTitleRow';
import { settingsStore } from '../data/SettingsStore';
import { rssRepository } from '../rss/RssRepository';
import {
  goBack, openAccounts, openArticleListStyle, openReaderStyle, openSystemStyle,
} from '../common/NavigationService';
import {
  uiFontSize, uiFont, themeBackgroundColor, themeDividerColor, themePrimaryColor,
  themeSecondaryColor, themeSurfaceColor, themeTextColor,
} from '../common/UiKit';
import { bundleManager, common } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';
import { Logger } from '../common/Logger';
import { ToastUtil } from '../common/ToastUtil';
import { CenterMenuView, CenterMenuItem } from './CenterMenuView';
import { ConfirmDialogView } from './ConfirmDialogView';
import { FilterRulesDialog } from './FilterRulesDialog';
import { NotificationHelper } from '../common/NotificationHelper';
import { t } from '../common/I18n';

/** Which centered popup menu is open on the settings page ('' = none). */
const MENU_NONE: string = '';
const MENU_FETCH: string = 'fetch';
const MENU_CACHE: string = 'cache';

/** Minimal settings screen covering the preferences that affect the MVP. */
@Component
export struct SettingsView {
  @StorageProp('fontScale') uiFontScale: number = 1;
  // Scale fixed UI font sizes with the system font size setting.
  private fs(size: number): number { return uiFontSize(size, this.uiFontScale); }

  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('topInset') topInset: number = 0;
  @StorageProp('bottomInset') bottomInset: number = 0;
  @State syncOnLaunch: boolean = true;
  @State markReadOnOpen: boolean = true;
  @State markReadOnScroll: boolean = false;
  @State fetchBatchSize: number = 100;
  @State avifProxyEnabled: boolean = true;
  @State notifyNewArticles: boolean = true;
  @State allowPrivateFeedHosts: boolean = false;
  @State versionLabel: string = 'v1.0.0';
  @State openMenu: string = MENU_NONE;
  @State confirmingClearArticles: boolean = false;
  @State showFilterRules: boolean = false;

  private surfaceColor(): string {
    return themeSurfaceColor(this.themeIndex, this.darkMode);
  }

  private textColor(): string {
    return themeTextColor(this.themeIndex, this.darkMode);
  }

  private secondaryColor(): string {
    return themeSecondaryColor(this.themeIndex, this.darkMode);
  }

  private controlColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  aboutToAppear(): void {
    const settings = settingsStore.get();
    this.syncOnLaunch = settings.syncOnLaunch;
    this.markReadOnOpen = settings.markReadOnOpen;
    this.markReadOnScroll = settings.markReadOnScroll;
    this.fetchBatchSize = settings.fetchBatchSize;
    this.avifProxyEnabled = settings.avifProxyEnabled;
    this.notifyNewArticles = settings.notifyNewArticles;
    this.allowPrivateFeedHosts = settings.allowPrivateFeedHosts;
    this.loadVersion();
  }

  /** Read versionName (1.0.0) and versionCode (build number) from the manifest. */
  private loadVersion(): void {
    try {
      const info: bundleManager.BundleInfo = bundleManager.getBundleInfoForSelfSync(
        bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION
      );
      this.versionLabel = `v${info.versionName} (build ${info.versionCode})`;
    } catch (error) {
      Logger.warn(`getBundleInfoForSelfSync failed: ${(error as Error).message}`);
    }
  }

  private fetchBatchMenuItems(): CenterMenuItem[] {
    const items: CenterMenuItem[] = [];
    for (const size of [50, 100, 200, 300, 500]) {
      items.push(new CenterMenuItem(t('settings_batch_count', size), undefined, undefined, () => {
        this.fetchBatchSize = size;
        settingsStore.setFetchBatchSize(size);
      }));
    }
    return items;
  }

  private clearCacheMenuItems(): CenterMenuItem[] {
    const items: CenterMenuItem[] = [];
    items.push(new CenterMenuItem(t('settings_clear_full_cache'), undefined, undefined, async () => {
      await rssRepository.clearFullContentCache();
      ToastUtil.show(this.getUIContext(), t('settings_full_cache_cleared'));
    }));
    items.push(new CenterMenuItem(t('settings_clear_all_articles'), undefined, undefined, () => {
      // Destructive: ask for the in-app second confirmation first (the system
      // showAlertDialog used here did not follow appFont/font scaling).
      this.setConfirmingClearArticles(true);
    }));
    return items;
  }

  /** Mount/unmount the clear-articles confirmation inside animateTo so the
   *  layer's .transition() runs for BOTH enter and exit. */
  private setConfirmingClearArticles(visible: boolean): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.confirmingClearArticles = visible;
    });
  }

  private async doClearArticles(): Promise<void> {
    try {
      const count: number = await rssRepository.debugClearAllArticles();
      ToastUtil.show(this.getUIContext(), t('settings_cleared_articles', count));
    } catch (error) {
      ToastUtil.show(this.getUIContext(), (error as Error).message);
    }
  }

  private openMenuItems(): CenterMenuItem[] {
    if (this.openMenu === MENU_FETCH) {
      return this.fetchBatchMenuItems();
    }
    if (this.openMenu === MENU_CACHE) {
      return this.clearCacheMenuItems();
    }
    return [];
  }

  private setMenuVisible(menu: string): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.openMenu = menu;
    });
  }

  private setFilterRulesVisible(visible: boolean): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.showFilterRules = visible;
    });
  }


  /** Open the system's semi-modal notification settings for THIS app.
   *  notificationManager.openNotificationSettings() is the platform API for
   *  this (since API 13): it slides up directly on the app's own notification
   *  page, unlike launching the Settings app with a URI (which first showed the
   *  Settings home page and then pushed the target). */
  private async openAppNotificationSettings(): Promise<void> {
    const context = this.getUIContext().getHostContext() as common.UIAbilityContext;
    try {
      await notificationManager.openNotificationSettings(context);
    } catch (error) {
      Logger.warn(`Open notification settings failed: ${(error as BusinessError).message}`);
    }
  }

  /** Turning new-article notifications ON with notifications disabled: ask
   *  the system right away (in-app permission dialog) instead of silently
   *  saving a setting that never fires. */
  private async requestNotificationPermission(): Promise<void> {
    try {
      const hostContext = this.getUIContext().getHostContext();
      if (!hostContext) {
        return;
      }
      const granted: boolean = await NotificationHelper.requestPermission(
        hostContext as common.UIAbilityContext
      );
      if (!granted) {
        ToastUtil.show(this.getUIContext(), t('notif_permission_denied'));
      }
    } catch (error) {
      Logger.warn(`Notification permission request failed: ${(error as Error).message}`);
    }
  }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
  }

  /** Thin divider between items inside a grouped settings card. */
  @Builder
  divider(): void {
    Row() {
      Row()
        .width('100%')
        .height(1)
        .backgroundColor(themeDividerColor(this.themeIndex, this.darkMode))
    }
    .width('100%')
    .padding({ left: 16 })
  }

  /** Pushed-page header hosted by HdsNavDestination.titleBar so its buttons
   *  get the system 沉浸光感 material (unavailable in the content area). */
  @Builder
  navTitleContent(): void {
    HeaderTitleRow({
      leadingIcon: $r('app.media.ic_back'),
      headerTitle: t('settings_title'),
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

  /** Full-screen modal layer for the three choice menus and the clear-article
   *  confirmation. Rendered via bindContentCover so the scrim covers the
   *  HDS title bar/status bar too (an overlay inside the content Column only
   *  dims the area below the bar). Same pattern as ArticleListView.menuCover. */
  @Builder
  menuCover(): void {
    if (this.openMenu !== MENU_NONE) {
      CenterMenuView({
        items: this.openMenuItems(),
        onDismiss: () => { this.setMenuVisible(MENU_NONE); },
      })
        .width('100%')
        .height('100%')
    } else if (this.showFilterRules) {
      FilterRulesDialog({
        onClose: () => { this.setFilterRulesVisible(false); },
      })
        .width('100%')
        .height('100%')
    } else if (this.confirmingClearArticles) {
      ConfirmDialogView({
        title: t('settings_clear_confirm_title'),
        description: t('settings_clear_confirm_desc'),
        confirmLabel: t('common_clear'),
        onCancel: () => { this.setConfirmingClearArticles(false); },
        onConfirm: () => {
          this.setConfirmingClearArticles(false);
          this.doClearArticles();
        },
        onScrimClick: () => { this.setConfirmingClearArticles(false); },
      })
        .width('100%')
        .height('100%')
    }
  }

  build() {
    HdsNavDestination() {
      Stack() {
        Column() {

        Scroll() {
          Column() {
            Text(t('settings_section_account')).fontFamily(this.appFont()).fontSize(this.fs(14)).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 16 })
            Column() {
              Row() {
                Column() {
                  Text(t('settings_accounts')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_accounts_desc')).fontFamily(this.appFont())
                    .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Image($r('sys.media.ohos_ic_public_arrow_right'))
                  .width(18).height(18).fillColor(this.secondaryColor())
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .onClick(() => openAccounts())
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            Text(t('settings_section_notifications')).fontFamily(this.appFont()).fontSize(this.fs(14)).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })
            Column() {
              Row() {
                Column() {
                  Text(t('settings_notifications')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_notifications_desc'))
                    .fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor())
                    .margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Image($r('sys.media.ohos_ic_public_arrow_right'))
                  .width(18).height(18).fillColor(this.secondaryColor())
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .onClick(() => { this.openAppNotificationSettings(); })

              this.divider()

              Row() {
                Column() {
                  Text(t('settings_notify_new_title')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_notify_new_desc')).fontFamily(this.appFont())
                    .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.notifyNewArticles, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
                  .accessibilityText(t('settings_notify_new_title'))
                  .onChange((value: boolean) => {
                    this.notifyNewArticles = value;
                    settingsStore.setNotifyNewArticles(value);
                    if (value) {
                      this.requestNotificationPermission();
                    }
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            Text(t('settings_section_appearance')).fontFamily(this.appFont()).fontSize(this.fs(14)).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })
            Column() {
              Row() {
                Column() {
                  Text(t('settings_system')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_system_desc')).fontFamily(this.appFont())
                    .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Image($r('sys.media.ohos_ic_public_arrow_right'))
                  .width(18).height(18).fillColor(this.secondaryColor())
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .onClick(() => openSystemStyle())

              this.divider()

              Row() {
                Column() {
                  Text(t('list_style_title')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_article_list_desc')).fontFamily(this.appFont())
                    .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Image($r('sys.media.ohos_ic_public_arrow_right'))
                  .width(18).height(18).fillColor(this.secondaryColor())
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .onClick(() => openArticleListStyle())

              this.divider()

              Row() {
                Column() {
                  Text(t('reader_style_title')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_reader_desc')).fontFamily(this.appFont())
                    .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Image($r('sys.media.ohos_ic_public_arrow_right'))
                  .width(18).height(18).fillColor(this.secondaryColor())
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .onClick(() => openReaderStyle())
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            Text(t('settings_section_reading')).fontFamily(this.appFont()).fontSize(this.fs(14)).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })
            Column() {
              Row() {
                Column() {
                  Text(t('settings_sync_on_launch')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_sync_on_launch_desc')).fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.syncOnLaunch, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
                  .accessibilityText(t('settings_sync_on_launch'))
                  .onChange((value: boolean) => {
                    this.syncOnLaunch = value;
                    settingsStore.setSyncOnLaunch(value);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              this.divider()

              Row() {
                Column() {
                  Text(t('settings_mark_read_on_open')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_mark_read_on_open_desc')).fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.markReadOnOpen, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
                  .accessibilityText(t('settings_mark_read_on_open'))
                  .onChange((value: boolean) => {
                    this.markReadOnOpen = value;
                    settingsStore.setMarkReadOnOpen(value);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              this.divider()

              Row() {
                Column() {
                  Text(t('settings_mark_read_on_scroll')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_mark_read_on_scroll_desc')).fontFamily(this.appFont())
                    .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.markReadOnScroll, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
                  .accessibilityText(t('settings_mark_read_on_scroll'))
                  .onChange((value: boolean) => {
                    this.markReadOnScroll = value;
                    settingsStore.setMarkReadOnScroll(value);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              this.divider()

              Row() {
                Column() {
                  Text(t('settings_fetch_batch')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_fetch_batch_desc'))
                    .fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor())
                    .margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Row() {
                  Text(t('settings_batch_count', this.fetchBatchSize)).fontFamily(this.appFont())
                    .fontSize(this.fs(15)).fontColor(this.secondaryColor())
                  Image($r('sys.media.ohos_ic_public_arrow_right'))
                    .width(18).height(18).fillColor(this.secondaryColor()).margin({ left: 4 })
                }
                .alignItems(VerticalAlign.Center)
                .onClick(() => { this.setMenuVisible(MENU_FETCH); })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              this.divider()

              Row() {
                Column() {
                  Text(t('settings_avif_title')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_avif_desc'))
                    .fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor())
                    .margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.avifProxyEnabled, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
                  .accessibilityText(t('settings_avif_title'))
                  .onChange((value: boolean) => {
                    this.avifProxyEnabled = value;
                    settingsStore.setAvifProxyEnabled(value);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })

              this.divider()

              Row() {
                Column() {
                  Text(t('settings_filter_rules_title')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_filter_rules_desc')).fontFamily(this.appFont())
                    .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Image($r('sys.media.ohos_ic_public_arrow_right'))
                  .width(18).height(18).fillColor(this.secondaryColor())
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .onClick(() => { this.setFilterRulesVisible(true); })

              this.divider()

              Row() {
                Column() {
                  Text(t('settings_allow_private_title')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_allow_private_desc')).fontFamily(this.appFont())
                    .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.allowPrivateFeedHosts, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
                  .accessibilityText(t('settings_allow_private_title'))
                  .onChange((value: boolean) => {
                    this.allowPrivateFeedHosts = value;
                    settingsStore.setAllowPrivateFeedHosts(value);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            Text(t('settings_section_cache')).fontFamily(this.appFont()).fontSize(this.fs(14)).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })
            Column() {
              Row() {
                Column() {
                  Text(t('settings_clear_cache')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text(t('settings_clear_cache_desc')).fontFamily(this.appFont())
                    .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Row() {
                  Image($r('sys.media.ohos_ic_public_arrow_right'))
                    .width(18).height(18).fillColor(this.secondaryColor())
                }
                .alignItems(VerticalAlign.Center)
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              // The whole row opens the menu: an 18px arrow alone is too small
              // a tap target and made the item appear unresponsive.
              .onClick(() => { this.setMenuVisible(MENU_CACHE); })
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            Column() {
              Text(t('settings_about')).fontFamily(this.appFont()).fontSize(this.fs(15)).fontWeight(FontWeight.Medium).fontColor(this.textColor())
              Text(`ReadRss · ${this.versionLabel}`).fontFamily(this.appFont())
                .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 10 })
              Text('This version is a hard fork of Android ReadYou version.')
                .fontFamily(this.appFont())
                .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 6 })
            }
            .width('100%')
            .padding(16)
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)
            .margin({ top: 24 })
          }
          .width('100%')
          .padding({ left: 12, right: 12, bottom: 48 + this.bottomInset })
        }
        .width('100%')
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))

      }
      .width('100%')
      .height('100%')
      // The modal lives on the CONTENT Stack (not on HdsNavDestination): a
      // destination-level content cover makes the HDS title bar treat itself
      // as covered and cross-fades the material under the back button. The
      // cover is still full-screen (app-top layer) and dims the bars.
      .bindContentCover(
        this.openMenu !== MENU_NONE || this.confirmingClearArticles || this.showFilterRules,
        this.menuCover(),
        {
          backgroundColor: Color.Transparent,
          transition: TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.EaseInOut }),
          onWillDismiss: (action: DismissContentCoverAction) => {
            if (this.confirmingClearArticles) {
              this.setConfirmingClearArticles(false);
            } else if (this.showFilterRules) {
              this.setFilterRulesVisible(false);
            } else {
              this.setMenuVisible(MENU_NONE);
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
