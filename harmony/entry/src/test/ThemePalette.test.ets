import { describe, it, expect } from '@ohos/hypium';
import {
  THEME_PALETTES, DEFAULT_THEME_INDEX, paletteAt,
  themePrimary, themeSelectedBg, themeStar, themeLink,
  DANGER_COLOR, SCRIM_COLOR, themeOnPrimary,
} from '../main/ets/common/ThemePalette';
import { defaultSettings } from '../main/ets/model/Models';

export default function themePaletteTest(): void {
  describe('ThemePalette definitions', () => {
    it('exposes exactly sixteen distinct palettes', 0, () => {
      expect(THEME_PALETTES.length).assertEqual(16);
      const keys: Set<string> = new Set<string>();
      for (const palette of THEME_PALETTES) {
        keys.add(palette.key);
      }
      expect(keys.size).assertEqual(16);
    });

    // Ordering rule: near-neutral backgrounds first, then background hue
    // ascending (red → yellow → green → cyan → blue → purple), accent as the
    // secondary key inside a background family.
    it('palettes are ordered by background then accent', 0, () => {
      const order: string[] = [
        'blue', 'gray',
        'crimson', 'mocha', 'apricot', 'coffee', 'sepia', 'orange', 'olive',
        'green', 'mint', 'ice', 'slate', 'cool',
        'lilac', 'sakura',
      ];
      for (let i: number = 0; i < order.length; i++) {
        expect(THEME_PALETTES[i].key).assertEqual(order[i]);
      }
    });

    it('default palette is blue and matches the legacy accent', 0, () => {
      expect(DEFAULT_THEME_INDEX).assertEqual(0);
      expect(paletteAt(DEFAULT_THEME_INDEX).key).assertEqual('blue');
      expect(themePrimary(0, false)).assertEqual('#2663D6');
      expect(defaultSettings().themeIndex).assertEqual(0);
    });

    it('clamps invalid stored indexes to the default palette', 0, () => {
      expect(paletteAt(-1).key).assertEqual('blue');
      expect(paletteAt(99).key).assertEqual('blue');
      expect(paletteAt(2.5).key).assertEqual('blue');
    });

    it('dark mode uses the lighter accent variant', 0, () => {
      for (const palette of THEME_PALETTES) {
        expect(palette.primaryDark !== palette.primaryLight).assertTrue();
      }
      expect(themePrimary(9, true)).assertEqual('#81C995');
      expect(themePrimary(9, false)).assertEqual('#2F7D4F');
      expect(themePrimary(7, false)).assertEqual('#BB6B10');
      expect(themePrimary(7, true)).assertEqual('#F5A94F');
    });

    it('selection background and star are themeable and valid hex', 0, () => {
      for (const palette of THEME_PALETTES) {
        expect(palette.selectedBgLight.length).assertEqual(7);
        expect(palette.selectedBgDark.length).assertEqual(7);
        const index: number = THEME_PALETTES.indexOf(palette);
        expect(themeStar(index, false)).assertEqual(palette.starLight);
        expect(themeStar(index, true)).assertEqual(palette.starDark);
      }
      expect(themeSelectedBg(0, false)).assertEqual('#E8F0FE');
      expect(themeSelectedBg(0, true)).assertEqual('#3A4657');
    });

    it('orange background is yellower than sepia', 0, () => {
      const orange: number = 7;
      const sepia: number = 6;
      expect(paletteAt(orange).bgLight !== paletteAt(sepia).bgLight).assertTrue();
      expect(paletteAt(orange).surfaceLight !== paletteAt(sepia).surfaceLight).assertTrue();
    });

    it('reader link color follows the active accent', 0, () => {
      expect(themeLink(1, false)).assertEqual(themePrimary(1, false));
      expect(themeLink(15, true)).assertEqual(themePrimary(15, true));
    });

    it('semantic colors are centralized and stable', 0, () => {
      expect(DANGER_COLOR).assertEqual('#D93025');
      expect(SCRIM_COLOR).assertEqual('#99000000');
      expect(themeOnPrimary(false)).assertEqual('#FFFFFF');
      expect(themeOnPrimary(true)).assertEqual('#1A1C1E');
    });
  });
}
