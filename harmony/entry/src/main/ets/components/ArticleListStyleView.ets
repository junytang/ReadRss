import { HdsNavDestination } from '@kit.UIDesignKit';
import { navDestinationTitleBar } from '../common/NavTitleBar';
import { HeaderTitleRow } from './HeaderTitleRow';
import {
  uiFontSize, uiFont, themeBackgroundColor, themeDividerColor, themePrimaryColor,
  themeSecondaryColor, themeSelectedBgColor, themeSurfaceColor, themeTextColor,
} from '../common/UiKit';
import { goBack, openFontPicker } from '../common/NavigationService';
import { settingsStore } from '../data/SettingsStore';
import { t } from '../common/I18n';
import { Article } from '../model/Models';
import { ArticleRowView } from './ArticleRowView';
import {
  DESC_LONG, DESC_NONE, DESC_SHORT,
  SWIPE_NONE, SWIPE_TOGGLE_READ, SWIPE_TOGGLE_STARRED,
} from '../common/Constants';

/** Appearance settings for article list rows, with a live preview on top. */
@Component
export struct ArticleListStyleView {
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('topInset') topInset: number = 0;
  @StorageProp('bottomInset') bottomInset: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('fontScale') fontScale: number = 1;
  // Scale fixed UI font sizes with the system font size setting.
  private fs(size: number): number { return uiFontSize(size, this.fontScale); }
  @StorageProp('articleFontFamily') @Watch('onFontChanged') fontKeyProp: string = 'sans-serif';
  // Read from the same AppStorage keys as the real article rows, so the preview
  // can never drift from what the list actually renders.
  @StorageProp('articleTitleFontSize') titleSize: number = 17;
  @StorageProp('articleSummaryFontSize') summarySize: number = 15;
  @StorageProp('articleMetaFontSize') metaSize: number = 13;
  @State fontKey: string = 'sans-serif';
  // Article-list behavior settings. Kept as local @State so taps always update
  // the controls/preview immediately; setters persist + publish to AppStorage
  // for the article list. Initialized from the store in aboutToAppear.
  @State sortEarliest: boolean = false;
  @State swipeStart: number = SWIPE_TOGGLE_STARRED;
  @State swipeEnd: number = SWIPE_TOGGLE_READ;
  @State showFeedIcon: boolean = true;
  @State showFeedName: boolean = true;
  @State showArticleImage: boolean = false;
  @State descLength: number = DESC_LONG;

  aboutToAppear(): void {
    this.fontKey = settingsStore.get().articleFontFamily;
    const s = settingsStore.get();
    this.sortEarliest = s.sortUnreadEarliest;
    this.swipeStart = s.swipeStartAction;
    this.swipeEnd = s.swipeEndAction;
    this.showFeedIcon = s.showFeedIcon;
    this.showFeedName = s.showFeedName;
    this.showArticleImage = s.showArticleImage;
    this.descLength = s.articleDescLength;
  }

  onFontChanged(): void {
    this.fontKey = this.fontKeyProp;
  }

  /** UI chrome follows the system-wide font selection. */
  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
  }

  private fontLabel(): string {
    if (this.fontKey === 'serif') return t('font_serif');
    if (this.fontKey === 'monospace') return t('font_monospace');
    if (this.fontKey === 'custom') {
      const name: string = settingsStore.get().customFontName;
      return name.length > 0 ? name : t('font_custom');
    }
    return t('font_system_default');
  }

  /** Fixed preview: reuses the exact same row component as the real list, so
   *  the preview can never drift from what the article list renders. */
  @Builder
  previewRow(): void {
    ArticleRowView({
      article: {
        id: 'preview', feedId: 'preview', feedTitle: t('list_preview_feed'),
        title: t('list_preview_title'),
        author: '', link: '',
        summary: t('list_preview_summary'),
        content: '', fullContent: '', imageUrl: 'preview',
        publishedAt: 0, isRead: false, isStarred: false,
      } as Article,
      dateTextOverride: '11-21',
      preview: true,
    })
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

  /** Icon resource for a swipe action (Android icon-based options). */
  private swipeIcon(action: number): Resource {
    if (action === SWIPE_TOGGLE_READ) {
      return $r('app.media.ic_mark_read');
    }
    if (action === SWIPE_TOGGLE_STARRED) {
      return $r('app.media.ic_filter_star');
    }
    return $r('app.media.ic_filter_all');
  }

  private swipeLabel(action: number): string {
    if (action === SWIPE_TOGGLE_READ) return t('list_swipe_toggle_read_label');
    if (action === SWIPE_TOGGLE_STARRED) return t('list_swipe_toggle_star_label');
    return t('list_swipe_none_label');
  }

  private descLabel(): string {
    if (this.descLength === DESC_NONE) return t('list_desc_hidden');
    if (this.descLength === DESC_LONG) return t('list_desc_long');
    return t('list_desc_short');
  }

  private sortLabel(): string {
    return this.sortEarliest ? t('list_sort_earliest_first') : t('list_sort_newest_first');
  }

  /** Surface used for the option buttons (a subtle raised chip). */
  private chipColor(selected: boolean): string {
    if (selected) return themeSelectedBgColor(this.themeIndex, this.darkMode);
    return themeDividerColor(this.themeIndex, this.darkMode);
  }

  private chipText(selected: boolean): string {
    return selected ? themePrimaryColor(this.themeIndex, this.darkMode) : this.secondaryColor();
  }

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

  /** Pushed-page header hosted by HdsNavDestination.titleBar so its buttons
   *  get the system 沉浸光感 material (unavailable in the content area). */
  @Builder
  navTitleContent(): void {
    HeaderTitleRow({
      leadingIcon: $r('app.media.ic_back'),
      headerTitle: t('list_style_title'),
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

        // Fixed preview: stays visible and live-updates while settings scroll below.
        Column() {
          Text(t('common_preview')).fontSize(this.fs(14)).fontFamily(this.appFont()).fontColor(this.secondaryColor())
            .width('100%').textAlign(TextAlign.Start)
            .padding({ left: 16, bottom: 8})
            .margin({ top: 16 })
          this.previewRow()
        }
        .width('100%')
        // Match the Scroll content's left/right 12 so the preview card and its
        // "预览" label line up with 字号与字体 and the setting cards below.
        .padding({ left: 12, right: 12, top: 4, bottom: 8 })

        Scroll() {
          Column() {
            Text(t('list_style_fonts_section')).fontSize(this.fs(14)).fontFamily(this.appFont()).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start)
              .padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })

            // Grouped card with dividers between rows.
            Column() {
              // Label + slider + value all on one row.
              Row() {
                Text(t('list_style_title_size')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor()).width(96 * this.fontScale).maxLines(1)
                Slider({ value: this.titleSize, min: 12, max: 26, step: 1, style: SliderStyle.OutSet })
                  .selectedColor(this.controlColor()).blockColor(this.controlColor())
                  .layoutWeight(1)
                  .margin({ left: 12, right: 12 })
                  .onChange((value: number) => {
                    this.titleSize = value;
                    settingsStore.setArticleTitleFontSize(value);
                  })
                Text(`${this.titleSize}`).fontSize(this.fs(13)).fontFamily(this.appFont()).fontColor(this.secondaryColor()).width(24)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .alignItems(VerticalAlign.Center)

              this.divider()

              Row() {
                Text(t('list_style_summary_size')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor()).width(96 * this.fontScale).maxLines(1)
                Slider({ value: this.summarySize, min: 11, max: 24, step: 1, style: SliderStyle.OutSet })
                  .selectedColor(this.controlColor()).blockColor(this.controlColor())
                  .layoutWeight(1)
                  .margin({ left: 12, right: 12 })
                  .onChange((value: number) => {
                    this.summarySize = value;
                    settingsStore.setArticleSummaryFontSize(value);
                  })
                Text(`${this.summarySize}`).fontSize(this.fs(13)).fontFamily(this.appFont()).fontColor(this.secondaryColor()).width(24)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .alignItems(VerticalAlign.Center)

              this.divider()

              Row() {
                Text(t('list_style_meta_size')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor())
                  .width(96 * this.fontScale).maxLines(1)
                Slider({ value: this.metaSize, min: 10, max: 20, step: 1, style: SliderStyle.OutSet })
                  .selectedColor(this.controlColor()).blockColor(this.controlColor())
                  .layoutWeight(1)
                  .margin({ left: 12, right: 12 })
                  .onChange((value: number) => {
                    this.metaSize = value;
                    settingsStore.setArticleMetaFontSize(value);
                  })
                Text(`${this.metaSize}`).fontSize(this.fs(13)).fontFamily(this.appFont()).fontColor(this.secondaryColor()).width(24)
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 10, bottom: 10 })
              .alignItems(VerticalAlign.Center)

              this.divider()

              Row() {
                Column() {
                  Text(t('font_title')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor())
                  Text(this.fontLabel()).fontSize(this.fs(13)).fontFamily(this.appFont()).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Image($r('sys.media.ohos_ic_public_arrow_right'))
                  .width(18).height(18).fillColor(this.secondaryColor())
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .onClick(() => openFontPicker('article'))
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            Text(t('list_style_sort_section')).fontSize(this.fs(14)).fontFamily(this.appFont()).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start)
              .padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })

            Column() {
              // Display toggles.
              Row() {
                Text(t('list_style_show_feed_icon')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor()).layoutWeight(1)
                Toggle({ isOn: this.showFeedIcon, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
                  .onChange((value: boolean) => {
                    this.showFeedIcon = value;
                    settingsStore.setShowFeedIcon(value);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })

              this.divider()

              Row() {
                Text(t('list_style_show_feed_name')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor()).layoutWeight(1)
                Toggle({ isOn: this.showFeedName, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
                  .onChange((value: boolean) => {
                    this.showFeedName = value;
                    settingsStore.setShowFeedName(value);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })

              this.divider()

              Row() {
                Text(t('list_style_show_image')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor()).layoutWeight(1)
                Toggle({ isOn: this.showArticleImage, type: ToggleType.Switch })
                  .selectedColor(this.controlColor()).switchPointColor('#FFFFFF')
                  .onChange((value: boolean) => {
                    this.showArticleImage = value;
                    settingsStore.setShowArticleImage(value);
                  })
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })

              this.divider()

              // Summary length — options inlined so @State drives the selected chip.
              Row() {
                Column() {
                  Text(t('list_style_summary_length')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor())
                  Text(this.descLabel()).fontSize(this.fs(13)).fontFamily(this.appFont()).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Row() {
                  ForEach([DESC_NONE, DESC_SHORT, DESC_LONG], (value: number, idx: number) => {
                    Text(value === DESC_NONE ? t('list_desc_none')
                        : (value === DESC_SHORT ? t('list_desc_short_chip') : t('list_desc_long_chip')))
                      .fontSize(this.fs(15))
                      .fontFamily(this.appFont())
                      .fontColor(this.chipText(this.descLength === value))
                      .width(44).height(44)
                      .textAlign(TextAlign.Center)
                      .backgroundColor(this.chipColor(this.descLength === value))
                      .borderRadius(12)
                      .margin({ left: idx === 0 ? 0 : 8 })
                      .onClick(() => {
                        this.descLength = value;
                        settingsStore.setArticleDescLength(value);
                      })
                  })
                }
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })

              this.divider()

              // Unread sort — moved to right after summary length.
              Row() {
                Column() {
                  Text(t('list_style_unread_sort')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor())
                  Text(this.sortLabel()).fontSize(this.fs(13)).fontFamily(this.appFont()).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Row() {
                  ForEach([false, true], (earliest: boolean, idx: number) => {
                    Text(earliest ? t('list_sort_earliest_chip') : t('list_sort_newest_chip'))
                      .fontSize(this.fs(15))
                      .fontFamily(this.appFont())
                      .fontColor(this.chipText(this.sortEarliest === earliest))
                      .width(52).height(44)
                      .textAlign(TextAlign.Center)
                      .backgroundColor(this.chipColor(this.sortEarliest === earliest))
                      .borderRadius(12)
                      .margin({ left: idx === 0 ? 0 : 8 })
                      .onClick(() => {
                        this.sortEarliest = earliest;
                        settingsStore.setSortUnreadEarliest(earliest);
                      })
                  })
                }
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            Text(t('list_style_swipe_section')).fontSize(this.fs(14)).fontFamily(this.appFont()).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start)
              .padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })

            Column() {
              Row() {
                Column() {
                  Text(t('list_style_swipe_right')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor())
                  Text(this.swipeLabel(this.swipeStart)).fontSize(this.fs(13)).fontFamily(this.appFont()).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                // Icon chips, inlined so @State drives the selected state.
                Row() {
                  ForEach([SWIPE_NONE, SWIPE_TOGGLE_READ, SWIPE_TOGGLE_STARRED], (value: number, idx: number) => {
                    Row() {
                      Image(this.swipeIcon(value))
                        .width(22).height(22)
                        .fillColor(this.chipText(this.swipeStart === value))
                    }
                    .width(44).height(44)
                    .justifyContent(FlexAlign.Center)
                    .backgroundColor(this.chipColor(this.swipeStart === value))
                    .borderRadius(12)
                    .margin({ left: idx === 0 ? 0 : 8 })
                    .onClick(() => {
                      this.swipeStart = value;
                      settingsStore.setSwipeStartAction(value);
                    })
                  })
                }
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })

              this.divider()

              Row() {
                Column() {
                  Text(t('list_style_swipe_left')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor())
                  Text(this.swipeLabel(this.swipeEnd)).fontSize(this.fs(13)).fontFamily(this.appFont()).fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Row() {
                  ForEach([SWIPE_NONE, SWIPE_TOGGLE_READ, SWIPE_TOGGLE_STARRED], (value: number, idx: number) => {
                    Row() {
                      Image(this.swipeIcon(value))
                        .width(22).height(22)
                        .fillColor(this.chipText(this.swipeEnd === value))
                    }
                    .width(44).height(44)
                    .justifyContent(FlexAlign.Center)
                    .backgroundColor(this.chipColor(this.swipeEnd === value))
                    .borderRadius(12)
                    .margin({ left: idx === 0 ? 0 : 8 })
                    .onClick(() => {
                      this.swipeEnd = value;
                      settingsStore.setSwipeEndAction(value);
                    })
                  })
                }
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 12, bottom: 12 })
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)
          }
          .width('100%')
          .constraintSize({ minHeight: '100%' })
          .alignItems(HorizontalAlign.Start)
          .padding({ left: 12, right: 12, bottom: 48 + this.bottomInset })
        }
        .width('100%')
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')
      .alignItems(HorizontalAlign.Start)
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
