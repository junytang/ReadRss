import { HdsNavDestination } from '@kit.UIDesignKit';
import { navDestinationTitleBar } from '../common/NavTitleBar';
import { HeaderTitleRow } from './HeaderTitleRow';
import { FeedSuggestion, SUGGESTED_FEEDS } from '../common/Constants';
import { rssRepository } from '../rss/RssRepository';
import { goBack } from '../common/NavigationService';
import {
  uiFontSize, uiFont, themeBackgroundColor, themeOnPrimaryColor, themePrimaryColor,
  themeSecondaryColor, themeSurfaceColor, themeTextColor,
} from '../common/UiKit';
import { ToastUtil } from '../common/ToastUtil';
import { t } from '../common/I18n';
import { DANGER_COLOR } from '../common/ThemePalette';

/** Add-subscription screen: URL entry plus a few suggested feeds. */
@Component
export struct SubscribeView {
  @StorageProp('fontScale') uiFontScale: number = 1;
  // Scale fixed UI font sizes with the system font size setting.
  private fs(size: number): number { return uiFontSize(size, this.uiFontScale); }

  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('topInset') topInset: number = 0;
  @State url: string = '';
  @State isSubmitting: boolean = false;
  @State errorMessage: string = '';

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

  private async submit(url: string): Promise<void> {
    if (url.trim().length === 0 || this.isSubmitting) {
      return;
    }
    this.isSubmitting = true;
    this.errorMessage = '';
    try {
      await rssRepository.subscribe(url);
      ToastUtil.show(this.getUIContext(), t('feed_subscribe_success'));
      goBack();
    } catch (error) {
      this.errorMessage = t('feed_subscribe_failed_prefix') + (error as Error).message;
    } finally {
      this.isSubmitting = false;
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
      headerTitle: t('feed_subscribe_title'),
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

        Column() {
          Text(t('feed_subscribe_page_url_label')).fontFamily(this.appFont())
            .fontSize(this.fs(14))
            .fontColor(this.secondaryColor())
            .alignSelf(ItemAlign.Start)

          TextInput({ placeholder: 'https://example.com/feed.xml' })
            .width('100%')
            .height(46)
            .margin({ top: 10 })
            .fontSize(this.fs(15))
            .fontFamily(this.appFont())
            .backgroundColor(this.surfaceColor())
            .fontColor(this.textColor())
            .placeholderColor(this.secondaryColor())
            .caretColor(this.primaryColor())
            .onChange((value: string) => {
              this.url = value;
            })

          if (this.errorMessage.length > 0) {
            Text(this.errorMessage).fontFamily(this.appFont())
              .fontSize(this.fs(13))
              .fontColor(DANGER_COLOR)
              .margin({ top: 10 })
              .alignSelf(ItemAlign.Start)
          }

          Button(this.isSubmitting ? t('feed_subscribe_loading') : t('feed_subscribe_action'))
            .fontFamily(this.appFont())
            .fontSize(this.fs(15))
            .width('100%')
            .height(44)
            .margin({ top: 20 })
            .backgroundColor(this.primaryColor())
            .fontColor(themeOnPrimaryColor(this.darkMode))
            .enabled(!this.isSubmitting)
            .onClick(() => this.submit(this.url))

          Text(t('feed_subscribe_recommended')).fontFamily(this.appFont())
            .fontSize(this.fs(14))
            .fontColor(this.secondaryColor())
            .margin({ top: 32, bottom: 8 })
            .alignSelf(ItemAlign.Start)

          ForEach(SUGGESTED_FEEDS, (suggestion: FeedSuggestion) => {
            Row() {
              Column() {
                Text(t(suggestion.titleKey)).fontFamily(this.appFont())
                  .fontSize(this.fs(15))
                  .fontColor(this.textColor())
                Text(suggestion.url).fontFamily(this.appFont())
                  .fontSize(this.fs(11))
                  .fontColor(this.secondaryColor())
                  .margin({ top: 3 })
              }
              .layoutWeight(1)
              .alignItems(HorizontalAlign.Start)
              Text('→').fontFamily(this.appFont()).fontSize(this.fs(18)).fontColor(this.primaryColor())
            }
            .width('100%')
            .padding({ top: 12, bottom: 12 })
            .onClick(() => {
              this.url = suggestion.url;
              this.submit(suggestion.url);
            })
          })
        }
        .width('100%')
        .padding({ left: 20, right: 20, top: 12 })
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
