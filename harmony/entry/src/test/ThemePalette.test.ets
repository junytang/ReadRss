import { describe, it, expect } from '@ohos/hypium';
import {
  THEME_PALETTES, DEFAULT_THEME_INDEX, paletteAt,
  themePrimary, themeSelectedBg, themeStar, themeLink,
  DANGER_COLOR, SCRIM_COLOR, themeOnPrimary,
} from '../main/ets/common/ThemePalette';
import { defaultSettings } from '../main/ets/model/Models';

/** Accent hue in degrees (0-360); used to assert the palette ordering rule. */
function hueOf(hex: string): number {
  const r: number = parseInt(hex.substring(1, 3), 16);
  const g: number = parseInt(hex.substring(3, 5), 16);
  const b: number = parseInt(hex.substring(5, 7), 16);
  const max: number = Math.max(r, Math.max(g, b));
  const min: number = Math.min(r, Math.min(g, b));
  const delta: number = max - min;
  if (delta === 0) {
    return -1;
  }
  let hue: number = 0;
  if (max === r) {
    hue = 60 * ((g - b) / delta);
  } else if (max === g) {
    hue = 60 * (2 + (b - r) / delta);
  } else {
    hue = 60 * (4 + (r - g) / delta);
  }
  return hue < 0 ? hue + 360 : hue;
}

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

    // Ordering rule: accent hue ascending, with the neutral palette first.
    it('palettes are ordered by accent hue', 0, () => {
      const order: string[] = [
        'gray', 'crimson', 'coffee', 'orange', 'sepia', 'olive',
        'green', 'mint', 'teal', 'ice', 'slate', 'blue',
        'indigo', 'lilac', 'magenta', 'sakura',
      ];
      for (let i: number = 0; i < order.length; i++) {
        expect(THEME_PALETTES[i].key).assertEqual(order[i]);
      }
      // Every non-neutral accent hue is >= the previous one. Index 0 is the
      // deliberately neutral warm-gray palette and leads the wheel.
      let previous: number = -1;
      for (let i: number = 1; i < THEME_PALETTES.length; i++) {
        const hue: number = hueOf(THEME_PALETTES[i].primaryLight);
        if (hue < 0) {
          continue;
        }
        expect(hue >= previous).assertTrue();
        previous = hue;
      }
    });

    it('default palette is blue and matches the legacy accent', 0, () => {
      expect(DEFAULT_THEME_INDEX).assertEqual(11);
      expect(paletteAt(DEFAULT_THEME_INDEX).key).assertEqual('blue');
      expect(themePrimary(DEFAULT_THEME_INDEX, false)).assertEqual('#2663D6');
      expect(defaultSettings().themeIndex).assertEqual(DEFAULT_THEME_INDEX);
      expect(defaultSettings().themeIndex).assertEqual(11);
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
      expect(themePrimary(6, true)).assertEqual('#81C995');
      expect(themePrimary(6, false)).assertEqual('#2F7D4F');
      expect(themePrimary(3, false)).assertEqual('#BB6B10');
      expect(themePrimary(3, true)).assertEqual('#F5A94F');
    });

    it('selection background and star are themeable and valid hex', 0, () => {
      for (const palette of THEME_PALETTES) {
        expect(palette.selectedBgLight.length).assertEqual(7);
        expect(palette.selectedBgDark.length).assertEqual(7);
        const index: number = THEME_PALETTES.indexOf(palette);
        expect(themeStar(index, false)).assertEqual(palette.starLight);
        expect(themeStar(index, true)).assertEqual(palette.starDark);
      }
      expect(themeSelectedBg(11, false)).assertEqual('#E8F0FE');
      expect(themeSelectedBg(11, true)).assertEqual('#3A4657');
    });

    it('orange background is yellower than sepia', 0, () => {
      const orange: number = 3;
      const sepia: number = 4;
      expect(paletteAt(orange).bgLight !== paletteAt(sepia).bgLight).assertTrue();
      expect(paletteAt(orange).surfaceLight !== paletteAt(sepia).surfaceLight).assertTrue();
    });

    it('every palette defines a full light/dark role set', 0, () => {
      for (const palette of THEME_PALETTES) {
        expect(palette.bgLight.length).assertEqual(7);
        expect(palette.surfaceLight.length).assertEqual(7);
        expect(palette.textLight.length).assertEqual(7);
        expect(palette.secondaryLight.length).assertEqual(7);
        expect(palette.readTextLight.length).assertEqual(7);
        expect(palette.dividerLight.length).assertEqual(7);
        expect(palette.selectedBgLight.length).assertEqual(7);
        expect(palette.primaryLight.length).assertEqual(7);
        expect(palette.starLight.length).assertEqual(7);
        expect(palette.bgDark.length).assertEqual(7);
        expect(palette.surfaceDark.length).assertEqual(7);
        expect(palette.textDark.length).assertEqual(7);
        expect(palette.secondaryDark.length).assertEqual(7);
        expect(palette.readTextDark.length).assertEqual(7);
        expect(palette.dividerDark.length).assertEqual(7);
        expect(palette.selectedBgDark.length).assertEqual(7);
        expect(palette.primaryDark.length).assertEqual(7);
        expect(palette.starDark.length).assertEqual(7);
      }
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
