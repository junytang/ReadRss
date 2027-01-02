import { AbilityConstant, Configuration, ConfigurationConstant, systemConfiguration, UIAbility, Want } from '@kit.AbilityKit';
import { resourceManager } from '@kit.LocalizationKit';
import { window, display } from '@kit.ArkUI';
import { deviceInfo, settings } from '@kit.BasicServicesKit';
import { database } from '../data/Database';
import { settingsStore } from '../data/SettingsStore';
import { accountRepository } from '../account/AccountRepository';
import { rssRepository } from '../rss/RssRepository';
import { readStatusStore } from '../rss/ReadStatusStore';
import { gReaderTokenStore } from '../rss/GReaderTokenStore';
import { rescheduleAll as rescheduleBackgroundSync } from '../rss/BackgroundSyncScheduler';
import { shouldSyncOnStart } from '../rss/BackgroundScheduleRules';
import { setAppIconBadge } from '../common/AppBadge';
import { publishAppForeground } from '../common/ForegroundBus';
import { FILTER_UNREAD } from '../common/Constants';
import { Logger } from '../common/Logger';
import { initI18n, refreshI18n } from '../common/I18n';
import { WindowInsets } from '../common/WindowInsets';
import { bumpTick } from '../common/AppTicks';
import { systemBarTheme } from '../common/SystemBarTheme';
import { startupInit } from '../common/StartupInit';
import { AppRouter } from '../common/AppRouter';
import { refreshWidgets } from '../common/WidgetData';
import { resolveDarkMode, THEME_MODE_AUTO, THEME_MODE_DARK } from '../model/ThemeMode';

export default class EntryAbility extends UIAbility {
  private mainWindow?: window.Window;
  private avoidAreaCallback?: () => void;
  private sizeChangeCallback?: (data: window.Size) => void;
  private foldCallback?: (status: display.FoldStatus) => void;
  // System's own light/dark mode, independent of the app's overridden color
  // mode. Auto theme resolves against this; dark mode stays forced dark.
  private systemDarkMode: boolean = false;
  private systemConfigCallback?: systemConfiguration.UpdatedCallback;

  /** Whether the current device is a large-screen form factor (tablet / 2in1,
   *  or an unfolded foldable). Only these may use the two-pane split layout;
   *  a plain phone rotated to landscape must NOT enter split mode. */
  private computeWideFormFactor(): boolean {
    try {
      const type: string = deviceInfo.deviceType;
      if (type === 'tablet' || type === '2in1') {
        return true;
      }
    } catch (error) {
      Logger.warn(`deviceType unavailable: ${(error as Error).message}`);
    }
    try {
      if (display.isFoldable()) {
        return display.getFoldStatus() === display.FoldStatus.FOLD_STATUS_EXPANDED;
      }
    } catch (error) {
      Logger.warn(`fold status unavailable: ${(error as Error).message}`);
    }
    return false;
  }

  private publishWideFormFactor(): void {
    AppStorage.setOrCreate<boolean>('wideFormFactor', this.computeWideFormFactor());
  }

  /** Control-center rotation lock state. `0` in the system setting means
   *  auto-rotation is disabled (locked). Split mode must stay off while
   *  locked, even if the window ends up landscape. */
  private readRotationLocked(): boolean {
    try {
      const value: string = settings.getValueSync(
        this.context, settings.general.ACCELEROMETER_ROTATION_STATUS, '1'
      );
      return value === '0';
    } catch (error) {
      Logger.warn(`rotation lock unavailable: ${(error as Error).message}`);
      return false;
    }
  }

  private publishRotationLock(): void {
    AppStorage.setOrCreate<boolean>('rotationLocked', this.readRotationLocked());
  }

  /** Convert physical pixels to vp using the standard display density API. */
  private pxToVp(px: number): number {
    try {
      const density: number = display.getDefaultDisplaySync().densityDPI / 160;
      return density > 0 ? px / density : px;
    } catch (error) {
      Logger.warn(`Display density unavailable: ${(error as Error).message}`);
      return px;
    }
  }

  /** Read the real system-safe-area insets and publish them to the UI.
   *  `newSize` is the size delivered by windowSizeChange (px); when present
   *  it is authoritative — re-reading getWindowProperties() inside the
   *  rotation callback can still return the pre-rotation rect. */
  private applySafeArea(win: window.Window, newSize?: window.Size): void {
    let top: number = 0;
    let bottom: number = 0;
    try {
      const area: window.AvoidArea = win.getWindowAvoidArea(window.AvoidAreaType.TYPE_SYSTEM);
      top = this.pxToVp(area.topRect.height);
      bottom = this.pxToVp(area.bottomRect.height);
    } catch (error) {
      Logger.warn(`Avoid area unavailable: ${(error as Error).message}`);
    }
    // Some devices report zero avoid areas; fall back to typical system-bar sizes.
    WindowInsets.top = top > 0 ? top : 28;
    WindowInsets.bottom = bottom > 0 ? bottom : 16;
    AppStorage.setOrCreate<number>('topInset', WindowInsets.top);
    AppStorage.setOrCreate<number>('bottomInset', WindowInsets.bottom);
    // Publish the usable window height so the article list can size its first
    // batch to roughly two screens instead of a hard-coded row count.
    try {
      const rect: window.Rect = newSize !== undefined
        ? { left: 0, top: 0, width: newSize.width, height: newSize.height }
        : win.getWindowProperties().windowRect;
      const heightVp: number = this.pxToVp(rect.height);
      const published: number = heightVp > 0 ? heightVp : 800;
      WindowInsets.height = published;
      AppStorage.setOrCreate<number>('windowHeightVp', published);
      // Publish the window width too: the root list switches to the
      // wide split layout (subscription pane + article list) at >=600vp.
      const widthVp: number = this.pxToVp(rect.width);
      const newWidth: number = widthVp > 0 ? widthVp : 400;
      if (newWidth !== WindowInsets.width) {
        Logger.info(`windowWidthVp changed: ${WindowInsets.width} -> ${newWidth}`);
      }
      WindowInsets.width = newWidth;
      AppStorage.setOrCreate<number>('windowWidthVp', WindowInsets.width);
    } catch (error) {
      Logger.warn(`window height unavailable: ${(error as Error).message}`);
      AppStorage.setOrCreate<number>('windowHeightVp', 800);
      AppStorage.setOrCreate<number>('windowWidthVp', 400);
    }
    // Publish the system width breakpoint (xs/sm/md/lg/xl) so components can
    // size panes with the official BreakpointType helper (reused from
    // HarmonyOS_Samples/sample_in_harmonyos) instead of raw pixel thresholds.
    let breakpoint: string = '';
    try {
      breakpoint = `${win.getUIContext().getWindowWidthBreakpoint()}`;
    } catch (error) {
      breakpoint = '';
    }
    if (breakpoint.length === 0) {
      breakpoint = EntryAbility.widthBreakpointOf(WindowInsets.width > 0 ? WindowInsets.width : 400);
    }
    AppStorage.setOrCreate<string>('widthBreakpoint', breakpoint);
    // Form factor is re-evaluated on every size/rotation change so a fold can
    // enable/disable the split layout live.
    this.publishWideFormFactor();
    this.publishRotationLock();
  }

  /** Fallback mapping when the UIContext breakpoint API is unavailable. */
  private static widthBreakpointOf(widthVp: number): string {
    if (widthVp < 320) {
      return 'xs';
    }
    if (widthVp < 600) {
      return 'sm';
    }
    if (widthVp < 840) {
      return 'md';
    }
    if (widthVp < 1200) {
      return 'lg';
    }
    return 'xl';
  }

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    // Bind the resource manager before any repository/model code can resolve
    // localised strings.
    initI18n(this.context);
    Logger.info('EntryAbility onCreate');
    // Cold start from a deep link, home-screen shortcut or notification
    // (action): queue the target; the root page drains it once navigation is
    // attached and the data layer is initialised.
    this.routeIncomingWant(want);
    try {
      const callback: systemConfiguration.UpdatedCallback = {
        onColorModeUpdated: (colorMode: ConfigurationConstant.ColorMode): void => {
          this.onSystemColorModeChanged(colorMode);
        },
      };
      this.systemConfigCallback = callback;
      this.context.getApplicationContext().onSystemConfigurationUpdated(callback);
    } catch (error) {
      Logger.warn(`System color mode listener skipped: ${(error as Error).message}`);
    }
  }

  /** The ability was already running (background/foreground) and a new want
   *  arrived: same routing as cold start. */
  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    Logger.info('EntryAbility onNewWant');
    this.routeIncomingWant(want);
  }

  private routeIncomingWant(want: Want): void {
    try {
      AppRouter.postWant(want);
    } catch (error) {
      Logger.warn(`Incoming want routing failed: ${(error as Error).message}`);
    }
  }

  /** Read the system font size scale (Accessibility > Font size) and hand it
   *  to SettingsStore, which multiplies it with the app's own font scale
   *  before publishing `fontScale` to the UI. */
  private applySystemFontScale(explicitScale?: number): void {
    let scale: number = explicitScale !== undefined ? explicitScale : 0;
    if (!(scale > 0)) {
      try {
        const configScale: number | undefined = this.context.config.fontSizeScale;
        scale = configScale !== undefined && configScale > 0 ? configScale : 1;
      } catch (error) {
        scale = 1;
      }
    }
    try {
      settingsStore.setSystemFontSizeScale(scale);
    } catch (error) {
      Logger.warn(`Apply system font scale failed: ${(error as Error).message}`);
    }
  }

  onDestroy(): void {
    if (this.systemConfigCallback !== undefined) {
      try {
        this.context.getApplicationContext().offSystemConfigurationUpdated(this.systemConfigCallback);
      } catch (error) {
        Logger.warn(`System color mode listener detach skipped: ${(error as Error).message}`);
      }
      this.systemConfigCallback = undefined;
    }
    Logger.info('EntryAbility onDestroy');
  }

  /** Re-apply the transparent system bars once settings are loaded: the bars
   *  themselves stay clear, only their content color follows the theme. */
  private applySystemBarTheme(): void {
    systemBarTheme.apply(
      settingsStore.get().themeIndex,
      resolveDarkMode(settingsStore.get().themeMode, this.systemDarkMode)
    );
  }

  /** Initial system mode before the app applies its own color-mode override. */
  private readInitialSystemDark(): boolean {
    try {
      return this.context.resourceManager.getConfigurationSync().colorMode === resourceManager.ColorMode.DARK;
    } catch (error) {
      try {
        return this.context.config.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
      } catch (inner) {
        return false;
      }
    }
  }

  private onSystemColorModeChanged(colorMode: ConfigurationConstant.ColorMode): void {
    if (colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK
      || colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
      this.publishSystemDarkMode(colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    }
  }

  private publishSystemDarkMode(systemDark: boolean): void {
    this.systemDarkMode = systemDark;
    const dark: boolean = resolveDarkMode(settingsStore.get().themeMode, systemDark);
    AppStorage.setOrCreate<boolean>('systemDarkMode', systemDark);
    AppStorage.setOrCreate<boolean>('darkMode', dark);
    systemBarTheme.apply(settingsStore.get().themeIndex, dark);
  }

  /** Time-of-day system switch while following the system. The system
   *  configuration callback above is primary; this covers a missed background
   *  change when the ability comes back to the foreground. */
  onConfigurationUpdate(newConfig: Configuration): void {
    // Language may have changed: drop cached resource strings.
    refreshI18n();
    // Accessibility font size may have changed: re-publish the effective UI
    // scale (app scale × system scale).
    if (newConfig.fontSizeScale !== undefined && newConfig.fontSizeScale > 0) {
      this.applySystemFontScale(newConfig.fontSizeScale);
    }
    if (settingsStore.get().themeMode === THEME_MODE_AUTO
      && (newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK
        || newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT)) {
      this.publishSystemDarkMode(newConfig.colorMode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK);
    }
  }

  onWindowStageCreate(windowStage: window.WindowStage): void {
    // Standard edge-to-edge setup: full-screen window + transparent system bars.
    // Pages consume the system-provided safe-area insets via AppStorage.
    const windowReady: Promise<void> = windowStage.getMainWindow()
      .then(async (win: window.Window) => {
        // Read safe-area before full-screen, then go edge-to-edge. Pages offset
        // their headers by these system-provided values.
        this.applySafeArea(win);
        // Set the color before full-screen: some ROMs reject it in full-screen state.
        try {
          await win.setWindowBackgroundColor('#00000000');
        } catch (error) {
          Logger.warn(`setWindowBackgroundColor skipped: ${(error as Error).message}`);
        }
        await win.setWindowLayoutFullScreen(true);
        // System-bar tinting is not available on every device form factor
        // (e.g. 2in1); the transparent full-screen layout works without it.
        try {
          if (canIUse('SystemCapability.WindowManager.WindowManager.Core')) {
            await win.setWindowSystemBarProperties({
              statusBarColor: '#00000000',
              navigationBarColor: '#00000000',
              statusBarContentColor: '#FF1A1C1E',
            } as window.SystemBarProperties);
          }
        } catch (error) {
          Logger.warn(`setWindowSystemBarProperties skipped: ${(error as Error).message}`);
        }
        this.mainWindow = win;
        systemBarTheme.attach(win);
        this.avoidAreaCallback = (): void => this.applySafeArea(win);
        win.on('avoidAreaChange', this.avoidAreaCallback);
        // Rotation/resize: refresh insets + published window size so the
        // wide split layout engages/disengages with the current width.
        this.sizeChangeCallback = (data: window.Size): void => this.applySafeArea(win, data);
        win.on('windowSizeChange', this.sizeChangeCallback);
        // Fold/unfold changes the usable form factor even without a rotation.
        try {
          if (display.isFoldable()) {
            this.foldCallback = (status: display.FoldStatus): void => {
              Logger.info(`foldStatusChange -> ${status}`);
              this.publishWideFormFactor();
            };
            display.on('foldStatusChange', this.foldCallback);
          }
        } catch (error) {
          Logger.warn(`foldStatusChange listen skipped: ${(error as Error).message}`);
        }
      })
      .catch((error: Error) => {
        Logger.error(`Window setup failed: ${error.message}`);
      });

    // Only the data needed for the first frame blocks loadContent. Token
    // stores, pending-mark caches, cleanup and network sync start afterwards.
    // database.init and settingsStore.init are independent: run them in
    // parallel (review fix 1.1). readStatusStore.init still runs after both,
    // before the first list query.
    const context = this.context;
    const uiReady: Promise<void> = startupInit(
      (): Promise<void> => database.init(context),
      (): Promise<void> => settingsStore.init(context),
      (): void => {
        readStatusStore.init(context);
      }
    ).then(async () => {
        this.applySystemFontScale();
        this.systemDarkMode = this.readInitialSystemDark();
        AppStorage.setOrCreate<boolean>('systemDarkMode', this.systemDarkMode);
        const themeMode: number = settingsStore.get().themeMode;
        // Apply the persisted color mode BEFORE loadContent. Calling setColorMode
        // after the UI starts building triggers a global config change that
        // re-lays out every Text component, visible as a one-frame font jitter.
        try {
          context.getApplicationContext().setColorMode(
            themeMode === THEME_MODE_DARK
              ? ConfigurationConstant.ColorMode.COLOR_MODE_DARK
              : ConfigurationConstant.ColorMode.COLOR_MODE_NOT_SET
          );
        } catch (error) {
          Logger.warn(`setColorMode skipped: ${(error as Error).message}`);
        }
        await accountRepository.ensureDefault();
        AppStorage.setOrCreate<boolean>(
          'darkMode', resolveDarkMode(themeMode, this.systemDarkMode)
        );
        AppStorage.setOrCreate<number>('themeMode', themeMode);
        AppStorage.setOrCreate<number>('themeIndex', settingsStore.get().themeIndex);
        AppStorage.setOrCreate<string>('activeAccountId', settingsStore.get().activeAccountId);
        AppStorage.setOrCreate<number>(
          'firstRunTick', accountRepository.isFirstRun() ? bumpTick('firstRunTick') : 0
        );
        AppStorage.set<string>('currentFilter', FILTER_UNREAD);
      });

    const finishDeferredInit = async (): Promise<void> => {
      await gReaderTokenStore.init(context);
      AppStorage.setOrCreate<number>('accountSwitchTick', 0);
      AppStorage.setOrCreate<number>('feedDataTick', 0);
      AppStorage.setOrCreate<number>('syncRowsTick', 0);
      AppStorage.setOrCreate<number>('syncFirstBatchTick', 0);
      AppStorage.setOrCreate<number>('syncFinishedTick', 0);
      AppStorage.setOrCreate<number>('navBackTick', 0);
      AppStorage.setOrCreate<number>('fontDataTick', 0);
      AppStorage.setOrCreate<number>('listSettingsTick', 0);
      AppStorage.setOrCreate<number>('readStatusTick', 0);
      AppStorage.setOrCreate<number>('readStatusFlushedTick', 0);
      AppStorage.setOrCreate<number>('rowsTick', 0);
      AppStorage.setOrCreate<number>('feedIconTick', 0);
      AppStorage.setOrCreate<number>('splitReaderBackTick', 0);
      AppStorage.setOrCreate<number>('splitReaderMoreTick', 0);
      AppStorage.setOrCreate<boolean>('splitReaderActive', false);
      AppStorage.setOrCreate<number>('splitPaneWidth', 220);
      rssRepository.cleanExpiredArticlesForAll()
        .catch((error: Error) => {
          Logger.error(`Article cleanup failed: ${error.message}`);
        });
      // Reconcile delay-task registrations with the account table after every
      // launch: tasks survive reboots, but account/settings edits may not have
      // been registered yet.
      rescheduleBackgroundSync().catch((error: Error) => {
        Logger.warn(`Background sync reschedule failed: ${error.message}`);
      });
      // Global "sync on launch" is the master switch for the UI start-up sync;
      // the per-account switch can additionally request it (Android parity).
      accountRepository.active().then((account) => {
        if (account === undefined || accountRepository.isFirstRun()) {
          return;
        }
        if (!shouldSyncOnStart(settingsStore.get().syncOnLaunch, account.syncOnStart)) {
          return;
        }
        rssRepository.syncAll().catch((error: Error) => {
          Logger.error(`Startup sync failed: ${error.message}`);
        });
      }).catch((error: Error) => {
        Logger.warn(`Startup sync account read failed: ${error.message}`);
      });
    };

    Promise.all([windowReady, uiReady]).then(() => {
      // Both the window and the persisted settings are ready: set the
      // (transparent) system bars' content color from the theme up front.
      this.applySystemBarTheme();
      // Note: the custom font is registered in Index.aboutToAppear using the
      // page's own UIContext. Registering here via the window's UIContext (before
      // loadContent) has no bound page yet and the registration is discarded.
      windowStage.loadContent('pages/Index', (err) => {
        if (err.code) {
          Logger.error(`loadContent failed: ${err.code} ${err.message}`);
        } else {
          Logger.info('loadContent succeeded');
          finishDeferredInit().catch((error: Error) => {
            Logger.error(`deferred init failed: ${error.message}`);
          });
        }
      });
    }).catch((error: Error) => {
      Logger.error(`init failed: ${error.message}`);
      windowStage.loadContent('pages/Index', () => {});
    });
  }

  onWindowStageDestroy(): void {
    if (this.mainWindow !== undefined && this.avoidAreaCallback !== undefined) {
      this.mainWindow.off('avoidAreaChange', this.avoidAreaCallback);
    }
    if (this.mainWindow !== undefined && this.sizeChangeCallback !== undefined) {
      this.mainWindow.off('windowSizeChange', this.sizeChangeCallback);
    }
    if (this.foldCallback !== undefined) {
      try {
        display.off('foldStatusChange', this.foldCallback);
      } catch (error) {
        Logger.warn(`foldStatusChange unlisten skipped: ${(error as Error).message}`);
      }
    }
    this.mainWindow = undefined;
    this.avoidAreaCallback = undefined;
    this.sizeChangeCallback = undefined;
    this.foldCallback = undefined;
    Logger.info('EntryAbility onWindowStageDestroy');
  }

  onForeground(): void {
    Logger.info('EntryAbility onForeground');
    // The user may have changed the system font size in Settings while the app
    // was backgrounded; onConfigurationUpdate covers most cases, this is the
    // re-entry safety net.
    this.applySystemFontScale();
    // The user may have toggled the rotation lock in the control center while
    // the app was backgrounded.
    this.publishRotationLock();
    this.publishWideFormFactor();
    // Reconcile a system light/dark switch that happened while backgrounded.
    if (settingsStore.get().themeMode === THEME_MODE_AUTO) {
      try {
        const mode: ConfigurationConstant.ColorMode | undefined = this.context.config.colorMode;
        if (mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK
          || mode === ConfigurationConstant.ColorMode.COLOR_MODE_LIGHT) {
          const systemDark: boolean = mode === ConfigurationConstant.ColorMode.COLOR_MODE_DARK;
          if (systemDark !== this.systemDarkMode) {
            this.publishSystemDarkMode(systemDark);
          }
        }
      } catch (error) {
        // Keep the last known system color mode.
      }
    }
    // Background sync runs in another process, so its DB writes produce no UI
    // ticks here. Reload feeds/counts/rows when returning to the foreground,
    // otherwise the list keeps showing pre-background unread counts until an
    // account switch.
    publishAppForeground();
  }

  onBackground(): void {
    Logger.info('EntryAbility onBackground');
    accountRepository.clearCredentialCache();
    // Freeze the launcher badge on the active account's unread count. Flush
    // the pending read/star diffs FIRST: counting DB + delta while a commit is
    // half-applied subtracted the same 20 marks twice (badge 20 too low, then
    // corrected on the next background). After flush, the DB alone is exact.
    readStatusStore.flush().then(() => rssRepository.unreadCount())
      .then((count: number) => {
        setAppIconBadge(count);
        // Home-screen card shows the same unread snapshot: push it now that
        // the pending marks are committed (widgets are visible on the home
        // screen right after the app backgrounds).
        return refreshWidgets(this.context);
      }).catch((error: Error) => {
        Logger.warn(`[Badge] unread count failed: ${error.message}`);
      });
  }
}
