import { describe, it, expect } from '@ohos/hypium';
import { settingsStore } from '../main/ets/data/SettingsStore';
import { AppSettings, defaultSettings } from '../main/ets/model/Models';
import { THEME_MODE_AUTO, THEME_MODE_DARK } from '../main/ets/model/ThemeMode';

interface PrefField { pref: Object | undefined; }
interface LoadCacheField { loadCache(): Promise<AppSettings>; }

/** In-memory preferences stand-in: get/put/delete/flush backed by a Map. */
class FakePref {
  data: Map<string, Object> = new Map<string, Object>();
  writes: number = 0;
  get(key: string, def: Object): Promise<Object> {
    return Promise.resolve(this.data.has(key) ? this.data.get(key) as Object : def);
  }
  put(key: string, value: Object): Promise<void> {
    this.data.set(key, value);
    return Promise.resolve();
  }
  flush(): Promise<void> { this.writes++; return Promise.resolve(); }
  delete(key: string): Promise<void> { this.data.delete(key); return Promise.resolve(); }
}

/**
 * Gated preferences stand-in (review fix 1.2): get() only resolves when
 * released, so a test can observe how many reads were STARTED before any
 * completed. Serial reads start exactly one; the parallel loadCache() starts
 * every key up front.
 */
class GatedPref {
  data: Map<string, Object> = new Map<string, Object>();
  started: string[] = [];
  private gates: Array<() => void> = [];
  get(key: string, def: Object): Promise<Object> {
    this.started.push(key);
    return new Promise<Object>((resolve: (value: Object) => void): void => {
      this.gates.push((): void => {
        resolve(this.data.has(key) ? this.data.get(key) as Object : def);
      });
    });
  }
  put(key: string, value: Object): Promise<void> {
    this.data.set(key, value);
    return Promise.resolve();
  }
  flush(): Promise<void> { return Promise.resolve(); }
  delete(key: string): Promise<void> { this.data.delete(key); return Promise.resolve(); }
  releaseAll(): void {
    const pending: Array<() => void> = this.gates;
    this.gates = [];
    for (const gate of pending) {
      gate();
    }
  }
}

export default function settingsStoreTest(): void {
  describe('SettingsStore setters (no pref / cache+AppStorage)', () => {
    it('default cache matches defaultSettings', 0, () => {
      const s = settingsStore.get();
      expect(s.fetchBatchSize).assertEqual(defaultSettings().fetchBatchSize);
    });

    it('setThemeMode updates cache and AppStorage', 0, async () => {
      await settingsStore.setThemeMode(THEME_MODE_DARK);
      expect(settingsStore.get().themeMode).assertEqual(THEME_MODE_DARK);
      expect(AppStorage.get<number>('themeMode') ?? -1).assertEqual(THEME_MODE_DARK);
      await settingsStore.setThemeMode(THEME_MODE_AUTO);
      expect(settingsStore.get().themeMode).assertEqual(THEME_MODE_AUTO);
      expect(AppStorage.get<number>('themeMode') ?? -1).assertEqual(THEME_MODE_AUTO);
    });

    it('setThemeIndex updates cache and AppStorage', 0, async () => {
      await settingsStore.setThemeIndex(3);
      expect(settingsStore.get().themeIndex).assertEqual(3);
      expect(AppStorage.get<number>('themeIndex') ?? -1).assertEqual(3);
      await settingsStore.setThemeIndex(0);
      expect(AppStorage.get<number>('themeIndex') ?? -1).assertEqual(0);
    });

    it('setFetchBatchSize updates cache and AppStorage', 0, async () => {
      await settingsStore.setFetchBatchSize(250);
      expect(settingsStore.get().fetchBatchSize).assertEqual(250);
      expect(AppStorage.get<number>('fetchBatchSize') ?? 0).assertEqual(250);
      await settingsStore.setFetchBatchSize(100);
    });

    it('setMarkReadOnScroll publishes to AppStorage', 0, async () => {
      await settingsStore.setMarkReadOnScroll(true);
      expect(AppStorage.get<boolean>('markReadOnScroll') ?? false).assertTrue();
      await settingsStore.setMarkReadOnScroll(false);
    });

    it('behavior setters bump listSettingsTick', 0, async () => {
      AppStorage.setOrCreate<number>('listSettingsTick', 0);
      await settingsStore.setSortUnreadEarliest(true);
      expect((AppStorage.get<number>('listSettingsTick') ?? 0) > 0).assertTrue();
      expect(settingsStore.get().sortUnreadEarliest).assertTrue();
      await settingsStore.setSortUnreadEarliest(false);
    });

    it('setSwipeStartAction updates cache and AppStorage', 0, async () => {
      await settingsStore.setSwipeStartAction(2);
      expect(settingsStore.get().swipeStartAction).assertEqual(2);
      expect(AppStorage.get<number>('swipeStartAction') ?? 0).assertEqual(2);
      await settingsStore.setSwipeStartAction(1);
    });

    it('number setters apply to cache and AppStorage immediately', 0, async () => {
      await settingsStore.setArticleTitleFontSize(22);
      expect(settingsStore.get().articleTitleFontSize).assertEqual(22);
      expect(AppStorage.get<number>('articleTitleFontSize') ?? 0).assertEqual(22);
      await settingsStore.setArticleTitleFontSize(17);
    });

    it('setReaderFontFamily updates cache and AppStorage', 0, async () => {
      await settingsStore.setReaderFontFamily('serif');
      expect(settingsStore.get().readerFontFamily).assertEqual('serif');
      expect(AppStorage.get<string>('readerFontFamily') ?? '').assertEqual('serif');
      await settingsStore.setReaderFontFamily('sans-serif');
    });

    it('setReadingTextLetterSpacing updates cache and AppStorage', 0, async () => {
      await settingsStore.setReadingTextLetterSpacing(1.3);
      expect(settingsStore.get().readingTextLetterSpacing).assertEqual(1.3);
      expect(AppStorage.get<number>('readingTextLetterSpacing') ?? 0).assertEqual(1.3);
      await settingsStore.setReadingTextLetterSpacing(0.5);
    });

    it('setReadingTextAlign updates cache and AppStorage', 0, async () => {
      await settingsStore.setReadingTextAlign(3);
      expect(settingsStore.get().readingTextAlign).assertEqual(3);
      expect(AppStorage.get<number>('readingTextAlign') ?? -1).assertEqual(3);
      await settingsStore.setReadingTextAlign(0);
    });
  });

  describe('SettingsStore persistence with injected prefs', () => {
    it('setThemeMode persists themeMode to preferences (put+flush)', 0, async () => {
      const fake: FakePref = new FakePref();
      (settingsStore as object as PrefField).pref = fake as object;
      await settingsStore.setThemeMode(THEME_MODE_DARK);
      expect(fake.data.has('themeMode')).assertTrue();
      expect(fake.data.get('themeMode') as number).assertEqual(THEME_MODE_DARK);
      expect(fake.writes >= 1).assertTrue();
      (settingsStore as object as PrefField).pref = undefined;
      await settingsStore.setThemeMode(THEME_MODE_AUTO);
    });

    it('setThemeIndex persists to preferences', 0, async () => {
      const fake: FakePref = new FakePref();
      (settingsStore as object as PrefField).pref = fake as object;
      await settingsStore.setThemeIndex(2);
      expect(fake.data.get('themeIndex') as number).assertEqual(2);
      (settingsStore as object as PrefField).pref = undefined;
      await settingsStore.setThemeIndex(0);
    });

    it('setCustomFontPath persists path and name', 0, async () => {
      const fake: FakePref = new FakePref();
      (settingsStore as object as PrefField).pref = fake as object;
      await settingsStore.setCustomFontPath('/tmp/font.ttf', 'MyFont');
      expect(fake.data.get('customFontPath') as string).assertEqual('/tmp/font.ttf');
      expect(fake.data.get('customFontName') as string).assertEqual('MyFont');
      (settingsStore as object as PrefField).pref = undefined;
    });

    it('letter spacing and align persist to preferences', 0, async () => {
      const fake: FakePref = new FakePref();
      (settingsStore as object as PrefField).pref = fake as object;
      await settingsStore.setReadingTextLetterSpacing(2.2);
      await settingsStore.setReadingTextAlign(2);
      // Letter spacing is debounced; align writes immediately.
      await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 260); });
      expect(fake.data.get('readingTextLetterSpacing') as number).assertEqual(2.2);
      expect(fake.data.get('readingTextAlign') as number).assertEqual(2);
      (settingsStore as object as PrefField).pref = undefined;
      await settingsStore.setReadingTextLetterSpacing(0.5);
      await settingsStore.setReadingTextAlign(0);
      await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 260); });
    });
  });

  describe('SettingsStore.init parallel reads (review fix 1.2)', () => {
    it('loadCache starts every pref read before any of them resolves', 0, async () => {
      const gate: GatedPref = new GatedPref();
      gate.data.set('darkMode', true);
      gate.data.set('fetchBatchSize', 77);
      (settingsStore as object as PrefField).pref = gate as object;
      const loader = settingsStore as object as LoadCacheField;
      const loading: Promise<AppSettings> = loader.loadCache();
      // The old serial init awaited each read in order, so only ONE key
      // would be in flight here. Parallel start means every key is already
      // requested while none has resolved (gates are still closed).
      expect(gate.started.length >= 20).assertTrue();
      gate.releaseAll();
      const settings: AppSettings = await loading;
      // Values from prefs are applied; untouched keys keep their defaults.
      expect(settings.themeMode).assertEqual(THEME_MODE_DARK);
      expect(settings.fetchBatchSize).assertEqual(77);
      expect(settings.readerPageMargin).assertEqual(defaultSettings().readerPageMargin);
      (settingsStore as object as PrefField).pref = undefined;
    });
  });
}
