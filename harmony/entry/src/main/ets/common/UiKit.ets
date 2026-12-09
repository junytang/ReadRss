import { FontManager } from './FontManager';

/**
 * Tiny shared UI helpers. The per-component `fs()` / `appFont()` wrappers,
 * the dialog `failMessage()` and the theme-color getters were copied into
 * every view; these shared exports centralise them so views have a single
 * import site for UI styling.
 */

/** Scale a fixed UI font size with the system font-scale setting. */
export function uiFontSize(size: number, scale: number): number {
  return size * scale;
}

/** Resolve the active UI font family; the tick read keeps the binding live so
 *  a font change rebuilds the component (same contract as the old wrappers). */
export function uiFont(tickReady: number, systemFamily: string): string {
  return tickReady >= 0 ? FontManager.familyFor(systemFamily) : 'sans-serif';
}

/** Standard "operation failed" message for the subscribe/edit dialogs. */
export function dialogFailMessage(prefix: string, error: Error): string {
  const detail: string = error.message === 'Unsupported' ? '当前协议不支持' : error.message;
  return `${prefix}${detail}`;
}

/** Theme colors, re-exported from ThemePalette under `...Color` names so
 *  views import every styling helper from this module. Re-exporting (instead
 *  of wrapping) keeps the authoritative `(themeIndex, dark)` signatures and
 *  cannot drift from the palette implementation. */
export {
  themeBackground as themeBackgroundColor,
  themeDivider as themeDividerColor,
  themeLink as themeLinkColor,
  themeOnPrimary as themeOnPrimaryColor,
  themePrimary as themePrimaryColor,
  themeReadText as themeReadTextColor,
  themeSecondary as themeSecondaryColor,
  themeSelectedBg as themeSelectedBgColor,
  themeStar as themeStarColor,
  themeSurface as themeSurfaceColor,
  themeText as themeTextColor,
} from './ThemePalette';
