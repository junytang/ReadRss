import { HdsTabs, hdsMaterial, HdsTabsBackgroundStyle } from '@kit.UIDesignKit';
import { FILTER_ALL, FILTER_STARRED, FILTER_UNREAD } from '../common/Constants';
import { t } from '../common/I18n';
import {
  themeSurfaceColor, themePrimaryColor, withAlpha, uiFontSize, uiFont,
} from '../common/UiKit';

interface FilterTab {
  key: string;
  labelKey: string;
  icon: Resource;
}

// Unread first so HdsTabs' default selected index (0) is the Android default filter.
const FILTER_TABS: FilterTab[] = [
  { key: FILTER_UNREAD, labelKey: 'filter_unread', icon: $r('app.media.ic_filter_unread') },
  { key: FILTER_STARRED, labelKey: 'filter_starred', icon: $r('app.media.ic_filter_star') },
  { key: FILTER_ALL, labelKey: 'filter_all', icon: $r('app.media.ic_filter_all') },
];

/** HarmonyOS 7 native floating bottom tab bar (HdsTabs + barFloatingStyle). */
@Component
export struct FilterBarView {
  @StorageProp('bottomInset') @Watch('onBarInputsChanged') bottomInset: number = 0;
  @StorageLink('darkMode') @Watch('onBarInputsChanged') darkMode: boolean = false;
  @StorageProp('themeIndex') @Watch('onBarInputsChanged') themeIndex: number = 0;
  @StorageProp('fontScale') @Watch('onBarInputsChanged') fontScale: number = 1;
  @StorageProp('fontDataTick') @Watch('onBarInputsChanged') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') @Watch('onBarInputsChanged') systemFontFamily: string = 'sans-serif';
  // Flipping this boolean swaps the if/else branches in build(), which forces
  // a clean unmount+mount of the HdsTabs subtree (branch children never share
  // component identity).
  @State private remountFlip: boolean = false;
  // Remembered across the forced remounts; passed as the creation index so a
  // remounted capsule still shows the tab the user picked.
  private selectedTab: number = 0;
  onFilterChange: (filter: string) => void = () => {};

  /** Any visual input change (theme, dark mode, font, insets) re-renders this
   *  component, which re-applies the HdsTabs bar styles in place — and that
   *  in-place update path mis-renders the capsule labels (their font size
   *  grows until the app restarts; a fresh mount always renders correctly).
   *  So instead of updating, remount the whole HdsTabs with the new styles:
   *  identical to what a restart does, guaranteed correct. */
  onBarInputsChanged(): void {
    this.remountFlip = !this.remountFlip;
  }

  private fs(size: number): number {
    return uiFontSize(size, this.fontScale);
  }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
  }

  private accentColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  /** Gradient mask above the floating capsule, tinted with the theme page
   *  background so rows scrolling under the capsule fade into the page
   *  color instead of the system default mask color. Follows themeIndex /
   *  darkMode reactively like the selected-icon color. */
  private gradientMaskStyle(): HdsTabsBackgroundStyle {
    return {
      maskColor: withAlpha(themeSurfaceColor(this.themeIndex, this.darkMode), 0.9),
    };
  }

  private tabBar(tab: FilterTab): BottomTabBarStyle {
    // Same rule as the navigation-bar icons: the highlight (selected) color
    // follows the theme palette; unselected stays at the system neutral gray.
    return new BottomTabBarStyle(tab.icon, t(tab.labelKey))
      .iconStyle({ selectedColor: this.accentColor() })
      .labelStyle({
        selectedColor: this.accentColor(),
        // Design standard: labels scale with the system font size and use
        // the active app font family (same rule as all other new text).
        font: { size: this.fs(15), family: this.appFont() },
      });
  }

  @Builder
  filterTabs(): void {
    HdsTabs({ index: this.selectedTab }) {
      TabContent() {
        Column().width('100%').height(1)
      }
      .tabBar(this.tabBar(FILTER_TABS[0]))

      TabContent() {
        Column().width('100%').height(1)
      }
      .tabBar(this.tabBar(FILTER_TABS[1]))

      TabContent() {
        Column().width('100%').height(1)
      }
      .tabBar(this.tabBar(FILTER_TABS[2]))
    }
    .barOverlap(true)
    .barPosition(BarPosition.End)
    .vertical(false)
    .scrollable(false)
    .barFloatingStyle({
      barBottomMargin: 16 + this.bottomInset,

      // Gradient mask fades rows into the theme background above the capsule.
      gradientMask: this.gradientMaskStyle(),

      // 跟随系统 immersive-light policy, same ADAPTIVE material decision as
      // the root title bar's systemMaterialEffect.
      systemMaterialEffect: {
        materialType: hdsMaterial.MaterialType.ADAPTIVE,
        materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
      },
    })
    .onChange((index: number) => {
      this.selectedTab = index;
      if (index >= 0 && index < FILTER_TABS.length) {
        this.onFilterChange(FILTER_TABS[index].key);
      }
    })
    // Enough room for the floating capsule; empty area must not block page touches.
    .height(144)
    .hitTestBehavior(HitTestMode.Transparent)
  }

  build() {
    if (this.remountFlip) {
      this.filterTabs()
    } else {
      this.filterTabs()
    }
  }
}
