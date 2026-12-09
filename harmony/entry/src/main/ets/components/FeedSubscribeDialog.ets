import { FeedGroup } from '../model/Models';
import { rssRepository } from '../rss/RssRepository';

import { ToastUtil } from '../common/ToastUtil';
import { GroupPickerView } from './GroupPickerView';
import {
  SCRIM_COLOR,
} from '../common/ThemePalette';
import { uiFontSize, uiFont, themePrimaryColor, themeSecondaryColor, themeSurfaceColor, themeTextColor, dialogFailMessage } from '../common/UiKit';

/** Centered "add subscription" dialog, styled after FeedEditDialog: optional
 *  name, required feed URL, single-choice group list (GroupPickerView) and a
 *  subscribe action. Works for every protocol — Fever (no server-side
 *  subscribe endpoint) falls back to a local fetch+parse. The host mounts it
 *  conditionally inside animateTo(); onClose/onSubscribed must clear the
 *  mounting state (wrapped in animateTo too) so the exit transition runs. */
@Component
export struct FeedSubscribeDialog {
  groups: FeedGroup[] = [];
  onSubscribed: () => void = () => {};
  onClose: () => void = () => {};
  @State name: string = '';
  @State url: string = '';
  @State selectedGroupId: string = '';
  @State subscribing: boolean = false;
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('topInset') topInset: number = 0;
  @StorageProp('fontScale') uiFontScale: number = 1;

  private fs(size: number): number { return uiFontSize(size, this.uiFontScale); }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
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

  private primaryColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  private async subscribe(): Promise<void> {
    if (this.subscribing) {
      return;
    }
    const url: string = this.url.trim();
    if (url.length === 0) {
      ToastUtil.show(this.getUIContext(), '地址不能为空');
      return;
    }
    const name: string = this.name.trim();
    this.subscribing = true;
    try {
      await rssRepository.subscribe(
        url,
        name.length > 0 ? name : undefined,
        this.selectedGroupId.length > 0 ? this.selectedGroupId : undefined
      );
      ToastUtil.show(this.getUIContext(), '订阅成功');
      this.onSubscribed();
    } catch (error) {
      ToastUtil.show(this.getUIContext(), dialogFailMessage('订阅失败：', error as Error));
    } finally {
      this.subscribing = false;
    }
  }

  @Builder
  dialogCard(): void {
    Column() {
      Row() {
        Text('添加订阅').fontFamily(this.appFont())
          .fontSize(this.fs(17))
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textColor())
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text('✕').fontFamily(this.appFont())
          .fontSize(this.fs(18))
          .fontColor(this.secondaryColor())
          .padding({ left: 4, right: 4 })
          .onClick(() => { this.onClose(); })
      }
      .width('100%')

      Text('名称').fontFamily(this.appFont())
        .fontSize(this.fs(14))
        .fontColor(this.secondaryColor())
        .margin({ top: 16, bottom: 4 })
        .alignSelf(ItemAlign.Start)

      TextInput({ text: this.name, placeholder: '订阅源名称（选填）' })
        .width('100%')
        .height(46)
        .fontSize(this.fs(15))
        .fontFamily(this.appFont())
        .backgroundColor(this.surfaceColor())
        .fontColor(this.textColor())
        .placeholderColor(this.secondaryColor())
        .placeholderFont({ size: this.fs(15) })
        .caretColor(this.primaryColor())
        .onChange((value: string) => {
          this.name = value;
        })

      Text('订阅地址').fontFamily(this.appFont())
        .fontSize(this.fs(14))
        .fontColor(this.secondaryColor())
        .margin({ top: 14, bottom: 4 })
        .alignSelf(ItemAlign.Start)

      TextInput({ text: this.url, placeholder: 'https://example.com/feed.xml' })
        .width('100%')
        .height(46)
        .fontSize(this.fs(15))
        .fontFamily(this.appFont())
        .backgroundColor(this.surfaceColor())
        .fontColor(this.textColor())
        .placeholderColor(this.secondaryColor())
        .placeholderFont({ size: this.fs(15) })
        .caretColor(this.primaryColor())
        .enterKeyType(EnterKeyType.Done)
        .onChange((value: string) => {
          this.url = value;
        })
        .onSubmit(() => {
          this.subscribe();
        })

      Text('分组').fontFamily(this.appFont())
        .fontSize(this.fs(14))
        .fontColor(this.secondaryColor())
        .margin({ top: 14, bottom: 4 })
        .alignSelf(ItemAlign.Start)

      GroupPickerView({
        groups: this.groups,
        selectedGroupId: this.selectedGroupId,
      })

      Button('订阅', { type: ButtonType.Normal })
        .fontFamily(this.appFont())
        .fontSize(this.fs(15))
        .fontColor(Color.White)
        .backgroundColor(this.primaryColor())
        .borderRadius(12)
        .height(42)
        .width('100%')
        .margin({ top: 16 })
        .enabled(!this.subscribing)
        .onClick(() => {
          this.subscribe();
        })
    }
    .width('82%')
    .padding(16)
    .backgroundColor(this.surfaceColor())
    .borderRadius(16)
    // The host stack starts below the status bar, so its geometric center
    // sits topInset/2 below the physical screen center (see CenterMenuView).
    .offset({ y: -this.topInset / 2 })
    // Only .transition() (no .animation()): the host's animateTo() supplies the
    // animation for both enter and exit; a local .animation() would double it.
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.92, y: 0.92 })))
  }

  build() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(SCRIM_COLOR)
        .transition(TransitionEffect.OPACITY)
        .animation({ duration: 220, curve: Curve.EaseInOut })
        .onClick(() => { this.onClose(); })

      this.dialogCard()
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
  }
}
