import {
  uiFontSize, uiFont, themeSurfaceColor, themeTextColor, themeSecondaryColor,
} from '../common/UiKit';
import { DANGER_COLOR, SCRIM_COLOR } from '../common/ThemePalette';

/** Shared destructive-confirmation layer: scrim + standard card
 *  (82% card, borderRadius 16, -topInset/2 offset, 0.92 scale transition).
 *  It replaces the copy-pasted confirm cards in SettingsView (clear
 *  articles), FeedEditDialog (unsubscribe) and AccountsView (delete
 *  account). Title / question / confirm label and the cancel / confirm /
 *  scrim-click actions are passed per call site. */
@Component
export struct ConfirmDialogView {
  // Card content.
  title: string = '';
  description: string = '';
  confirmLabel: string = '确认';
  onCancel: () => void = () => {};
  onConfirm: () => void = () => {};
  // Scrim tap dismisses only the confirm layer (the host's scrim contract).
  onScrimClick: () => void = () => {};

  // Display settings are read from AppStorage (same as other shared
  // components) so a font/theme change rebuilds the layer.
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('fontScale') uiFontScale: number = 1;
  @StorageProp('topInset') topInset: number = 0;

  private fs(size: number): number { return uiFontSize(size, this.uiFontScale); }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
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

  build() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(SCRIM_COLOR)
        .transition(TransitionEffect.OPACITY)
        .animation({ duration: 220, curve: Curve.EaseInOut })
        .onClick(() => { this.onScrimClick(); })

      Column() {
        Text(this.title).fontFamily(this.appFont())
          .fontSize(this.fs(18))
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textColor())
        Text(this.description).fontFamily(this.appFont())
          .fontSize(this.fs(14))
          .fontColor(this.secondaryColor())
          .margin({ top: 12 })
        Row() {
          Text('取消').fontFamily(this.appFont())
            .fontSize(this.fs(15))
            .fontColor(this.secondaryColor())
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .onClick(() => { this.onCancel(); })
          Text(this.confirmLabel).fontFamily(this.appFont())
            .fontSize(this.fs(15))
            .fontColor(DANGER_COLOR)
            .layoutWeight(1)
            .textAlign(TextAlign.Center)
            .onClick(() => { this.onConfirm(); })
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
  }
}
