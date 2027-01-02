import { HdsNavDestination } from '@kit.UIDesignKit';
import { navDestinationTitleBar } from '../common/NavTitleBar';
import { HeaderTitleRow } from './HeaderTitleRow';
import { common, ConfigurationConstant } from '@kit.AbilityKit';
import {
  uiFontSize, uiFont, themeBackgroundColor, themeDividerColor, themeOnPrimaryColor,
  themePrimaryColor, themeSecondaryColor, themeSurfaceColor, themeTextColor,
} from '../common/UiKit';
import { goBack, openFontPicker } from '../common/NavigationService';
import { settingsStore } from '../data/SettingsStore';
import { CenterMenuView, CenterMenuItem } from './CenterMenuView';
import {
  normalizeThemeMode, resolveDarkMode, themeModeLabel,
  THEME_MODE_AUTO, THEME_MODE_DARK,
} from '../model/ThemeMode';
import { THEME_PALETTES, ThemePalette } from '../common/ThemePalette';
import { t } from '../common/I18n';

/** Swatch geometry: paletteItem is 72vp wide and the Row uses 12vp spacing. */
const THEME_ITEM_PITCH: number = 84;

/** System-wide appearance: text scale, font family and dark mode. */
@Component
export struct SystemStyleView {
  @StorageProp('fontScale') uiFontScale: number = 1;
  // Scale fixed UI font sizes with the system font size setting.
  private fs(size: number): number { return uiFontSize(size, this.uiFontScale); }

  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('themeMode') themeMode: number = THEME_MODE_AUTO;
  @StorageProp('topInset') topInset: number = 0;
  @StorageProp('bottomInset') bottomInset: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') @Watch('onFontChanged') fontKeyProp: string = 'sans-serif';
  @State fontScaleValue: number = 1.0;
  @State fontKey: string = 'sans-serif';
  @State showThemeModeMenu: boolean = false;

  // Theme rail auto-scrolls once on open so the active swatch is visible.
  private themeScroller: Scroller = new Scroller();
  private themeRailWidth: number = 0;
  private themeScrolled: boolean = false;
  private themeScrollTimer: number = -1;

  aboutToAppear(): void {
    const settings = settingsStore.get();
    this.fontScaleValue = settings.systemFontScale;
    this.fontKey = settings.systemFontFamily;
    this.scheduleThemeScroll();
  }

  aboutToDisappear(): void {
    if (this.themeScrollTimer >= 0) {
      clearTimeout(this.themeScrollTimer);
      this.themeScrollTimer = -1;
    }
  }

  private scheduleThemeScroll(): void {
    if (this.themeScrollTimer >= 0) {
      clearTimeout(this.themeScrollTimer);
    }
    // Defer until the rail has laid out and reported its width.
    this.themeScrollTimer = setTimeout(() => {
      this.themeScrollTimer = -1;
      this.scrollToSelectedTheme();
    }, 30);
  }

  /** Center the selected palette in the horizontally scrolling rail. */
  private scrollToSelectedTheme(): void {
    if (this.themeScrolled || this.themeRailWidth <= 0) {
      return;
    }
    if (this.themeIndex < 0 || this.themeIndex >= THEME_PALETTES.length) {
      return;
    }
    const itemCenter: number =
      this.themeIndex * THEME_ITEM_PITCH + THEME_ITEM_PITCH / 2;
    const offset: number = Math.max(0, itemCenter - this.themeRailWidth / 2);
    try {
      this.themeScroller.scrollTo({ xOffset: offset, yOffset: 0, animation: false });
      this.themeScrolled = true;
    } catch (error) {
      // Ignore: rail may not have laid out yet; onAreaChange retries.
    }
  }

  onFontChanged(): void {
    this.fontKey = this.fontKeyProp;
  }

  /** UI chrome follows the system-wide font selection. */
  private appFont(): string {
    return uiFont(this.fontDataTick, this.fontKeyProp);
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

  /** One selectable theme swatch: a miniature reading surface preview. The
   *  preview mirrors the active color mode so dark mode shows dark variants. */
  @Builder
  paletteItem(palette: ThemePalette, index: number): void {
    Column() {
      Stack() {
        Column() {
          Row().width('70%').height(5).borderRadius(2)
            .backgroundColor(this.darkMode ? palette.textDark : palette.textLight).opacity(0.8)
            .margin({ top: 7 })
          Row().width('90%').height(3).borderRadius(2)
            .backgroundColor(this.darkMode ? palette.secondaryDark : palette.secondaryLight).opacity(0.65)
            .margin({ top: 6 })
          Row().width('60%').height(3).borderRadius(2)
            .backgroundColor(this.darkMode ? palette.secondaryDark : palette.secondaryLight).opacity(0.65)
            .margin({ top: 6 })
          Row().width('90%').height(3).borderRadius(2)
            .backgroundColor(this.darkMode ? palette.primaryDark : palette.primaryLight)
            .margin({ top: 6 })
        }
        .width(70).height(60).padding(6)
        .backgroundColor(this.darkMode ? palette.bgDark : palette.bgLight).borderRadius(8)
        if (this.themeIndex === index) {
          Text('✓').fontSize(this.fs(11)).fontWeight(FontWeight.Bold).fontColor(themeOnPrimaryColor(this.darkMode))
            .width(20).height(20).borderRadius(8).textAlign(TextAlign.Center)
            .backgroundColor(this.darkMode ? palette.primaryDark : palette.primaryLight).margin({ top: 2, right: 2 })
        }
      }
      .width(70).height(60).alignContent(Alignment.TopEnd)
      .border({
        width: this.themeIndex === index ? 2 : 1,
        color: this.themeIndex === index
          ? (this.darkMode ? palette.primaryDark : palette.primaryLight)
          : (this.darkMode ? palette.dividerDark : palette.dividerLight),
      })
      .borderRadius(8)
      Text(t(palette.nameKey))
        .fontSize(this.fs(13)).fontFamily(this.appFont())
        .fontColor(this.themeIndex === index ? themePrimaryColor(this.themeIndex, this.darkMode)
          : this.secondaryColor())
        .margin({ top: 6 })
    }
    .width(72)
    .alignItems(HorizontalAlign.Center)
    .onClick(() => { settingsStore.setThemeIndex(index); })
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

  private themeModeText(mode: number): string {
    return themeModeLabel(mode);
  }

  private themeModeMenuItems(): CenterMenuItem[] {
    const items: CenterMenuItem[] = [];
    items.push(new CenterMenuItem(t('theme_follow_system'), undefined, undefined, () => {
      this.applyThemeMode(THEME_MODE_AUTO);
    }));
    items.push(new CenterMenuItem(t('theme_dark_mode'), undefined, undefined, () => {
      this.applyThemeMode(THEME_MODE_DARK);
    }));
    return items;
  }

  private setThemeModeMenuVisible(visible: boolean): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.showThemeModeMenu = visible;
    });
  }

  private applyThemeMode(mode: number): void {
    const normalized: number = normalizeThemeMode(mode);
    settingsStore.setThemeMode(normalized);
    let dark: boolean = normalized === THEME_MODE_DARK;
    try {
      const hostContext = this.getUIContext().getHostContext();
      if (hostContext) {
        const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
        context.getApplicationContext().setColorMode(
          normalized === THEME_MODE_DARK
            ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
            : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET
        );
        if (!dark) {
          // Auto follows system: the context colorMode is the resolved app
          // mode after setColorMode(NOT_SET); the EntryAbility listener
          // corrects it if the config update lands asynchronously.
          const current: ConfigurationConstant.ColorMode | undefined = context.config.colorMode;
          if (current === ConfigurationConstant.ColorMode.COLOR_MODE_DARK) {
            dark = true;
          } else if (current === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
            dark = false;
          } else {
            dark = resolveDarkMode(normalized, AppStorage.get<boolean>('systemDarkMode') ?? false);
          }
        }
      } else {
        dark = resolveDarkMode(normalized, AppStorage.get<boolean>('systemDarkMode') ?? false);
      }
    } catch (error) {
      // Ignore on form factors without explicit color mode control.
      dark = resolveDarkMode(normalized, AppStorage.get<boolean>('systemDarkMode') ?? false);
    }
    this.darkMode = dark;
  }

  @Builder
  themeModeMenuCover(): void {
    if (this.showThemeModeMenu) {
      CenterMenuView({
        items: this.themeModeMenuItems(),
        onDismiss: () => { this.setThemeModeMenuVisible(false); },
      })
        .width('100%')
        .height('100%')
    }
  }

  private applyScale(value: number): void {
    this.fontScaleValue = value;
    // Persist only. Views apply the scale explicitly by multiplying their
    // font sizes; setFontSizeScale does not re-layout already-rendered text.
    settingsStore.setSystemFontScale(value);
  }

  /** Pushed-page header hosted by HdsNavDestination.titleBar so its buttons
   *  get the system 沉浸光感 material (unavailable in the content area). */
  @Builder
  navTitleContent(): void {
    HeaderTitleRow({
      leadingIcon: $r('app.media.ic_back'),
      headerTitle: t('system_style_title'),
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
      Stack() {
        Column() {

        Scroll() {
          Column() {
            Text(t('system_display_section')).fontSize(this.fs(14)).fontFamily(this.appFont()).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 16 })
            Column() {
              Row() {
                Column() {
                  Text(t('theme_dark_mode')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor())
                  Text(t('system_dark_mode_desc')).fontSize(this.fs(13)).fontFamily(this.appFont())
                    .fontColor(this.secondaryColor()).margin({ top: 3 })
                }
                .layoutWeight(1)
                .alignItems(HorizontalAlign.Start)
                Row() {
                  Text(this.themeModeText(this.themeMode)).fontFamily(this.appFont())
                    .fontSize(this.fs(15)).fontColor(this.secondaryColor())
                  Image($r('sys.media.ohos_ic_public_arrow_right'))
                    .width(18).height(18).fillColor(this.secondaryColor()).margin({ left: 4 })
                }
                .alignItems(VerticalAlign.Center)
                .onClick(() => this.setThemeModeMenuVisible(true))
              }
              .width('100%')
              .padding({ left: 16, right: 16, top: 14, bottom: 14 })
              .alignItems(VerticalAlign.Center)
            }
            .width('100%')
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)

            // Theme palette selector — horizontally scrollable, applies live.
            Column() {
              Text(t('system_theme_palette')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor())
              Text(t('system_theme_palette_desc')).fontSize(this.fs(13)).fontFamily(this.appFont())
                .fontColor(this.secondaryColor()).margin({ top: 3 })
              Scroll(this.themeScroller) {
                Row({ space: 12 }) {
                  ForEach(THEME_PALETTES, (palette: ThemePalette, index: number) => {
                    this.paletteItem(palette, index)
                  }, (palette: ThemePalette, index: number) =>
                    `${palette.key}-${this.themeIndex === index}`)
                }
                .padding({ left: 0, right: 16, top: 14, bottom: 2 })
              }
              .scrollable(ScrollDirection.Horizontal)
              .scrollBar(BarState.Off)
              .width('100%')
              .onAreaChange((oldValue: Area, newValue: Area) => {
                const width: number = newValue.width as number;
                if (width > 0 && width !== this.themeRailWidth) {
                  this.themeRailWidth = width;
                  this.scheduleThemeScroll();
                }
              })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .padding({ left: 16, right: 16, top: 14, bottom: 14 })
            .backgroundColor(this.surfaceColor())
            .borderRadius(10)
            .margin({ top: 12 })

            Text(t('font_title')).fontSize(this.fs(14)).fontFamily(this.appFont()).fontColor(this.secondaryColor())
              .width('100%').textAlign(TextAlign.Start).padding({ left: 16, bottom: 8 })
              .margin({ top: 24 })
            Column() {
              Row() {
                Text(t('system_font_scale')).fontSize(this.fs(15)).fontFamily(this.appFont()).fontColor(this.textColor()).width(72)
                Slider({ value: this.fontScaleValue, min: 0.8, max: 1.4, step: 0.05, style: SliderStyle.OutSet })
                  .layoutWeight(1)
                  .margin({ left: 12, right: 12 })
                  .selectedColor(themePrimaryColor(this.themeIndex, this.darkMode))
                  .blockColor(themePrimaryColor(this.themeIndex, this.darkMode))
                  .onChange((value: number) => { this.applyScale(value); })
                Text(`${Math.round(this.fontScaleValue * 100)}%`).fontSize(this.fs(13)).fontFamily(this.appFont()).fontColor(this.secondaryColor()).width(44)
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
              .alignItems(VerticalAlign.Center)
              .onClick(() => openFontPicker('system'))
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
      .width('100%')
      .height('100%')
      // Modal lives on the content Stack (not on HdsNavDestination) so the
      // HDS title bar material does not cross-fade when the cover opens.
      .bindContentCover(
        this.showThemeModeMenu,
        this.themeModeMenuCover(),
        {
          backgroundColor: Color.Transparent,
          transition: TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.EaseInOut }),
          onWillDismiss: (action: DismissContentCoverAction) => {
            this.setThemeModeMenuVisible(false);
            action.dismiss();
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
