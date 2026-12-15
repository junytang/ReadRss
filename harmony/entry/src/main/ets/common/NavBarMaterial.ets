import { uiMaterial } from '@kit.ArkUI';

/**
 * System 沉浸光感 material for the circular icon buttons in a navigation
 * title bar.
 *
 * This is the same system material the built-in apps' title-bar buttons use
 * (HDS `TitleBarStyleOptions.systemMaterialEffect` is its HDS wrapper): an
 * ultra-thin, interactive frosted layer whose rim highlight / touch light
 * comes from the system, not from a hand-drawn border. ArkUI applies it only
 * inside a Navigation / NavDestination title bar (the root HDS bar); outside
 * that region the attribute is ignored and the button keeps its
 * backgroundColor + border fallback, so it is safe to set everywhere.
 *
 * `undefined` (device without immersive-material support, or a platform
 * failure) also leaves the existing background/border style in place.
 */
function buildNavBarButtonMaterial(): uiMaterial.Material | undefined {
  try {
    if (!uiMaterial.isImmersiveMaterialSupported()) {
      return undefined;
    }
    return new uiMaterial.ImmersiveMaterial({
      // Nav-title-bar buttons use the ultra-thin style (system guidance).
      style: uiMaterial.ImmersiveStyle.ULTRA_THIN,
      // Press feedback deforms the material instead of a flat pressed color.
      interactive: true,
      // The moving rim highlight users see on built-in nav buttons.
      lightEffect: {},
    });
  } catch (error) {
    // Old SDKs / unsupported form factors: fall back to the plain style.
    return undefined;
  }
}

const NAV_BAR_BUTTON_MATERIAL: uiMaterial.Material | undefined = buildNavBarButtonMaterial();

/** Shared immutable material instance (the API expects an object, not a
 *  builder), or undefined when the device cannot render it. */
export function navBarButtonMaterial(): uiMaterial.Material | undefined {
  return NAV_BAR_BUTTON_MATERIAL;
}
