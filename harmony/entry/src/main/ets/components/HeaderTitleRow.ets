import { openSettings } from '../common/NavigationService';
import { t } from '../common/I18n';
import { navBarButtonMaterial } from '../common/NavBarMaterial';
import {
  uiFontSize, uiFont, themeSurfaceColor, themeTextColor,
  themePrimaryColor,
} from '../common/UiKit';

/** Shared header title row — the single source of truth for the header design
 *  used by BOTH the HDS root title bar (via stackBuilder) and the pushed
 *  pages' custom headers: fs(19) Medium title, 38vp circle buttons on the
 *  theme surface color, 19vp icons tinted with the theme primary color.
 *  Callers own the vertical padding (the root bar pads inside its fixed 56vp
 *  slot; pushed pages pad by the status-bar inset) and wire the actions: the
 *  root bar dispatches ticks to the ArticleListView instance, pushed pages
 *  call their own methods directly. */
@Component
export struct HeaderTitleRow {
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontScale') fontScale: number = 1;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @Prop headerTitle: string = '';
  @Prop padTop: number = 0;
  @Prop padBottom: number = 0;
  // Split view reader: the leading drawer/split toggle stays where it was;
  // back is placed at the article column's original left edge and more stays
  // on the right, so both live on the outermost bar and never scroll away.
  @Prop readerMode: boolean = false;
  @Prop splitPaneWidth: number = 220;
  // Root list header shows the settings/search/mark-read trio; simple pushed
  // pages show only the back button, or a single trailing add button.
  @Prop showActions: boolean = true;
  @Prop showAdd: boolean = false;
  // Accessibility label for the leading icon button (back on pushed pages,
  // subscription drawer toggle on the root bar).
  @Prop leadingLabel: string = '';
  // The default leading icon is the native system symbol for "back"
  // (sys.symbol.chevron_backward, same glyph the official sample_in_harmonyos
  // header uses). Set false when a caller supplies its own app.media icon
  // (e.g. the root bar's feeds button).
  @Prop leadingSymbol: boolean = true;
  leadingIcon: Resource = $r('app.media.ic_back');
  onLeadingClick: () => void = () => {};
  onSearchClick: () => void = () => {};
  onMarkReadClick: () => void = () => {};
  onRowClick: () => void = () => {};
  onReaderBackClick: () => void = () => {};
  onMoreClick: () => void = () => {};
  onAddClick: () => void = () => {};

  private fs(size: number): number {
    return uiFontSize(size, this.fontScale);
  }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
  }

  /** One header action button: 38vp circle on the surface color with a 19vp
   *  primary-tinted icon. marginValue gives the leading button its right
   *  margin and the trailing buttons their left margin. */
  @Builder
  headerButton(icon: Resource, marginValue: Margin, action: () => void, label: string) {
    Button() {
      Image(icon)
        .width(19)
        .height(19)
        .fillColor(themePrimaryColor(this.themeIndex, this.darkMode))
    }
    .type(ButtonType.Circle)
    .width(38)
    .height(38)
    // Fallback only: when the system material renders it replaces this
    // background. No border/ring is drawn any more — the halo comes from the
    // 沉浸光感 material itself (borderWidth is overridden when it applies).
    .backgroundColor(themeSurfaceColor(this.themeIndex, this.darkMode))
    // System 沉浸光感 (the halo/light rim on built-in apps' nav buttons).
    .systemMaterial(navBarButtonMaterial())
    .margin(marginValue)
    .accessibilityText(label)
    .onClick((): void => { action(); })
  }

  /** Native system-symbol variant of headerButton (SymbolGlyph scales with the
   *  font and follows the theme tint, no bitmap/SVG asset needed). */
  @Builder
  symbolButton(symbol: Resource, size: number, marginValue: Margin, action: () => void, label: string) {
    Button() {
      SymbolGlyph(symbol)
        .fontSize(size)
        .fontColor([themePrimaryColor(this.themeIndex, this.darkMode)])
    }
    .type(ButtonType.Circle)
    .width(38)
    .height(38)
    .backgroundColor(themeSurfaceColor(this.themeIndex, this.darkMode))
    .systemMaterial(navBarButtonMaterial())
    .margin(marginValue)
    .accessibilityText(label)
    .onClick((): void => { action(); })
  }

  /** Width of the left-pane title region in split-reader mode: keep the same
   *  leading geometry as list mode (12 padding + 38 button + 8 gap = 58), so
   *  the title text never shifts; the back button then lands exactly at the
   *  article column's left edge plus its 12vp inset. */
  private readerTitleWidth(): number {
    const width: number = this.splitPaneWidth - 46;
    return width > 0 ? width : 0;
  }

  build() {
    Row() {
      if (this.readerMode) {
        // Left pane keeps the drawer/split toggle; the back button sits at
        // the article column's original leading position instead of taking
        // the toggle's slot.
        if (this.leadingSymbol) {
          this.symbolButton($r('sys.symbol.chevron_backward'), 20, { right: 8 }, this.onLeadingClick,
            this.leadingLabel.length > 0 ? this.leadingLabel : t('common_back'))
        } else {
          this.headerButton(this.leadingIcon, { right: 8 }, this.onLeadingClick,
            this.leadingLabel.length > 0 ? this.leadingLabel : t('common_back'))
        }
        Text(this.headerTitle).fontFamily(this.appFont())
          .fontSize(this.fs(19))
          .fontWeight(FontWeight.Medium)
          .fontColor(themeTextColor(this.themeIndex, this.darkMode))
          .width(this.readerTitleWidth())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        this.symbolButton($r('sys.symbol.chevron_backward'), 20, { left: 0, right: 8 },
          this.onReaderBackClick, t('common_back'))
        Blank()
        this.headerButton($r('app.media.ic_more'), { left: 8 }, this.onMoreClick, t('common_more'))
      } else {
        if (this.leadingSymbol) {
          this.symbolButton($r('sys.symbol.chevron_backward'), 20, { right: 8 }, this.onLeadingClick,
            this.leadingLabel.length > 0 ? this.leadingLabel : t('common_back'))
        } else {
          this.headerButton(this.leadingIcon, { right: 8 }, this.onLeadingClick,
            this.leadingLabel.length > 0 ? this.leadingLabel : t('common_back'))
        }

        Text(this.headerTitle).fontFamily(this.appFont())
          .fontSize(this.fs(19))
          .fontWeight(FontWeight.Medium)
          .fontColor(themeTextColor(this.themeIndex, this.darkMode))
          .layoutWeight(1)
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })

        if (this.showActions) {
          this.symbolButton($r('sys.symbol.gearshape'), 20, { left: 8 }, (): void => { openSettings(); },
            t('common_settings'))
          this.headerButton($r('app.media.ic_search'), { left: 8 }, this.onSearchClick, t('common_search'))
          this.headerButton($r('app.media.ic_mark_read'), { left: 8 }, this.onMarkReadClick,
            t('common_mark_read'))
        } else if (this.showAdd) {
          this.headerButton($r('app.media.ic_add'), { left: 8 }, this.onAddClick, t('common_add'))
        }
      }
    }
    .width('100%')
    .padding({ left: 12, right: 16, top: this.padTop, bottom: this.padBottom })
    // Tapping the title row scrolls the list back to the top. The buttons
    // consume their own clicks, so they don't trigger this.
    .onClick((): void => { this.onRowClick(); })
  }
}
