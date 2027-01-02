import { describe, it, expect } from '@ohos/hypium';
import {
  migrateThemeMode, normalizeThemeMode, resolveDarkMode, themeModeLabel,
  THEME_MODE_AUTO, THEME_MODE_DARK, THEME_MODE_UNSET,
} from '../main/ets/model/ThemeMode';

export default function themeModeTest(): void {
  describe('ThemeMode setting and resolution', () => {
    it('migrates legacy darkMode boolean only when themeMode is absent', 0, () => {
      expect(migrateThemeMode(THEME_MODE_UNSET, true)).assertEqual(THEME_MODE_DARK);
      expect(migrateThemeMode(THEME_MODE_UNSET, false)).assertEqual(THEME_MODE_AUTO);
      expect(migrateThemeMode(THEME_MODE_AUTO, true)).assertEqual(THEME_MODE_AUTO);
      expect(migrateThemeMode(THEME_MODE_DARK, false)).assertEqual(THEME_MODE_DARK);
    });

    it('auto follows system while dark stays dark', 0, () => {
      expect(resolveDarkMode(THEME_MODE_AUTO, false)).assertFalse();
      expect(resolveDarkMode(THEME_MODE_AUTO, true)).assertTrue();
      expect(resolveDarkMode(THEME_MODE_DARK, false)).assertTrue();
      expect(resolveDarkMode(THEME_MODE_DARK, true)).assertTrue();
    });

    it('normalizes unknown values to auto and labels both choices', 0, () => {
      expect(normalizeThemeMode(99)).assertEqual(THEME_MODE_AUTO);
      // I18n is uninitialised under Hypium, so t() returns the resource keys.
      expect(themeModeLabel(THEME_MODE_AUTO)).assertEqual('theme_auto');
      expect(themeModeLabel(THEME_MODE_DARK)).assertEqual('theme_dark');
    });
  });
}
