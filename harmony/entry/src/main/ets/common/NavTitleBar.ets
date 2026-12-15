import {
  HdsNavigationTitleBarOptions, HdsNavigationTitleBarStyle, HdsNavigationBackgroundStyle,
  HdsNavigationTitleStyle, HdsTitleBarContentStyle, TitleBarContentOptions, TitleBarStyleOptions,
  HdsNavigationTitle, PaddingOptions, BottomBuilderParams, hdsMaterial, SystemMaterialParams,
} from '@kit.UIDesignKit';
import { LengthMetrics } from '@kit.ArkUI';

/** Same adaptive 沉浸光感 policy as the root bar (see Index.barMaterial). */
const NAV_TITLE_MATERIAL: SystemMaterialParams = {
  materialType: hdsMaterial.MaterialType.ADAPTIVE,
  materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
};

/**
 * Title-bar config for pushed destinations that used to draw a custom header
 * row inside the content area.
 *
 * Moving the header into HdsNavDestination.titleBar is what makes the system
 * 沉浸光感 material (the built-in apps' button halo) render: ArkUI only
 * materialises `systemMaterial` inside a Navigation/NavDestination title bar,
 * so a header drawn in the content area can never show it.
 *
 * The bar keeps the page's themed background/text and a fixed 56vp slot; the
 * custom content is the caller's HeaderTitleRow (padTop 14 / padBottom 4).
 */
export function navDestinationTitleBar(
  background: string, textColor: string, contentBuilder: () => void,
  bottomBuilder: () => void
): HdsNavigationTitleBarOptions {
  const backgroundStyle: HdsNavigationBackgroundStyle = {
    backgroundColor: background,
    maskExtraHeight: 16,
  };
  const titleStyle: HdsNavigationTitleStyle = { mainTitleColor: textColor };
  const contentStyle: HdsTitleBarContentStyle = { titleStyle: titleStyle };
  const barStyle: HdsNavigationTitleBarStyle = {
    backgroundStyle: backgroundStyle,
    contentStyle: contentStyle,
  };
  const style: TitleBarStyleOptions = {
    originalStyle: barStyle,
    scrollEffectStyle: barStyle,
    systemMaterialEffect: NAV_TITLE_MATERIAL,
  };
  const title: HdsNavigationTitle = { mainTitle: '' };
  // The bottom strip mirrors the root article-list bar (56vp slot + 10vp =
  // 66vp), so every page's frosted bar is the same height and the bar does not
  // jump during root <-> destination transitions.
  // IMPORTANT: the builder must be a @Builder METHOD of the calling component.
  // A module-scope `@Builder function` passed as CustomBuilder compiles but
  // crashes at runtime (observeComponentCreation2 undefined); guarded by
  // testcases/list_notifications.py.
  const bottom: BottomBuilderParams = {
    builder: bottomBuilder,
    height: 10,
  };
  const content: TitleBarContentOptions = {
    title: title,
    stackBuilder: contentBuilder,
    bottomBuilder: bottom,
  };
  const padding: PaddingOptions = {
    start: LengthMetrics.vp(0),
    end: LengthMetrics.vp(0),
  };
  return {
    avoidLayoutSafeArea: true,
    enableComponentSafeArea: true,
    padding: padding,
    style: style,
    content: content,
  };
}
