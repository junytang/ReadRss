import { settingsStore } from '../data/SettingsStore';
import { rssRepository } from '../rss/RssRepository';
import {
  goBack, openAccounts, openArticleListStyle, openReaderStyle, openSystemStyle,
} from '../common/NavigationService';
import {
  uiFontSize, uiFont, themeBackgroundColor, themeDividerColor, themePrimaryColor,
  themeSecondaryColor, themeSurfaceColor, themeTextColor,
} from '../common/UiKit';
import { bundleManager } from '@kit.AbilityKit';
import { Logger } from '../common/Logger';
import { ToastUtil } from '../common/ToastUtil';
import { DANGER_COLOR, SCRIM_COLOR } from '../common/ThemePalette';
import { CenterMenuView, CenterMenuItem } from './CenterMenuView';

/** Which centered popup menu is open on the settings page ('' = none). */
const MENU_NONE: string = '';
const MENU_FETCH: string = 'fetch';
const MENU_KEEP: string = 'keep';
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
  @State keepArticleDays: number = 30;
  @State fetchBatchSize: number = 100;
  @State versionLabel: string = 'v1.0.0';
  @State openMenu: string = MENU_NONE;
  @State confirmingClearArticles: boolean = false;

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
    this.keepArticleDays = settings.keepArticleDays;
    this.fetchBatchSize = settings.fetchBatchSize;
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
      items.push(new CenterMenuItem(`${size} 条`, undefined, undefined, () => {
        this.fetchBatchSize = size;
        settingsStore.setFetchBatchSize(size);
      }));
    }
    return items;
  }

  private keepDaysMenuItems(): CenterMenuItem[] {
    const items: CenterMenuItem[] = [];
    const values: number[] = [7, 14, 30, 90];
    const labels: string[] = ['1 周', '2 周', '1 月', '3 月'];
    for (let i: number = 0; i < values.length; i++) {
      const days: number = values[i];
      items.push(new CenterMenuItem(labels[i], undefined, undefined, () => {
        this.keepArticleDays = days;
        settingsStore.setKeepArticleDays(days);
      }));
    }
    return items;
  }

  private clearCacheMenuItems(): CenterMenuItem[] {
    const items: CenterMenuItem[] = [];
    items.push(new CenterMenuItem('清除本账号全文缓存', undefined, undefined, async () => {
      await rssRepository.clearFullContentCache();
      ToastUtil.show(this.getUIContext(), '本账号全文缓存已清除');
    }));
    items.push(new CenterMenuItem('清除本账号所有文章', undefined, undefined, () => {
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
      ToastUtil.show(this.getUIContext(), `已清除本账号 ${count} 篇文章`);
    } catch (error) {
      ToastUtil.show(this.getUIContext(), (error as Error).message);
    }
  }

  private openMenuItems(): CenterMenuItem[] {
    if (this.openMenu === MENU_FETCH) {
      return this.fetchBatchMenuItems();
    }
    if (this.openMenu === MENU_KEEP) {
      return this.keepDaysMenuItems();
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

  private keepDaysLabel(): string {
    if (this.keepArticleDays === 7) return '1 周';
    if (this.keepArticleDays === 14) return '2 周';
    if (this.keepArticleDays === 30) return '1 月';
    if (this.keepArticleDays === 90) return '3 月';
    return `${this.keepArticleDays}天`;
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

  /** In-app second confirmation for "清除本账号所有文章" — same layout as the
   *  FeedEditDialog unsubscribe confirm and the AccountsView delete confirm:
   *  scrim + 82% card + -topInset/2 + 220ms, appFont/fs everywhere, the
   *  destructive action tinted DANGER_COLOR. */
  @Builder
  confirmClearArticlesCard(): void {
    Column() {
      Text('清除所有文章').fontFamily(this.appFont())
        .fontSize(this.fs(18))
        .fontWeight(FontWeight.Medium)
        .fontColor(this.textColor())
      Text('清除当前账号的本地文章并重置其同步游标？下次下拉刷新将重新下载该账号的内容。')
        .fontFamily(this.appFont())
        .fontSize(this.fs(14))
        .fontColor(this.secondaryColor())
        .margin({ top: 12 })
      Row() {
        Text('取消').fontFamily(this.appFont())
          .fontSize(this.fs(15))
          .fontColor(this.secondaryColor())
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .onClick(() => { this.setConfirmingClearArticles(false); })
        Text('清除').fontFamily(this.appFont())
          .fontSize(this.fs(15))
          .fontColor(DANGER_COLOR)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.setConfirmingClearArticles(false);
            this.doClearArticles();
          })
      }
      .width('100%')
      .margin({ top: 24 })
    }
    .width('82%')
    .padding(24)
    .backgroundColor(this.surfaceColor())
    .borderRadius(16)
    .offset({ y: -this.topInset / 2 })
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.92, y: 0.92 })))
  }

  build() {
    NavDestination() {
      Stack() {
        Column() {
        Row() {
          Button() {
            Image($r('app.media.ic_back'))
              .width(19)
              .height(19)
              .fillColor(this.controlColor())
          }
          .type(ButtonType.Circle)
          .width(38)
          .height(38)
          .backgroundColor(this.surfaceColor())
          .margin({ right: 8 })
          .onClick(() => goBack())
          Text('设置').fontFamily(this.appFont())
            .fontSize(this.fs(19))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.textColor())
        }
        .width('100%')
        .padding({ left: 12, right: 16, top: 14, bottom: 20 })

        Scroll() {
          Column() {
            Text('账号').fontFamily(this.appFont()).fontSize(this.fs(14)).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 16 })
            Column() {
              Row() {
                Column() {
                  Text('账号管理').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  // Text('本地 / Google Reader / FreshRSS / Miniflux / Fever').fontFamily(this.appFont())
                  Text('Google Reader / FreshRSS / Miniflux / Fever').fontFamily(this.appFont())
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

            Text('外观').fontFamily(this.appFont()).fontSize(this.fs(14)).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })
            Column() {
              Row() {
                Column() {
                  Text('系统').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text('系统字号、字体与深色模式').fontFamily(this.appFont())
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
                  Text('文章列表').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text('标题、摘要、元信息的字号与字体').fontFamily(this.appFont())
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
                  Text('全文阅读').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text('正文字号、页边距、行距与字体').fontFamily(this.appFont())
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

            Text('阅读').fontFamily(this.appFont()).fontSize(this.fs(14)).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })
            Column() {
              Row() {
                Column() {
                  Text('启动时同步').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text('打开应用时自动刷新订阅').fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.syncOnLaunch, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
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
                  Text('打开文章即标已读').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text('进入阅读页后标记为已读').fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.markReadOnOpen, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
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
                  Text('滚动标记已读').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text('滚动出屏幕的文章自动标为已读').fontFamily(this.appFont())
                    .fontSize(this.fs(13)).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Toggle({ isOn: this.markReadOnScroll, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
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
                  Text('每次拉取条数').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text('同步时每批拉取并入库的文章数量')
                    .fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor())
                    .margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Row() {
                  Text(`${this.fetchBatchSize} 条`).fontFamily(this.appFont())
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
                  Text('保留文章时间').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text('清理超过该时间的文章')
                    .fontFamily(this.appFont()).fontSize(this.fs(13)).fontColor(this.secondaryColor())
                    .margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Row() {
                  Text(this.keepDaysLabel()).fontFamily(this.appFont())
                    .fontSize(this.fs(15)).fontColor(this.secondaryColor())
                  Image($r('sys.media.ohos_ic_public_arrow_right'))
                    .width(18).height(18).fillColor(this.secondaryColor()).margin({ left: 4 })
                }
                .alignItems(VerticalAlign.Center)
                .onClick(() => { this.setMenuVisible(MENU_KEEP); })
              }
              .width('100%')
              .alignItems(VerticalAlign.Center)
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            Text('缓存').fontFamily(this.appFont()).fontSize(this.fs(14)).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })
            Column() {
              Row() {
                Column() {
                  Text('清除缓存').fontFamily(this.appFont()).fontSize(this.fs(15)).fontColor(this.textColor())
                  Text('清除全文缓存或所有文章').fontFamily(this.appFont())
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
              Text('关于').fontFamily(this.appFont()).fontSize(this.fs(15)).fontWeight(FontWeight.Medium).fontColor(this.textColor())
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

        if (this.openMenu !== MENU_NONE) {
          CenterMenuView({
            items: this.openMenuItems(),
            onDismiss: () => { this.setMenuVisible(MENU_NONE); },
          })
            .width('100%')
            .height('100%')
        }

        // Declared after the menu overlay so the confirmation stays on top.
        if (this.confirmingClearArticles) {
          Column()
            .width('100%')
            .height('100%')
            .backgroundColor(SCRIM_COLOR)
            .transition(TransitionEffect.OPACITY)
            .animation({ duration: 220, curve: Curve.EaseInOut })
            .onClick(() => { this.setConfirmingClearArticles(false); })

          this.confirmClearArticlesCard()
        }
      }
      .width('100%')
      .height('100%')
    }
    .hideTitleBar(true)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }
}
