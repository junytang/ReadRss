import { Feed, FeedGroup } from '../model/Models';
import { rssRepository } from '../rss/RssRepository';

import { FeedIcon } from '../common/FeedIcon';
import { ToastUtil } from '../common/ToastUtil';
import { GroupPickerView, GroupPickerOption } from './GroupPickerView';
import {
  SCRIM_COLOR, DANGER_COLOR,
} from '../common/ThemePalette';
import { uiFontSize, uiFont, themePrimaryColor, themeSecondaryColor, themeSurfaceColor, themeTextColor, dialogFailMessage } from '../common/UiKit';

/** Centered "edit subscription" dialog: feed identity header, rename input,
 *  single-choice group list (GroupPickerView), unsubscribe and save actions.
 *  Mirrors CenterMenuView's scrim/centering/transition pattern. The host
 *  mounts it conditionally inside animateTo(); onClose/onSaved/onDeleted must
 *  clear the mounting state (wrapped in animateTo too) so the exit transition
 *  runs. */
@Component
export struct FeedEditDialog {
  feed: Feed = {
    id: '', title: '', url: '', groupId: '', iconUrl: '',
    sortOrder: 0, unreadCount: 0, starredCount: 0,
  };
  groups: FeedGroup[] = [];
  onSaved: () => void = () => {};
  onDeleted: () => void = () => {};
  onClose: () => void = () => {};
  @State title: string = '';
  @State selectedGroupId: string = '';
  @State saving: boolean = false;
  @State deleting: boolean = false;
  @State confirmingUnsubscribe: boolean = false;
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('topInset') topInset: number = 0;
  @StorageProp('fontScale') uiFontScale: number = 1;

  aboutToAppear(): void {
    this.title = this.feed.title;
    this.selectedGroupId = this.feed.groupId;
  }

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

  /** "未分组" entry for a feed that currently sits outside every group — its
   *  groupId keeps the feed's own value so selecting it is a no-op move.
   *  Feeds already in a group only get real groups as targets: moving to an
   *  empty groupId would build broken GReader/Miniflux move requests. */
  private ungroupedOption(): GroupPickerOption | undefined {
    const inGroup: boolean = this.groups.some((group: FeedGroup): boolean => group.id === this.feed.groupId);
    return inGroup ? undefined : { key: 'g:ungrouped', name: '未分组', groupId: this.feed.groupId };
  }



  private async save(): Promise<void> {
    if (this.saving || this.deleting) {
      return;
    }
    const name: string = this.title.trim();
    if (name.length === 0) {
      ToastUtil.show(this.getUIContext(), '名称不能为空');
      return;
    }
    this.saving = true;
    try {
      await rssRepository.updateFeed(this.feed.id, name, this.selectedGroupId);
      ToastUtil.show(this.getUIContext(), '已保存');
      this.onSaved();
    } catch (error) {
      ToastUtil.show(this.getUIContext(), dialogFailMessage('保存失败：', error as Error));
    } finally {
      this.saving = false;
    }
  }

  private async unsubscribe(): Promise<void> {
    if (this.saving || this.deleting) {
      return;
    }
    this.deleting = true;
    try {
      await rssRepository.removeFeed(this.feed.id);
      ToastUtil.show(this.getUIContext(), '已取消订阅');
      this.onDeleted();
    } catch (error) {
      ToastUtil.show(this.getUIContext(), dialogFailMessage('取消订阅失败：', error as Error));
    } finally {
      this.deleting = false;
    }
  }

  /** Second confirmation for the destructive unsubscribe. Mount/unmount the
   *  confirm layer inside animateTo so its .transition() runs for BOTH enter
   *  and exit — same mounting contract the host applies to this dialog. */
  private setConfirmingUnsubscribe(visible: boolean): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.confirmingUnsubscribe = visible;
    });
  }

  @Builder
  dialogCard(): void {
    Column() {
      Row({ space: 12 }) {
        if (FeedIcon.src(this.feed.iconUrl).length > 0) {
          Image(FeedIcon.src(this.feed.iconUrl))
            .width(28).height(28).borderRadius(6)
        } else {
          Image($r('app.media.app_icon'))
            .width(28).height(28).borderRadius(6)
        }
        Column({ space: 2 }) {
          Text(this.feed.title).fontFamily(this.appFont())
            .fontSize(this.fs(15))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.textColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.feed.url).fontFamily(this.appFont())
            .fontSize(this.fs(13))
            .fontColor(this.secondaryColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      Text('✕').fontFamily(this.appFont())
        .fontSize(this.fs(18))
        .fontColor(this.secondaryColor())
        .padding({ left: 4, right: 4 })
        .onClick(() => { this.onClose(); })
      }
      .width('100%')

      Text('重命名').fontFamily(this.appFont())
        .fontSize(this.fs(14))
        .fontColor(this.secondaryColor())
        .margin({ top: 16, bottom: 4 })
        .alignSelf(ItemAlign.Start)

      TextInput({ text: this.title, placeholder: '订阅源名称' })
        .width('100%')
        .height(46)
        .margin({ top: 0 })
        .fontSize(this.fs(15))
        .fontFamily(this.appFont())
        .backgroundColor(this.surfaceColor())
        .fontColor(this.textColor())
        .placeholderColor(this.secondaryColor())
        .placeholderFont({ size: this.fs(15) })
        .caretColor(this.primaryColor())
        .onChange((value: string) => {
          this.title = value;
        })

      Text('分组').fontFamily(this.appFont())
        .fontSize(this.fs(14))
        .fontColor(this.secondaryColor())
        .margin({ top: 14, bottom: 4 })
        .alignSelf(ItemAlign.Start)

      GroupPickerView({
        groups: this.groups,
        destFeed: this.feed,
        extraOption: this.ungroupedOption(),
        selectedGroupId: this.selectedGroupId,
      })

      Row({ space: 12 }) {
        Button('取消订阅', { type: ButtonType.Normal })
          .fontFamily(this.appFont())
          .fontSize(this.fs(15))
          .fontColor(DANGER_COLOR)
          .backgroundColor(Color.Transparent)
          .borderRadius(12)
          .height(42)
          .layoutWeight(1)
          .enabled(!this.saving && !this.deleting)
          .onClick(() => {
            // Destructive: ask for a second confirmation before removing.
            this.setConfirmingUnsubscribe(true);
          })
        Button('保存', { type: ButtonType.Normal })
          .fontFamily(this.appFont())
          .fontSize(this.fs(15))
          .fontColor(Color.White)
          .backgroundColor(this.primaryColor())
          .borderRadius(12)
          .height(42)
          .layoutWeight(1)
          .enabled(!this.saving && !this.deleting)
          .onClick(() => {
            this.save();
          })
      }
      .width('100%')
      .margin({ top: 16 })
    }
    .width('82%')
    .padding(16)
    .backgroundColor(this.surfaceColor())
    .borderRadius(16)
    // The host stack starts below the status bar, so its geometric center
    // sits topInset/2 below the physical screen center (see CenterMenuView).
    .offset({ y: -this.topInset / 2 })
    // Only .transition() (no .animation()): the host mounts/unmounts this card
    // inside animateTo(), which supplies the animation for BOTH enter and
    // exit. Adding .animation() here would double the enter animation.
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.92, y: 0.92 })))
  }

  /** Second-confirmation card (AccountsView "删除账号" layout): title, feed
   *  name question, plain-text Cancel/Confirm actions — Confirm keeps the
   *  DANGER_COLOR so the destructive choice stays visually flagged. */
  @Builder
  confirmUnsubscribeCard(): void {
    Column() {
      Text('取消订阅').fontFamily(this.appFont())
        .fontSize(this.fs(18))
        .fontWeight(FontWeight.Medium)
        .fontColor(this.textColor())
      Text(`确定取消订阅「${this.feed.title}」吗？`).fontFamily(this.appFont())
        .fontSize(this.fs(14))
        .fontColor(this.secondaryColor())
        .margin({ top: 12 })
      Row() {
        Text('取消').fontFamily(this.appFont())
          .fontSize(this.fs(15))
          .fontColor(this.secondaryColor())
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .onClick(() => { this.setConfirmingUnsubscribe(false); })
        Text('确认').fontFamily(this.appFont())
          .fontSize(this.fs(15))
          .fontColor(DANGER_COLOR)
          .layoutWeight(1)
          .textAlign(TextAlign.Center)
          .onClick(() => {
            this.setConfirmingUnsubscribe(false);
            this.unsubscribe();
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
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(SCRIM_COLOR)
        .transition(TransitionEffect.OPACITY)
        .animation({ duration: 220, curve: Curve.EaseInOut })
        .onClick(() => { this.onClose(); })

      this.dialogCard()

      if (this.confirmingUnsubscribe) {
        Column()
          .width('100%')
          .height('100%')
          .backgroundColor(SCRIM_COLOR)
          .transition(TransitionEffect.OPACITY)
          .animation({ duration: 220, curve: Curve.EaseInOut })
          .onClick(() => { this.setConfirmingUnsubscribe(false); })

        this.confirmUnsubscribeCard()
      }
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
  }
}
