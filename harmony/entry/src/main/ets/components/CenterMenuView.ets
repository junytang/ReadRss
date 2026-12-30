import {
  uiFontSize, uiFont, themeSecondaryColor, themeSurfaceColor, themeTextColor, themePrimaryColor,
} from '../common/UiKit';
import { SCRIM_COLOR } from '../common/ThemePalette';

/** One row of the centered popup menu. `icon`/`iconColor` are optional; rows
 *  without an icon render as a centred text-only row. */
export class CenterMenuItem {
  label: string = '';
  icon: Resource | undefined = undefined;
  iconColor: string | undefined = undefined;
  /** false keeps the original artwork colors (brand icons); true tints the
   *  monochrome SVG with iconColor/textColor. */
  tint: boolean = true;
  action: () => void = () => {};

  constructor(
    label: string, icon: Resource | undefined, iconColor: string | undefined,
    action: () => void, tint: boolean = true,
  ) {
    this.label = label;
    this.icon = icon;
    this.iconColor = iconColor;
    this.tint = tint;
    this.action = action;
  }
}

/** Centered popup menu shared by every in-app menu (article long-press, reader
 *  "more", settings choice lists): scrim + 60%-width dialog centered on the
 *  physical screen, rows of icon + fs(16) label, opacity/scale transition.
 *
 *  The host toggles a boolean inside animateTo() and conditionally mounts this
 *  component; `onDismiss` must clear that boolean (wrapped in animateTo too) so
 *  the exit transition runs. Row taps call onDismiss() first, then action(). */
@Component
export struct CenterMenuView {
  /** Optional non-interactive header shown above the rows ('' = none). */
  title: string = '';
  items: CenterMenuItem[] = [];
  onDismiss: () => void = () => {};
  /** Left-align icon + label rows (account menu) instead of centering them. */
  alignStart: boolean = false;
  /** Dialog width; icon + long brand labels need more than the default 50%. */
  dialogWidth: string = '50%';
  /** Shrink the dialog to its content (used with alignStart for short action
   *  menus): width is natural instead of a fixed percentage, with dialogWidth
   *  acting as the max-width cap. */
  compactWidth: boolean = false;
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('fontScale') fontScale: number = 1;

  private fs(size: number): number { return uiFontSize(size, this.fontScale); }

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

  @Builder
  menuItemContent(item: CenterMenuItem): void {
    if (item.icon !== undefined) {
      if (item.tint) {
        Image(item.icon)
          .width(24).height(24)
          .fillColor(item.iconColor ?? this.primaryColor())
      } else {
        Image(item.icon)
          .width(24).height(24)
      }
    }
    Text(item.label).fontFamily(this.appFont())
      .fontSize(this.fs(16)).fontColor(this.textColor())
      .textAlign(this.alignStart ? TextAlign.Start : TextAlign.Center)
  }

  @Builder
  menuRow(item: CenterMenuItem): void {
    if (this.compactWidth) {
      Row({ space: this.alignStart ? 15 : 10 }) {
        this.menuItemContent(item)
      }
      .justifyContent(this.alignStart ? FlexAlign.Start : FlexAlign.Center)
      .padding(this.alignStart
        ? { left: 28, right: 28, top: 14, bottom: 14 }
        : { top: 14, bottom: 14 })
      .onClick(() => {
        this.onDismiss();
        item.action();
      })
    } else {
      Row({ space: this.alignStart ? 15 : 10 }) {
        this.menuItemContent(item)
      }
      .width('100%')
      .justifyContent(this.alignStart ? FlexAlign.Start : FlexAlign.Center)
      .padding(this.alignStart
        ? { left: 20, right: 20, top: 14, bottom: 14 }
        : { top: 14, bottom: 14 })
      .onClick(() => {
        this.onDismiss();
        item.action();
      })
    }
  }

  @Builder
  menuRows(): void {
    if (this.title.length > 0) {
      Text(this.title).fontFamily(this.appFont())
        .fontSize(this.fs(15)).fontColor(this.secondaryColor())
        .textAlign(this.alignStart ? TextAlign.Start : TextAlign.Center)
        .padding({
          left: this.alignStart ? 28 : 0,
          right: this.alignStart ? 28 : 0,
          top: 12, bottom: 4,
        })
        .width(this.compactWidth ? undefined : '100%')
    }
    ForEach(this.items, (item: CenterMenuItem) => {
      this.menuRow(item)
    }, (item: CenterMenuItem, index: number) => `${index}-${item.label}`)
  }

  build() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(SCRIM_COLOR)
        .transition(TransitionEffect.OPACITY)
        .animation({ duration: 220, curve: Curve.EaseInOut })
        .onClick(() => { this.onDismiss(); })

      if (this.compactWidth) {
        Column() {
          this.menuRows()
        }
        .constraintSize({ maxWidth: this.dialogWidth })
        .alignItems(this.alignStart ? HorizontalAlign.Start : HorizontalAlign.Center)
        .padding({ top: 8, bottom: 8 })
        .backgroundColor(this.surfaceColor())
        .borderRadius(16)
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.9, y: 0.9 })))
        .animation({ duration: 220, curve: Curve.EaseInOut })
      } else {
        Column() {
          this.menuRows()
        }
        .width(this.dialogWidth)
        .alignItems(this.alignStart ? HorizontalAlign.Start : HorizontalAlign.Center)
        .padding({ top: 8, bottom: 8 })
        .backgroundColor(this.surfaceColor())
        .borderRadius(16)
        // Host stacks now fill the physical screen (immersive top expansion),
        // so the geometric center is the true screen center: no inset offset.
        .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.9, y: 0.9 })))
        .animation({ duration: 220, curve: Curve.EaseInOut })
      }
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
  }
}
