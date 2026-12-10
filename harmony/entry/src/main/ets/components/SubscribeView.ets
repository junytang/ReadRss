import { HdsNavDestination } from '@kit.UIDesignKit';
import { FeedSuggestion, SUGGESTED_FEEDS } from '../common/Constants';
import { rssRepository } from '../rss/RssRepository';
import { goBack } from '../common/NavigationService';
import {
  uiFontSize, uiFont, themeBackgroundColor, themeOnPrimaryColor, themePrimaryColor,
  themeSecondaryColor, themeSurfaceColor, themeTextColor,
} from '../common/UiKit';
import { ToastUtil } from '../common/ToastUtil';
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
      ToastUtil.show(this.getUIContext(), '订阅成功');
      goBack();
    } catch (error) {
      this.errorMessage = `订阅失败：${(error as Error).message}`;
    } finally {
      this.isSubmitting = false;
    }
  }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
  }

  build() {
    HdsNavDestination() {
      Column() {
        Row() {
          Button() {
            Image($r('app.media.ic_back'))
              .width(19)
              .height(19)
              .fillColor(this.primaryColor())
          }
          .type(ButtonType.Circle)
          .width(38)
          .height(38)
          .backgroundColor(this.surfaceColor())
          .margin({ right: 8 })
          .onClick(() => goBack())
          Text('添加订阅').fontFamily(this.appFont())
            .fontSize(this.fs(19))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.textColor())
        }
        .width('100%')
        .padding({ left: 12, right: 16, top: this.topInset + 14, bottom: 20 })

        Column() {
          Text('RSS / Atom 地址').fontFamily(this.appFont())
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

          Button(this.isSubmitting ? '正在抓取…' : '订阅')
            .fontFamily(this.appFont())
            .fontSize(this.fs(15))
            .width('100%')
            .height(44)
            .margin({ top: 20 })
            .backgroundColor(this.primaryColor())
            .fontColor(themeOnPrimaryColor(this.darkMode))
            .enabled(!this.isSubmitting)
            .onClick(() => this.submit(this.url))

          Text('推荐订阅').fontFamily(this.appFont())
            .fontSize(this.fs(14))
            .fontColor(this.secondaryColor())
            .margin({ top: 32, bottom: 8 })
            .alignSelf(ItemAlign.Start)

          ForEach(SUGGESTED_FEEDS, (suggestion: FeedSuggestion) => {
            Row() {
              Column() {
                Text(suggestion.title).fontFamily(this.appFont())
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
        .padding({ left: 20, right: 20 })
        .layoutWeight(1)
      }
      .width('100%')
      .height('100%')
      .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
    }
    .hideTitleBar(true)
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
  }
}
