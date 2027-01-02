import { t } from '../common/I18n';

/** Persisted appearance mode: 0 auto (follow system), 1 always dark. */
export const THEME_MODE_AUTO: number = 0;
export const THEME_MODE_DARK: number = 1;
/** Sentinel used while reading preferences so a missing key can fall back to
 *  the legacy boolean `darkMode` setting. */
export const THEME_MODE_UNSET: number = -1;

export function normalizeThemeMode(value: number): number {
  return value === THEME_MODE_DARK ? THEME_MODE_DARK : THEME_MODE_AUTO;
}

/** Migrate old installs: stored themeMode wins; otherwise legacy darkMode=true
 *  maps to dark and false maps to auto. */
export function migrateThemeMode(storedMode: number, legacyDarkMode: boolean): number {
  if (storedMode === THEME_MODE_AUTO || storedMode === THEME_MODE_DARK) {
    return storedMode;
  }
  return legacyDarkMode ? THEME_MODE_DARK : THEME_MODE_AUTO;
}

/** Effective dark state: dark mode is always dark; auto follows system. */
export function resolveDarkMode(themeMode: number, systemDarkMode: boolean): boolean {
  return normalizeThemeMode(themeMode) === THEME_MODE_DARK || systemDarkMode;
}

export function themeModeLabel(themeMode: number): string {
  return normalizeThemeMode(themeMode) === THEME_MODE_DARK ? t('theme_dark') : t('theme_auto');
}
