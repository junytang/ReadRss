import { HdsTabs, hdsMaterial } from '@kit.UIDesignKit';
import { FILTER_ALL, FILTER_STARRED, FILTER_UNREAD } from '../common/Constants';
import { themePrimaryColor } from '../common/UiKit';

interface FilterTab {
  key: string;
  label: string;
  icon: Resource;
}

// Unread first so HdsTabs' default selected index (0) is the Android default filter.
const FILTER_TABS: FilterTab[] = [
  { key: FILTER_UNREAD, label: '未读', icon: $r('app.media.ic_filter_unread') },
  { key: FILTER_STARRED, label: '星标', icon: $r('app.media.ic_filter_star') },
  { key: FILTER_ALL, label: '全部', icon: $r('app.media.ic_filter_all') },
];

/** HarmonyOS 7 native floating bottom tab bar (HdsTabs + barFloatingStyle). */
@Component
export struct FilterBarView {
  @StorageProp('bottomInset') bottomInset: number = 0;
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  onFilterChange: (filter: string) => void = () => {};

  private accentColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  private tabBar(tab: FilterTab): BottomTabBarStyle {
    // Same rule as the navigation-bar icons: the highlight (selected) color
    // follows the theme palette; unselected stays at the system neutral gray.
    return new BottomTabBarStyle(tab.icon, tab.label)
      .iconStyle({ selectedColor: this.accentColor() })
      .labelStyle({ selectedColor: this.accentColor() });
  }

  build() {
    HdsTabs() {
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
      barBottomMargin: 64 + this.bottomInset,

      // System immersive material: adapts to system color/appearance settings.
      // gradientMask and animation parameters are intentionally left at system defaults.
      systemMaterialEffect: {
        materialType: hdsMaterial.MaterialType.IMMERSIVE,
        materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
      },
    })
    .onChange((index: number) => {
      if (index >= 0 && index < FILTER_TABS.length) {
        this.onFilterChange(FILTER_TABS[index].key);
      }
    })
    // Enough room for the floating capsule; empty area must not block page touches.
    .height(144)
    .hitTestBehavior(HitTestMode.Transparent)
  }
}
