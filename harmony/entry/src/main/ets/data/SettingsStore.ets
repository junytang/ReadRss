import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { AppSettings, defaultSettings } from '../model/Models';
import { PREFS_NAME } from '../common/Constants';
import { Logger } from '../common/Logger';
import { bumpTick } from '../common/AppTicks';
import { migrateThemeMode, normalizeThemeMode, THEME_MODE_UNSET } from '../model/ThemeMode';

/** Small preferences wrapper, equivalent to the Android DataStore preference classes. */
/** Combine the app's own font scale slider with the system accessibility font
 *  size scale (Configuration.fontSizeScale). The product is clamped to a
 *  readable range so 1.4 × 1.3 cannot blow up layouts and the smallest
 *  combination stays legible. */
export function combinedFontScale(appScale: number, systemScale: number): number {
  const app: number = Number.isFinite(appScale) && appScale > 0 ? appScale : 1;
  const sys: number = Number.isFinite(systemScale) && systemScale > 0 ? systemScale : 1;
  const value: number = app * sys;
  return Math.max(0.6, Math.min(2.0, Math.round(value * 100) / 100));
}

class ReadYouSettingsStore {
  private pref?: preferences.Preferences;
  private cache: AppSettings = defaultSettings();
  /** System accessibility font size scale (not persisted; refreshed from the
   *  Ability configuration on start and on every configuration change). */
  private systemFontSizeScale: number = 1;

  async init(context: common.Context): Promise<void> {
    // getPreferences is @throws: fall back to in-memory defaults when the
    // preferences service is unavailable instead of aborting app startup.
    try {
      this.pref = await preferences.getPreferences(context, PREFS_NAME);
    } catch (error) {
      Logger.warn(`Preferences unavailable, using defaults: ${(error as Error).message}`);
    }
    this.cache = await this.loadCache();
    this.publishAppearance();
  }

  /**
   * Read every persisted setting (review fix 1.2): the old init awaited each
   * read in sequence, serializing ~30 Preferences round-trips on every cold
   * start. Here all reads are STARTED first (one concurrent Preferences
   * batch), then applied in order; the per-key fallback and @throws handling
   * in readBool/readInt/readString is unchanged. Fallbacks are captured from
   * the current cache before it is replaced, exactly as the old inline
   * object literal did.
   */
  private async loadCache(): Promise<AppSettings> {
    const activeAccountId: Promise<string> = this.readString('activeAccountId', this.cache.activeAccountId);
    const legacyDarkMode: Promise<boolean> = this.readBool('darkMode', false);
    const themeModeRaw: Promise<number> = this.readInt('themeMode', THEME_MODE_UNSET);
    const themeIndex: Promise<number> = this.readInt('themeIndex', this.cache.themeIndex);
    const syncOnLaunch: Promise<boolean> = this.readBool('syncOnLaunch', this.cache.syncOnLaunch);
    const markReadOnOpen: Promise<boolean> = this.readBool('markReadOnOpen', this.cache.markReadOnOpen);
    const markReadOnScroll: Promise<boolean> = this.readBool('markReadOnScroll', this.cache.markReadOnScroll);
    const keepArticleDays: Promise<number> = this.readInt('keepArticleDays', this.cache.keepArticleDays);
    const fetchBatchSize: Promise<number> = this.readInt('fetchBatchSize', this.cache.fetchBatchSize);
    const avifProxyEnabled: Promise<boolean> = this.readBool('avifProxyEnabled', this.cache.avifProxyEnabled);
    const notifyNewArticles: Promise<boolean> = this.readBool('notifyNewArticles', this.cache.notifyNewArticles);
    const allowPrivateFeedHosts: Promise<boolean> = this.readBool('allowPrivateFeedHosts', this.cache.allowPrivateFeedHosts);
    const articleTitleFontSize: Promise<number> = this.readInt('articleTitleFontSize', this.cache.articleTitleFontSize);
    const articleSummaryFontSize: Promise<number> = this.readInt('articleSummaryFontSize', this.cache.articleSummaryFontSize);
    const articleMetaFontSize: Promise<number> = this.readInt('articleMetaFontSize', this.cache.articleMetaFontSize);
    const articleFontFamily: Promise<string> = this.readString('articleFontFamily', this.cache.articleFontFamily);
    const sortUnreadEarliest: Promise<boolean> = this.readBool('sortUnreadEarliest', this.cache.sortUnreadEarliest);
    const swipeStartAction: Promise<number> = this.readInt('swipeStartAction', this.cache.swipeStartAction);
    const swipeEndAction: Promise<number> = this.readInt('swipeEndAction', this.cache.swipeEndAction);
    const showFeedIcon: Promise<boolean> = this.readBool('showFeedIcon', this.cache.showFeedIcon);
    const showFeedName: Promise<boolean> = this.readBool('showFeedName', this.cache.showFeedName);
    const showArticleImage: Promise<boolean> = this.readBool('showArticleImage', this.cache.showArticleImage);
    const articleDescLength: Promise<number> = this.readInt('articleDescLength', this.cache.articleDescLength);
    const readerBodyFontSize: Promise<number> = this.readInt('readerBodyFontSize', this.cache.readerBodyFontSize);
    const readerPageMargin: Promise<number> = this.readInt('readerPageMargin', this.cache.readerPageMargin);
    const readerLineSpacing: Promise<number> = this.readInt('readerLineSpacing', this.cache.readerLineSpacing);
    const readerFontFamily: Promise<string> = this.readString('readerFontFamily', this.cache.readerFontFamily);
    const readingTextLetterSpacing: Promise<number> = this.readNumber(
      'readingTextLetterSpacing', this.cache.readingTextLetterSpacing);
    const readingTextAlign: Promise<number> = this.readInt('readingTextAlign', this.cache.readingTextAlign);
    const systemFontScale: Promise<number> = this.readInt('systemFontScale', this.cache.systemFontScale);
    const systemFontFamily: Promise<string> = this.readString('systemFontFamily', this.cache.systemFontFamily);
    const customFontPath: Promise<string> = this.readString('customFontPath', this.cache.customFontPath);
    const customFontName: Promise<string> = this.readString('customFontName', this.cache.customFontName);
    return {
      activeAccountId: await activeAccountId,
      themeMode: migrateThemeMode(await themeModeRaw, await legacyDarkMode),
      themeIndex: await themeIndex,
      syncOnLaunch: await syncOnLaunch,
      markReadOnOpen: await markReadOnOpen,
      markReadOnScroll: await markReadOnScroll,
      keepArticleDays: await keepArticleDays,
      fetchBatchSize: await fetchBatchSize,
      avifProxyEnabled: await avifProxyEnabled,
      notifyNewArticles: await notifyNewArticles,
      allowPrivateFeedHosts: await allowPrivateFeedHosts,
      articleTitleFontSize: await articleTitleFontSize,
      articleSummaryFontSize: await articleSummaryFontSize,
      articleMetaFontSize: await articleMetaFontSize,
      articleFontFamily: await articleFontFamily,
      sortUnreadEarliest: await sortUnreadEarliest,
      swipeStartAction: await swipeStartAction,
      swipeEndAction: await swipeEndAction,
      showFeedIcon: await showFeedIcon,
      showFeedName: await showFeedName,
      showArticleImage: await showArticleImage,
      articleDescLength: await articleDescLength,
      readerBodyFontSize: await readerBodyFontSize,
      readerPageMargin: await readerPageMargin,
      readerLineSpacing: await readerLineSpacing,
      readerFontFamily: await readerFontFamily,
      readingTextLetterSpacing: await readingTextLetterSpacing,
      readingTextAlign: await readingTextAlign,
      systemFontScale: await systemFontScale,
      systemFontFamily: await systemFontFamily,
      customFontPath: await customFontPath,
      customFontName: await customFontName,
    };
  }

  private async readBool(key: string, fallback: boolean): Promise<boolean> {
    if (!this.pref) {
      return fallback;
    }
    try {
      return await this.pref.get(key, fallback) as boolean;
    } catch (error) {
      Logger.warn(`Read setting ${key} failed: ${(error as Error).message}`);
      return fallback;
    }
  }

  private async readInt(key: string, fallback: number): Promise<number> {
    if (!this.pref) {
      return fallback;
    }
    try {
      return await this.pref.get(key, fallback) as number;
    } catch (error) {
      Logger.warn(`Read setting ${key} failed: ${(error as Error).message}`);
      return fallback;
    }
  }

  /** Float-valued settings (letter spacing) share the Preferences number type
   *  with ints; this alias keeps intent clear at the call site. */
  private async readNumber(key: string, fallback: number): Promise<number> {
    return await this.readInt(key, fallback);
  }

  private async readString(key: string, fallback: string): Promise<string> {
    if (!this.pref) {
      return fallback;
    }
    try {
      return await this.pref.get(key, fallback) as string;
    } catch (error) {
      Logger.warn(`Read setting ${key} failed: ${(error as Error).message}`);
      return fallback;
    }
  }

  get(): AppSettings {
    return this.cache;
  }

  /** Publish the appearance values so the list and reader update live.
   *  Wrapped because the WorkScheduler extension process initialises this store
   *  too and has no UI state store: an exception here would abort the whole
   *  background boot and silently disable background sync. */
  private publishAppearance(): void {
    try {
    AppStorage.setOrCreate<number>('articleTitleFontSize', this.cache.articleTitleFontSize);
    AppStorage.setOrCreate<number>('articleSummaryFontSize', this.cache.articleSummaryFontSize);
    AppStorage.setOrCreate<number>('articleMetaFontSize', this.cache.articleMetaFontSize);
    AppStorage.setOrCreate<string>('articleFontFamily', this.cache.articleFontFamily);
    AppStorage.setOrCreate<boolean>('sortUnreadEarliest', this.cache.sortUnreadEarliest);
    AppStorage.setOrCreate<number>('swipeStartAction', this.cache.swipeStartAction);
    AppStorage.setOrCreate<number>('swipeEndAction', this.cache.swipeEndAction);
    AppStorage.setOrCreate<boolean>('showFeedIcon', this.cache.showFeedIcon);
    AppStorage.setOrCreate<boolean>('showFeedName', this.cache.showFeedName);
    AppStorage.setOrCreate<boolean>('showArticleImage', this.cache.showArticleImage);
    AppStorage.setOrCreate<number>('articleDescLength', this.cache.articleDescLength);
    AppStorage.setOrCreate<number>('readerBodyFontSize', this.cache.readerBodyFontSize);
    AppStorage.setOrCreate<number>('readerPageMargin', this.cache.readerPageMargin);
    AppStorage.setOrCreate<number>('readerLineSpacing', this.cache.readerLineSpacing);
    AppStorage.setOrCreate<string>('readerFontFamily', this.cache.readerFontFamily);
    AppStorage.setOrCreate<number>('readingTextLetterSpacing', this.cache.readingTextLetterSpacing);
    AppStorage.setOrCreate<number>('readingTextAlign', this.cache.readingTextAlign);
    AppStorage.setOrCreate<number>('fontScale', this.effectiveFontScale());
    AppStorage.setOrCreate<string>('systemFontFamily', this.cache.systemFontFamily);
    // Publish every setting that any page binds to, so AppStorage is always the
    // single source of truth and a change in one page updates all listeners.
    AppStorage.setOrCreate<number>('themeMode', this.cache.themeMode);
    AppStorage.setOrCreate<number>('themeIndex', this.cache.themeIndex);
    AppStorage.setOrCreate<string>('activeAccountId', this.cache.activeAccountId);
    AppStorage.setOrCreate<boolean>('syncOnLaunch', this.cache.syncOnLaunch);
    AppStorage.setOrCreate<boolean>('markReadOnOpen', this.cache.markReadOnOpen);
    AppStorage.setOrCreate<boolean>('markReadOnScroll', this.cache.markReadOnScroll);
    AppStorage.setOrCreate<number>('keepArticleDays', this.cache.keepArticleDays);
    AppStorage.setOrCreate<number>('fetchBatchSize', this.cache.fetchBatchSize);
    AppStorage.setOrCreate<boolean>('avifProxyEnabled', this.cache.avifProxyEnabled);
    AppStorage.setOrCreate<boolean>('notifyNewArticles', this.cache.notifyNewArticles);
    AppStorage.setOrCreate<boolean>('allowPrivateFeedHosts', this.cache.allowPrivateFeedHosts);
    AppStorage.setOrCreate<string>('customFontName', this.cache.customFontName);
    } catch (error) {
      // No AppStorage in the extension process.
    }
  }

  private async write(key: string, value: boolean | number | string): Promise<void> {
    if (!this.pref) {
      return;
    }
    try {
      await this.pref.put(key, value);
      await this.pref.flush();
    } catch (error) {
      Logger.warn(`Persist setting ${key} failed: ${(error as Error).message}`);
    }
  }

  /** String variant kept separate so ArkTS keeps the value type precise at
   *  each call site while sharing the @throws handling with write(). */
  private async writeString(key: string, value: string): Promise<void> {
    await this.write(key, value);
  }

  async setActiveAccountId(value: string): Promise<void> {
    this.cache.activeAccountId = value;
    AppStorage.setOrCreate<string>('activeAccountId', value);
    bumpTick('accountSwitchTick');
    await this.writeString('activeAccountId', value);
  }

  /** Persisted high-water mark for account ids (0 = never allocated yet).
   *  Kept out of AppSettings: no UI reads it, and it must survive the deletion
   *  of the highest account so the next id can never be recycled. */
  async accountIdSeq(): Promise<number> {
    return this.readInt('accountIdSeq', 0);
  }

  async setAccountIdSeq(value: number): Promise<void> {
    await this.write('accountIdSeq', value);
  }

  /** Algorithm version of the registered background tasks. A bump forces a
   *  one-time rebuild of every WorkScheduler task on the next launch. */
  async backgroundScheduleVersion(): Promise<number> {
    return this.readInt('backgroundScheduleVersion', 0);
  }

  async setBackgroundScheduleVersion(value: number): Promise<void> {
    await this.write('backgroundScheduleVersion', value);
  }

  async setThemeMode(value: number): Promise<void> {
    const mode: number = normalizeThemeMode(value);
    this.cache.themeMode = mode;
    AppStorage.setOrCreate<number>('themeMode', mode);
    await this.write('themeMode', mode);
  }

  /** Change the app-wide color palette. Every themed view binds directly to
   *  the `themeIndex` AppStorage key, so the repaint is immediate. */
  async setThemeIndex(value: number): Promise<void> {
    this.cache.themeIndex = value;
    AppStorage.setOrCreate<number>('themeIndex', value);
    await this.write('themeIndex', value);
  }

  async setSyncOnLaunch(value: boolean): Promise<void> {
    this.cache.syncOnLaunch = value;
    AppStorage.setOrCreate<boolean>('syncOnLaunch', value);
    await this.write('syncOnLaunch', value);
  }

  async setMarkReadOnOpen(value: boolean): Promise<void> {
    this.cache.markReadOnOpen = value;
    AppStorage.setOrCreate<boolean>('markReadOnOpen', value);
    await this.write('markReadOnOpen', value);
  }

  async setKeepArticleDays(value: number): Promise<void> {
    this.cache.keepArticleDays = value;
    AppStorage.setOrCreate<number>('keepArticleDays', value);
    await this.write('keepArticleDays', value);
  }

  async setMarkReadOnScroll(value: boolean): Promise<void> {
    this.cache.markReadOnScroll = value;
    // Publish so the always-mounted ArticleListView reacts immediately. A plain
    // @State there only refreshed via load()/onShown, which may not fire when
    // returning from the settings page — leaving the old value in effect.
    AppStorage.setOrCreate<boolean>('markReadOnScroll', value);
    await this.write('markReadOnScroll', value);
  }

  async setFetchBatchSize(value: number): Promise<void> {
    this.cache.fetchBatchSize = value;
    AppStorage.setOrCreate<number>('fetchBatchSize', value);
    await this.write('fetchBatchSize', value);
  }

  async setAvifProxyEnabled(value: boolean): Promise<void> {
    this.cache.avifProxyEnabled = value;
    AppStorage.setOrCreate<boolean>('avifProxyEnabled', value);
    await this.write('avifProxyEnabled', value);
  }

  async setNotifyNewArticles(value: boolean): Promise<void> {
    this.cache.notifyNewArticles = value;
    AppStorage.setOrCreate<boolean>('notifyNewArticles', value);
    await this.write('notifyNewArticles', value);
  }

  async setAllowPrivateFeedHosts(value: boolean): Promise<void> {
    this.cache.allowPrivateFeedHosts = value;
    AppStorage.setOrCreate<boolean>('allowPrivateFeedHosts', value);
    await this.write('allowPrivateFeedHosts', value);
  }

  async setCustomFontPath(value: string, name: string = ''): Promise<void> {
    this.cache.customFontPath = value;
    this.cache.customFontName = name;
    AppStorage.setOrCreate<string>('customFontName', name);
    bumpTick('fontDataTick');
    await this.writeString('customFontPath', value);
    await this.writeString('customFontName', name);
  }

  // Debounced disk writes for slider-backed settings. onChange fires every
  // frame while dragging; updating cache + AppStorage is cheap (live preview),
  // but flushing preferences on every frame is expensive. Coalesce to one
  // write after the user stops moving the slider.
  private persistTimers: Map<string, number> = new Map<string, number>();

  private scheduleWrite(key: string, value: number): void {
    const existing: number | undefined = this.persistTimers.get(key);
    if (existing !== undefined) {
      clearTimeout(existing);
    }
    const timer: number = setTimeout(() => {
      this.persistTimers.delete(key);
      this.write(key, value).catch((error: Error) => {
        Logger.error(`Persist ${key} failed: ${error.message}`);
      });
    }, 200);
    this.persistTimers.set(key, timer);
  }

  private async setNumber(key: string, value: number, apply: (v: number) => void): Promise<void> {
    apply(value);
    this.scheduleWrite(key, value);
  }

  async setArticleTitleFontSize(value: number): Promise<void> {
    await this.setNumber('articleTitleFontSize', value, (v: number) => {
      this.cache.articleTitleFontSize = v;
      AppStorage.setOrCreate<number>('articleTitleFontSize', v);
    });
  }

  async setArticleSummaryFontSize(value: number): Promise<void> {
    await this.setNumber('articleSummaryFontSize', value, (v: number) => {
      this.cache.articleSummaryFontSize = v;
      AppStorage.setOrCreate<number>('articleSummaryFontSize', v);
    });
  }

  async setArticleMetaFontSize(value: number): Promise<void> {
    await this.setNumber('articleMetaFontSize', value, (v: number) => {
      this.cache.articleMetaFontSize = v;
      AppStorage.setOrCreate<number>('articleMetaFontSize', v);
    });
  }

  async setArticleFontFamily(value: string): Promise<void> {
    this.cache.articleFontFamily = value;
    AppStorage.setOrCreate<string>('articleFontFamily', value);
    await this.writeString('articleFontFamily', value);
  }

  /** Generic boolean setter for article-list behavior toggles. */
  private async setBool(key: string, value: boolean): Promise<void> {
    AppStorage.setOrCreate<boolean>(key, value);
    await this.write(key, value);
  }

  /** Generic number setter for article-list behavior choices. */
  private async setInt(key: string, value: number): Promise<void> {
    AppStorage.setOrCreate<number>(key, value);
    await this.write(key, value);
  }

  /** Bump a tick so the visible article list reloads after a behavior change. */
  private bumpListSettings(): void {
    bumpTick('listSettingsTick');
  }

  async setSortUnreadEarliest(value: boolean): Promise<void> {
    this.cache.sortUnreadEarliest = value;
    await this.setBool('sortUnreadEarliest', value);
    this.bumpListSettings();
  }

  async setSwipeStartAction(value: number): Promise<void> {
    this.cache.swipeStartAction = value;
    await this.setInt('swipeStartAction', value);
    this.bumpListSettings();
  }

  async setSwipeEndAction(value: number): Promise<void> {
    this.cache.swipeEndAction = value;
    await this.setInt('swipeEndAction', value);
    this.bumpListSettings();
  }

  async setShowFeedIcon(value: boolean): Promise<void> {
    this.cache.showFeedIcon = value;
    await this.setBool('showFeedIcon', value);
    this.bumpListSettings();
  }

  async setShowFeedName(value: boolean): Promise<void> {
    this.cache.showFeedName = value;
    await this.setBool('showFeedName', value);
    this.bumpListSettings();
  }

  async setShowArticleImage(value: boolean): Promise<void> {
    this.cache.showArticleImage = value;
    await this.setBool('showArticleImage', value);
    this.bumpListSettings();
  }

  async setArticleDescLength(value: number): Promise<void> {
    this.cache.articleDescLength = value;
    await this.setInt('articleDescLength', value);
    this.bumpListSettings();
  }

  async setReaderBodyFontSize(value: number): Promise<void> {
    await this.setNumber('readerBodyFontSize', value, (v: number) => {
      this.cache.readerBodyFontSize = v;
      AppStorage.setOrCreate<number>('readerBodyFontSize', v);
    });
  }

  async setReaderPageMargin(value: number): Promise<void> {
    await this.setNumber('readerPageMargin', value, (v: number) => {
      this.cache.readerPageMargin = v;
      AppStorage.setOrCreate<number>('readerPageMargin', v);
    });
  }

  async setReaderLineSpacing(value: number): Promise<void> {
    await this.setNumber('readerLineSpacing', value, (v: number) => {
      this.cache.readerLineSpacing = v;
      AppStorage.setOrCreate<number>('readerLineSpacing', v);
    });
  }

  async setReadingTextLetterSpacing(value: number): Promise<void> {
    await this.setNumber('readingTextLetterSpacing', value, (v: number) => {
      this.cache.readingTextLetterSpacing = v;
      AppStorage.setOrCreate<number>('readingTextLetterSpacing', v);
    });
  }

  async setReadingTextAlign(value: number): Promise<void> {
    this.cache.readingTextAlign = value;
    AppStorage.setOrCreate<number>('readingTextAlign', value);
    await this.write('readingTextAlign', value);
  }

  async setReaderFontFamily(value: string): Promise<void> {
    this.cache.readerFontFamily = value;
    AppStorage.setOrCreate<string>('readerFontFamily', value);
    await this.writeString('readerFontFamily', value);
  }

  /** Effective scale applied to every font size: app slider × system scale. */
  effectiveFontScale(): number {
    return combinedFontScale(this.cache.systemFontScale, this.systemFontSizeScale);
  }

  /** Called by EntryAbility with Configuration.fontSizeScale. Re-publishes
   *  `fontScale` only when the effective value actually changed. */
  setSystemFontSizeScale(scale: number): void {
    const next: number = Number.isFinite(scale) && scale > 0 ? scale : 1;
    if (next === this.systemFontSizeScale) {
      return;
    }
    this.systemFontSizeScale = next;
    try {
      AppStorage.setOrCreate<number>('fontScale', this.effectiveFontScale());
    } catch (error) {
      // No AppStorage in the background extension process.
    }
  }

  async setSystemFontScale(value: number): Promise<void> {
    this.cache.systemFontScale = value;
    AppStorage.setOrCreate<number>('fontScale', this.effectiveFontScale());
    this.scheduleWrite('systemFontScale', value);
  }

  async setSystemFontFamily(value: string): Promise<void> {
    this.cache.systemFontFamily = value;
    AppStorage.setOrCreate<string>('systemFontFamily', value);
    await this.writeString('systemFontFamily', value);
  }
}

export const settingsStore: ReadYouSettingsStore = new ReadYouSettingsStore();
