/**
 * App-wide color themes (reading themes).
 *
 * A theme is NOT just an accent color: it is the whole surface the user reads
 * on — page background, card surface, body text, secondary text, dividers,
 *  selection tint and accent. The sixteen presets are tuned for long-form
 *  reading and each has a dark variant, so the existing dark-mode switch keeps
 *  working on top of any theme.
 *
 * Ordering rule: palettes are sorted by the ACCENT (primary/highlight) hue
 * ascending, so the selector swatch row reads like a color wheel — neutral,
 * red, brown, orange, gold, olive, green, teal, cyan, blue, indigo, purple,
 * magenta, pink. Blue stays the default palette even though it is no longer at
 * index 0.
 *
 * Mirrors the spirit of Android's five "basic color" palettes, but the HarmonyOS
 * port has no Material You dynamic color: every role below is an explicit,
 * hand-picked value. The module is platform-free (no UI / no AppStorage writes)
 * so it can be unit tested directly.
 */

export interface ThemePalette {
  key: string;
  /** Resource key for the palette's display name (see common/I18n). */
  nameKey: string;
  /** Vivid seed color used for the selector swatch. */
  seed: string;
  // Light mode roles.
  bgLight: string;
  surfaceLight: string;
  textLight: string;
  secondaryLight: string;
  readTextLight: string;
  dividerLight: string;
  selectedBgLight: string;
  primaryLight: string;
  starLight: string;
  // Dark mode roles (blue's dark set matches the pre-theme dark colors).
  bgDark: string;
  surfaceDark: string;
  textDark: string;
  secondaryDark: string;
  readTextDark: string;
  dividerDark: string;
  selectedBgDark: string;
  primaryDark: string;
  starDark: string;
}

export const THEME_PALETTES: ThemePalette[] = [
  // --- Neutral accent (no hue) leads the wheel. ---
  {
    key: 'gray', nameKey: 'theme_name_gray', seed: '#8C7A66',
    bgLight: '#F0EFED', surfaceLight: '#F9F8F6',
    textLight: '#2A2927', secondaryLight: '#6B6863', readTextLight: '#98948E',
    dividerLight: '#DFDCD8',
    selectedBgLight: '#E7E3DD', primaryLight: '#6D5A45', starLight: '#B78A36',
    bgDark: '#181715', surfaceDark: '#22201E',
    textDark: '#E8E5E0', secondaryDark: '#A6A19A', readTextDark: '#7E7A74',
    dividerDark: '#322F2B',
    selectedBgDark: '#403A33', primaryDark: '#C4A98C', starDark: '#C7A269',
  },
  // --- Warm accents, hue ascending (red → orange → gold). ---
  {
    key: 'crimson', nameKey: 'theme_name_crimson', seed: '#B04438',
    bgLight: '#F8ECE9', surfaceLight: '#FBF3F1',
    textLight: '#332220', secondaryLight: '#73605B', readTextLight: '#A38F8A',
    dividerLight: '#EBDAD5',
    selectedBgLight: '#F2DCD6', primaryLight: '#A84438', starLight: '#C08A2E',
    bgDark: '#191211', surfaceDark: '#231A18',
    textDark: '#EEE2DF', secondaryDark: '#AA9791', readTextDark: '#7C6C67',
    dividerDark: '#352926',
    selectedBgDark: '#4A2C28', primaryDark: '#E28B7C', starDark: '#D3A45E',
  },
  {
    key: 'coffee', nameKey: 'theme_name_coffee', seed: '#7A5230',
    bgLight: '#EFE8DE', surfaceLight: '#F7F1E9',
    textLight: '#2E261E', secondaryLight: '#6A5C4C', readTextLight: '#98897A',
    dividerLight: '#E1D5C4',
    selectedBgLight: '#E9DAC7', primaryLight: '#6E4B2E', starLight: '#B8862B',
    bgDark: '#171310', surfaceDark: '#211C17',
    textDark: '#ECE5DB', secondaryDark: '#A8998A', readTextDark: '#7A6E62',
    dividerDark: '#332C24',
    selectedBgDark: '#453527', primaryDark: '#C99F72', starDark: '#D3A45E',
  },
  {
    // Orange highlight on a warm yellow page: the background/surface pair is
    // tuned one step yellower than sepia so the two sit as neighbours.
    key: 'orange', nameKey: 'theme_name_orange', seed: '#E8862E',
    bgLight: '#F6ECD0', surfaceLight: '#FBF3DC',
    textLight: '#3B3222', secondaryLight: '#7C6B4E', readTextLight: '#A8957A',
    dividerLight: '#E7D9B6',
    selectedBgLight: '#F2E0B4', primaryLight: '#BB6B10', starLight: '#C98A1E',
    bgDark: '#1D1810', surfaceDark: '#2A2215',
    textDark: '#F0E6CD', secondaryDark: '#AE9E7E', readTextDark: '#7E7157',
    dividerDark: '#3E3420',
    selectedBgDark: '#4E3C1E', primaryDark: '#F5A94F', starDark: '#E8A93F',
  },
  {
    // Deep gold accent on the classic cream page.
    key: 'sepia', nameKey: 'theme_name_sepia', seed: '#C9A227',
    bgLight: '#F5EFE2', surfaceLight: '#FDF9F0',
    textLight: '#3A3125', secondaryLight: '#786B58', readTextLight: '#A2957E',
    dividerLight: '#E3D8C2',
    selectedBgLight: '#EEE0C2', primaryLight: '#8F6A12', starLight: '#B8862B',
    bgDark: '#1B1712', surfaceDark: '#262019',
    textDark: '#EDE3D4', secondaryDark: '#A99C87', readTextDark: '#7A6E5D',
    dividerDark: '#3A3025',
    selectedBgDark: '#4A3A26', primaryDark: '#D9A566', starDark: '#D9A566',
  },
  {
    key: 'olive', nameKey: 'theme_name_olive', seed: '#7A8434',
    bgLight: '#F0EEDD', surfaceLight: '#F7F5E8',
    textLight: '#2A2B1C', secondaryLight: '#68684E', readTextLight: '#96967B',
    dividerLight: '#E2DFC6',
    selectedBgLight: '#E9E5C8', primaryLight: '#6C7434', starLight: '#B8862B',
    bgDark: '#161511', surfaceDark: '#201F18',
    textDark: '#EBE9DA', secondaryDark: '#A8A68B', readTextDark: '#7B7A66',
    dividerDark: '#302F24',
    selectedBgDark: '#42432B', primaryDark: '#B9C36E', starDark: '#D3A45E',
  },
  // --- Green / teal / cyan accents, hue ascending. ---
  {
    key: 'green', nameKey: 'theme_name_green', seed: '#4CAF7D',
    bgLight: '#EEF3EC', surfaceLight: '#F8FAF7',
    textLight: '#243027', secondaryLight: '#5F7363', readTextLight: '#91A093',
    dividerLight: '#D8E3D8',
    selectedBgLight: '#DDEBD9', primaryLight: '#2F7D4F', starLight: '#B8862B',
    bgDark: '#131A15', surfaceDark: '#1C261F',
    textDark: '#E2EBE3', secondaryDark: '#9BB0A0', readTextDark: '#738578',
    dividerDark: '#2A3A2E',
    selectedBgDark: '#2F4A37', primaryDark: '#81C995', starDark: '#C9A45B',
  },
  {
    key: 'mint', nameKey: 'theme_name_mint', seed: '#2F8563',
    bgLight: '#E7F2EA', surfaceLight: '#F0F8F2',
    textLight: '#203026', secondaryLight: '#54705C', readTextLight: '#8BA695',
    dividerLight: '#D5E5D9',
    selectedBgLight: '#D5EBDC', primaryLight: '#2F8563', starLight: '#C08A2E',
    bgDark: '#111A14', surfaceDark: '#19241D',
    textDark: '#E1EBE4', secondaryDark: '#93AC9B', readTextDark: '#6C8375',
    dividerDark: '#26332B',
    selectedBgDark: '#264A38', primaryDark: '#7CC9A4', starDark: '#D3A45E',
  },
  {
    key: 'teal', nameKey: 'theme_name_teal', seed: '#1E8A82',
    bgLight: '#EAF3F1', surfaceLight: '#F5F9F8',
    textLight: '#1E2C2A', secondaryLight: '#556B67', readTextLight: '#8CA19D',
    dividerLight: '#D7E6E2',
    selectedBgLight: '#D7EBE5', primaryLight: '#1E7D75', starLight: '#C08A2E',
    bgDark: '#111A19', surfaceDark: '#182422',
    textDark: '#E1EDE9', secondaryDark: '#93ABA5', readTextDark: '#6B827D',
    dividerDark: '#253431',
    selectedBgDark: '#254A45', primaryDark: '#6FD0C6', starDark: '#D3A45E',
  },
  {
    key: 'ice', nameKey: 'theme_name_ice', seed: '#237B8A',
    bgLight: '#EFF5F6', surfaceLight: '#F7FAFB',
    textLight: '#1C2A2E', secondaryLight: '#54666C', readTextLight: '#8FA0A5',
    dividerLight: '#DCE7E9',
    selectedBgLight: '#DCEBED', primaryLight: '#237B8A', starLight: '#C08A2E',
    bgDark: '#12181A', surfaceDark: '#1A2225',
    textDark: '#E2EAEC', secondaryDark: '#96A7AC', readTextDark: '#6E7F84',
    dividerDark: '#28343A',
    selectedBgDark: '#2A4650', primaryDark: '#7BC5D4', starDark: '#D3A45E',
  },
  // --- Blue / indigo accents. ---
  {
    key: 'slate', nameKey: 'theme_name_slate', seed: '#3E6478',
    bgLight: '#ECF0F2', surfaceLight: '#F4F6F8',
    textLight: '#202A30', secondaryLight: '#57646D', readTextLight: '#8B98A1',
    dividerLight: '#D9E0E4',
    selectedBgLight: '#DAE5EB', primaryLight: '#3E6478', starLight: '#C08A2E',
    bgDark: '#131719', surfaceDark: '#1B2124',
    textDark: '#E2E8EC', secondaryDark: '#96A3AC', readTextDark: '#6F7C85',
    dividerDark: '#293339',
    selectedBgDark: '#2E4553', primaryDark: '#8FB6CC', starDark: '#D3A45E',
  },
  {
    // Default accent: the pre-theme brand blue, kept byte-for-byte.
    key: 'blue', nameKey: 'theme_name_blue', seed: '#2663D6',
    bgLight: '#F7F8FA', surfaceLight: '#FFFFFF',
    textLight: '#1A1C1E', secondaryLight: '#5E636A', readTextLight: '#9AA0A6',
    dividerLight: '#ECEFF2',
    selectedBgLight: '#E8F0FE', primaryLight: '#2663D6', starLight: '#F9A825',
    bgDark: '#15171A', surfaceDark: '#1F2226',
    textDark: '#E8EAED', secondaryDark: '#9AA0A6', readTextDark: '#6B7076',
    dividerDark: '#2A2D31',
    selectedBgDark: '#3A4657', primaryDark: '#8AB4F8', starDark: '#F9A825',
  },
  {
    key: 'indigo', nameKey: 'theme_name_indigo', seed: '#4A55B0',
    bgLight: '#EDEFF9', surfaceLight: '#F6F7FC',
    textLight: '#1F2233', secondaryLight: '#585E7C', readTextLight: '#8C91A8',
    dividerLight: '#DBDFEE',
    selectedBgLight: '#E0E3F5', primaryLight: '#424FA6', starLight: '#C08A2E',
    bgDark: '#12141F', surfaceDark: '#1A1D2B',
    textDark: '#E4E6F2', secondaryDark: '#979DBB', readTextDark: '#70768F',
    dividerDark: '#272B3D',
    selectedBgDark: '#2C3352', primaryDark: '#9FA9F0', starDark: '#D3A45E',
  },
  // --- Purple / magenta / pink accents close the hue wheel. ---
  {
    key: 'lilac', nameKey: 'theme_name_lilac', seed: '#7B5EA7',
    bgLight: '#F1EDF6', surfaceLight: '#F8F5FB',
    textLight: '#2A2436', secondaryLight: '#655C77', readTextLight: '#958CA8',
    dividerLight: '#E2DAEC',
    selectedBgLight: '#E6DCEF', primaryLight: '#74569E', starLight: '#C08A2E',
    bgDark: '#161319', surfaceDark: '#1F1B25',
    textDark: '#E9E4EF', secondaryDark: '#A49BB5', readTextDark: '#767085',
    dividerDark: '#302A3B',
    selectedBgDark: '#3F3352', primaryDark: '#BBA0DE', starDark: '#D3A45E',
  },
  {
    key: 'magenta', nameKey: 'theme_name_magenta', seed: '#B03E7E',
    bgLight: '#F8EDF3', surfaceLight: '#FCF5F9',
    textLight: '#33212D', secondaryLight: '#755E6C', readTextLight: '#A38C99',
    dividerLight: '#EBDAE4',
    selectedBgLight: '#F3DAE7', primaryLight: '#A43A73', starLight: '#C08A2E',
    bgDark: '#1A1217', surfaceDark: '#241920',
    textDark: '#EFE2E9', secondaryDark: '#AC94A1', readTextDark: '#7E6874',
    dividerDark: '#362830',
    selectedBgDark: '#4A2B3D', primaryDark: '#E48FBE', starDark: '#D3A45E',
  },
  {
    key: 'sakura', nameKey: 'theme_name_sakura', seed: '#C24D62',
    bgLight: '#F8EEEE', surfaceLight: '#FCF6F6',
    textLight: '#33242A', secondaryLight: '#715F66', readTextLight: '#A18D93',
    dividerLight: '#EBDBDD',
    selectedBgLight: '#F2DCE0', primaryLight: '#B94A5E', starLight: '#C08A2E',
    bgDark: '#1A1415', surfaceDark: '#241C1E',
    textDark: '#EFE4E6', secondaryDark: '#AA969B', readTextDark: '#7C6A70',
    dividerDark: '#372C2E',
    selectedBgDark: '#4E3038', primaryDark: '#E58FA0', starDark: '#D3A45E',
  },
];

/** Default is blue — matches the pre-theme light/dark colors exactly. Not at
 *  index 0 because palettes are hue-sorted. */
export const DEFAULT_THEME_INDEX: number = 11;

/** Semantic danger color (delete actions, error text). Not palette-tinted. */
export const DANGER_COLOR: string = '#D93025';

/** Modal scrim drawn over the page behind confirm dialogs / drawers. */
export const SCRIM_COLOR: string = '#99000000';

/** Resolve a palette, clamping out-of-range / legacy stored values to blue. */
export function paletteAt(index: number): ThemePalette {
  if (!Number.isInteger(index) || index < 0 || index >= THEME_PALETTES.length) {
    return THEME_PALETTES[DEFAULT_THEME_INDEX];
  }
  return THEME_PALETTES[index];
}

/** Page background (list, settings, reader chrome). */
export function themeBackground(index: number, dark: boolean): string {
  const p: ThemePalette = paletteAt(index);
  return dark ? p.bgDark : p.bgLight;
}

/** Card / row surface. */
export function themeSurface(index: number, dark: boolean): string {
  const p: ThemePalette = paletteAt(index);
  return dark ? p.surfaceDark : p.surfaceLight;
}

/** Primary body text. */
export function themeText(index: number, dark: boolean): string {
  const p: ThemePalette = paletteAt(index);
  return dark ? p.textDark : p.textLight;
}

/** Secondary / hint text. */
export function themeSecondary(index: number, dark: boolean): string {
  const p: ThemePalette = paletteAt(index);
  return dark ? p.secondaryDark : p.secondaryLight;
}

/** De-emphasized text for already-read articles. */
export function themeReadText(index: number, dark: boolean): string {
  const p: ThemePalette = paletteAt(index);
  return dark ? p.readTextDark : p.readTextLight;
}

/** Thin divider inside grouped cards. */
export function themeDivider(index: number, dark: boolean): string {
  const p: ThemePalette = paletteAt(index);
  return dark ? p.dividerDark : p.dividerLight;
}

/** Accent / primary color (buttons, checkmarks, links, controls). */
export function themePrimary(index: number, dark: boolean): string {
  const p: ThemePalette = paletteAt(index);
  return dark ? p.primaryDark : p.primaryLight;
}

/** Text/icon color drawn on top of themePrimary(): the dark-mode accents are
 *  light, so their "on" color is dark; light-mode accents take white. */
export function themeOnPrimary(dark: boolean): string {
  return dark ? '#1A1C1E' : '#FFFFFF';
}

/** Tinted background of a selected row / chip. */
export function themeSelectedBg(index: number, dark: boolean): string {
  const p: ThemePalette = paletteAt(index);
  return dark ? p.selectedBgDark : p.selectedBgLight;
}

/** Star color (semantic, but tinted per theme). */
export function themeStar(index: number, dark: boolean): string {
  const p: ThemePalette = paletteAt(index);
  return dark ? p.starDark : p.starLight;
}

/** Reader link color follows the active accent. */
export function themeLink(index: number, dark: boolean): string {
  return themePrimary(index, dark);
}

/** Reader body background — same as the page background. */
export function themeReaderBg(index: number, dark: boolean): string {
  return themeBackground(index, dark);
}
