import {
  HdsNavigation, HdsNavigationTitleMode, ScrollEffectType, HdsNavigationTitleBarOptions, TitleBarStyleOptions,
  ScrollEffectOptions, HdsNavigationTitleBarStyle, HdsNavigationBackgroundStyle,
  HdsNavigationTitleStyle, TitleBarContentOptions, HdsNavigationTitle,
  HdsTitleBarContentStyle, PaddingOptions, hdsMaterial, SystemMaterialParams,
} from '@kit.UIDesignKit';
import { LengthMetrics } from '@kit.ArkUI';
import {
  AccountEditorParam,
  ArticleScope,
  FlowParam,
  FontPickerParam,
  ReadingParam,
  ROUTE_ACCOUNTS,
  ROUTE_ACCOUNT_EDITOR,
  ROUTE_ARTICLE_LIST_STYLE,
  ROUTE_FLOW,
  ROUTE_FONT_PICKER,
  ROUTE_READING,
  ROUTE_READER_STYLE,
  ROUTE_SETTINGS,
  ROUTE_SYSTEM_STYLE,
  ROUTE_SUBSCRIBE,
} from '../common/Constants';
import {
  navStack, openArticle, openSettings, openAccounts, openAccountEditor, rootListScroller,
} from '../common/NavigationService';
import { FontManager } from '../common/FontManager';
import { WindowInsets } from '../common/WindowInsets';
import { systemBarTheme } from '../common/SystemBarTheme';
import { HeaderTitleRow } from '../components/HeaderTitleRow';
import { settingsStore } from '../data/SettingsStore';
import { ArticleListView } from '../components/ArticleListView';
import { ReadingView } from '../components/ReadingView';
import { SettingsView } from '../components/SettingsView';
import { SubscribeView } from '../components/SubscribeView';
import { AccountsView } from '../components/AccountsView';
import { AccountEditorView } from '../components/AccountEditorView';
import { ArticleListStyleView } from '../components/ArticleListStyleView';
import { ReaderStyleView } from '../components/ReaderStyleView';
import { FontPickerView } from '../components/FontPickerView';
import { SystemStyleView } from '../components/SystemStyleView';
import {
  themeBackgroundColor, themeTextColor,
} from '../common/UiKit';
import { bumpTick } from '../common/AppTicks';
import { t } from '../common/I18n';
import { Logger } from '../common/Logger';
import { ToastUtil } from '../common/ToastUtil';
import { rssRepository } from '../rss/RssRepository';
import {
  AppRouter, RouteTarget, ROUTE_KIND_ARTICLE, ROUTE_KIND_MARK_FEED_READ, ROUTE_KIND_SETTINGS,
  ROUTE_KIND_SYNC,
} from '../common/AppRouter';

/** Root page: owns the Navigation container and the route table. */
@Entry
@Component
struct Index {
  @State pathStack: NavPathStack = navStack;
  @StorageLink('darkMode') @Watch('onSystemBarThemeChange') darkMode: boolean = false;
  @StorageProp('themeIndex') @Watch('onSystemBarThemeChange') themeIndex: number = 0;
  @StorageProp('navMainTitle') navMainTitle: string = '';
  @StorageProp('splitReaderActive') splitReaderActive: boolean = false;
  @StorageProp('splitPaneWidth') splitPaneWidth: number = 220;
  @StorageProp('firstRunTick') @Watch('onFirstRunTick') firstRunTick: number = 0;
  @StorageProp('routeTick') @Watch('onRouteTick') routeTick: number = 0;
  private firstRunGuided: boolean = false;
  private guideTimer: number = 0;
  // Inbound routes (deep link / shortcut / notification) are drained only once
  // the Navigation container is attached and the page is on screen; the timer
  // is the cold-start path before the first page show.
  private routeTimer: number = 0;
  private pageShown: boolean = false;
  private drainingRoutes: boolean = false;
  // 沉浸光感 system material for the root title bar (the system-app look where
  // content under the frosted bar appears blurred and slightly receded).
  // Fully 跟随系统: both the material type and level are ADAPTIVE, so the
  // device's 沉浸光感 policy (user setting + capability/thermal degradation)
  // decides the actual material.
  private barMaterial: SystemMaterialParams = {
    materialType: hdsMaterial.MaterialType.ADAPTIVE,
    materialLevel: hdsMaterial.MaterialLevel.ADAPTIVE,
  };

  @Builder
  pageMap(name: string, param: Object): void {
    if (name === ROUTE_FLOW) {
      ArticleListView({
        feedId: (param as FlowParam).feedId,
        feedTitle: (param as FlowParam).feedTitle,
      });
    } else if (name === ROUTE_READING) {
      ReadingView({
        articleId: (param as ReadingParam).articleId,
        scope: (param as ReadingParam).scope ?? {
          feedId: '', groupId: '', filter: '', searchText: '',
        } as ArticleScope,
        listIds: (param as ReadingParam).listIds ?? [],
        // Publish paging so a split-reader restore re-opens the article the
        // user actually landed on, not the one originally promoted.
        onArticleChanged: (articleId: string): void => {
          AppStorage.setOrCreate<string>('routeReaderArticleId', articleId);
        },
      });
    } else if (name === ROUTE_SETTINGS) {
      SettingsView();
    } else if (name === ROUTE_SUBSCRIBE) {
      SubscribeView();
    } else if (name === ROUTE_ACCOUNTS) {
      AccountsView();
    } else if (name === ROUTE_ACCOUNT_EDITOR) {
      AccountEditorView({ accountId: (param as AccountEditorParam).accountId });
    } else if (name === ROUTE_ARTICLE_LIST_STYLE) {
      ArticleListStyleView();
    } else if (name === ROUTE_READER_STYLE) {
      ReaderStyleView();
    } else if (name === ROUTE_FONT_PICKER) {
      FontPickerView({ target: (param as FontPickerParam).target });
    } else if (name === ROUTE_SYSTEM_STYLE) {
      SystemStyleView();
    }
  }

  /** First install: guide the user to the add-account page (under Settings >
   *  Account management). The tick is published by EntryAbility before the UI
   *  loads, so aboutToAppear catches it; the watcher covers later updates. */
  private guideFirstRun(): void {
    if (this.firstRunGuided || this.firstRunTick <= 0) {
      return;
    }
    this.firstRunGuided = true;
    // Defer until the Navigation container is attached to the stack.
    this.guideTimer = setTimeout((): void => {
      this.guideTimer = 0;
      if (!this.firstRunGuided) return;
      openSettings();
      openAccounts();
      openAccountEditor('');
    }, 200);
  }

  onFirstRunTick(): void {
    // Guide is strictly first-install only. Deleting the last account does not
    // re-arm it (that would push Settings+Accounts+Editor onto an existing
    // route stack and force several back presses).
    this.guideFirstRun();
  }

  /** Keep the transparent system bars' content color in sync with the theme
   *  and color mode — the UI-side re-theme hook. The data layer
   *  (SettingsStore) publishes the new values to AppStorage but no longer
   *  touches the window itself. */
  onSystemBarThemeChange(): void {
    systemBarTheme.apply(this.themeIndex, this.darkMode);
  }

  aboutToAppear(): void {
    this.guideFirstRun();
    this.scheduleRouteDrain(160);
    // The title bar material stays ADAPTIVE/ADAPTIVE (see barMaterial): both
    // the material type and level follow the system's 沉浸光感 policy, so the
    // device's own setting (and its capability/thermal degradation) governs.
    // Publish insets one last time right before the UI tree is built.
    AppStorage.set<number>('topInset', WindowInsets.top);
    AppStorage.setOrCreate<number>('bottomInset', WindowInsets.bottom);
    AppStorage.setOrCreate<number>('windowHeightVp', WindowInsets.height);
    AppStorage.setOrCreate<number>('windowWidthVp', WindowInsets.width);
    const settings = settingsStore.get();
    AppStorage.setOrCreate<number>('themeIndex', settings.themeIndex);
    // Color-mode switching happens in EntryAbility BEFORE loadContent (doing it
    // here triggers a global re-layout — all text jitters once on first paint).
    // The custom font must be registered here with THIS page's UIContext; using
    // the window's context before loadContent has no bound page and is discarded.
    FontManager.register(this.getUIContext(), settings.customFontPath);
    FontManager.setSystemFamily(settings.systemFontFamily);
    // App slider × system accessibility font size (published by EntryAbility).
    AppStorage.set<number>('fontScale', settingsStore.effectiveFontScale());
  }

  /** Page is on screen (and the Navigation container is attached): drain any
   *  route that was queued while the UI was still starting. */
  onPageShow(): void {
    this.pageShown = true;
    this.drainRoutes();
  }

  private onRouteTick(): void {
    if (this.pageShown) {
      this.drainRoutes();
    } else {
      this.scheduleRouteDrain(120);
    }
  }

  private scheduleRouteDrain(delay: number): void {
    if (this.routeTimer !== 0) {
      clearTimeout(this.routeTimer);
    }
    this.routeTimer = setTimeout(() => {
      this.routeTimer = 0;
      this.drainRoutes();
    }, delay);
  }

  /** Drain queued external routes one by one (FIFO). Serialised so two fast
   *  notification taps cannot interleave navigation pushes. */
  private async drainRoutes(): Promise<void> {
    if (this.drainingRoutes) {
      return;
    }
    this.drainingRoutes = true;
    try {
      let target: RouteTarget | undefined = AppRouter.take();
      while (target !== undefined) {
        await this.applyRoute(target);
        target = AppRouter.take();
      }
    } finally {
      this.drainingRoutes = false;
    }
  }

  private async applyRoute(target: RouteTarget): Promise<void> {
    const kind: string = target.kind;
    if (kind === ROUTE_KIND_ARTICLE) {
      openArticle(target.id);
      return;
    }
    if (kind === ROUTE_KIND_SETTINGS) {
      openSettings();
      return;
    }
    if (kind === ROUTE_KIND_SYNC) {
      rssRepository.syncAll().catch((error: Error) => {
        Logger.warn(`Shortcut sync failed: ${error.message}`);
      });
      return;
    }
    if (kind === ROUTE_KIND_MARK_FEED_READ) {
      try {
        await rssRepository.markAllReadForAccount(target.accountId, target.id);
        bumpTick('syncRowsTick');
        bumpTick('feedDataTick');
        ToastUtil.show(this.getUIContext(), t('notif_feed_marked_read'));
      } catch (error) {
        Logger.warn(`Notification mark-read failed: ${(error as Error).message}`);
      }
    }
  }

  aboutToDisappear(): void {
    if (this.guideTimer !== 0) {
      clearTimeout(this.guideTimer);
      this.guideTimer = 0;
    }
    if (this.routeTimer !== 0) {
      clearTimeout(this.routeTimer);
      this.routeTimer = 0;
    }
  }

  /** Original root title row hosted inside the HDS system title bar via
   *  stackBuilder. HeaderTitleRow owns the shared design (identical to the
   *  pushed pages' headers); here the leading button opens the drawer and
   *  the actions dispatch to ArticleListView via ticks. Padding fits the
   *  HDS fixed 56vp slot: 14 top puts the buttons at the same y as the
   *  pushed pages' headers; the missing bottom padding is added back via the
   *  10vp bottomBuilder below, so the full bar is 66vp like every header. */
  @Builder
  hdsTitleContent(): void {
    HeaderTitleRow({
      leadingIcon: $r('app.media.ic_feeds'),
      leadingSymbol: false,
      leadingLabel: t('nav_feeds'),
      headerTitle: this.navMainTitle.length > 0 ? this.navMainTitle : t('list_title_unread'),
      padTop: 14,
      padBottom: 4,
      readerMode: this.splitReaderActive,
      splitPaneWidth: this.splitPaneWidth,
      // The drawer/split toggle keeps its slot; the reader's back button is
      // added at the article column's original position, and more on the
      // right, so all of them stay on the outermost bar.
      onLeadingClick: (): void => { bumpTick('hdsDrawerTick'); },
      onSearchClick: (): void => { bumpTick('hdsSearchTick'); },
      onMarkReadClick: (): void => { bumpTick('hdsMarkReadTick'); },
      onRowClick: (): void => { bumpTick('hdsScrollTopTick'); },
      onReaderBackClick: (): void => { bumpTick('splitReaderBackTick'); },
      onMoreClick: (): void => { bumpTick('splitReaderMoreTick'); },
    })
  }

  /** Empty 10vp strip below the title row: grows the HDS bar from its fixed
   *  56vp slot to 66vp so the root bar height matches the pushed pages'
   *  custom headers (14 + 38 + 14). Transparent — the page background (and,
   *  on scroll, the bar frost) shows through. */
  @Builder
  hdsTitleBottomSpacer(): void {
    Column()
      .width('100%')
      .height(10)
  }

  /** HDS root title bar config: immersive gradient blur bound to the root
   *  list scroller, theme colors, custom row via stackBuilder. */
  private rootTitleBarOpts(): HdsNavigationTitleBarOptions {
    const bgColor: string = themeBackgroundColor(this.themeIndex, this.darkMode);
    const titleColor: string = themeTextColor(this.themeIndex, this.darkMode);
    const bgOriginal: HdsNavigationBackgroundStyle = {
      backgroundColor: bgColor,
      // Lower blur-mask extension under the bar (default 32vp). Smaller value
      // raises the visible gradient boundary without changing bar height.
      maskExtraHeight: 16,
    };
    const bgEffect: HdsNavigationBackgroundStyle = {
      backgroundColor: bgColor,
      maskExtraHeight: 16,
    };
    const barTitleStyle: HdsNavigationTitleStyle = { mainTitleColor: titleColor };
    const contentOriginal: HdsTitleBarContentStyle = { titleStyle: barTitleStyle };
    const contentEffect: HdsTitleBarContentStyle = { titleStyle: barTitleStyle };
    const originalStyle: HdsNavigationTitleBarStyle = {
      backgroundStyle: bgOriginal,
      contentStyle: contentOriginal,
    };
    const effectStyle: HdsNavigationTitleBarStyle = {
      backgroundStyle: bgEffect,
      contentStyle: contentEffect,
    };
    const scrollEffectOpts: ScrollEffectOptions = {
      enableScrollEffect: true,
      scrollEffectType: ScrollEffectType.IMMERSIVE_GRADIENT_BLUR,
      // Start slightly before rest so the frost is already partially
      // engaged at offset 0 and fully on within a few vp of scroll —
      // never falls back to the solid original style while scrolling.
      blurEffectiveStartOffset: LengthMetrics.vp(-56),
      blurEffectiveEndOffset: LengthMetrics.vp(8),
    };
    const barStyle: TitleBarStyleOptions = {
      scrollEffectOpts: scrollEffectOpts,
      originalStyle: originalStyle,
      scrollEffectStyle: effectStyle,
      // 沉浸光感 material: the system-app bar look — real-time frosted glass
      // with refraction, so the list text under the bar blurs and appears
      // slightly pulled away instead of showing through flatly.
      systemMaterialEffect: this.barMaterial,
    };
    const barTitle: HdsNavigationTitle = { mainTitle: '' };
    const barContent: TitleBarContentOptions = {
      title: barTitle,
      stackBuilder: (): void => { this.hdsTitleContent(); },
      bottomBuilder: {
        builder: (): void => { this.hdsTitleBottomSpacer(); },
        height: 10,
      },
    };
    const barPadding: PaddingOptions = {
      start: LengthMetrics.vp(0),
      end: LengthMetrics.vp(0),
    };
    const titleBarOpts: HdsNavigationTitleBarOptions = {
      avoidLayoutSafeArea: true,
      enableComponentSafeArea: true,
      padding: barPadding,
      style: barStyle,
      content: barContent,
    };
    return titleBarOpts;
  }

  /** The root bar's immersive material samples the article list scroller. */
  private boundScrollers(): Scroller[] {
    return [rootListScroller];
  }

  build() {
    Column() {
      // Immersive full-screen: no spacer reserves the status-bar area, so
      // pages render edge-to-edge under the transparent system bars. Each
      // page pads its own header by the published topInset instead.
      // Standard navigation: the root article list draws its own frosted
      // title bar; destinations keep their custom headers.
      HdsNavigation(this.pathStack) {
        ArticleListView({ feedId: '', feedTitle: '', isRoot: true })
      }
      .navDestination(this.pageMap)
      .mode(NavigationMode.Stack)
      // MINI keeps the bar a fixed single-row height. The default FREE mode
      // is FULL-height at scroll offset 0 and collapses to MINI while
      // scrolling — with enableComponentSafeArea that opened the list one
      // bar-height too low and it "snapped up" on the first swipe.
      .titleMode(HdsNavigationTitleMode.MINI)
      // The root page has no parent to go back to; the back button only
      // renders in MINI mode, so it must be hidden explicitly here.
      .hideBackButton(true)
      .titleBar(this.rootTitleBarOpts())
      .bindToScrollable(this.boundScrollers())
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .clip(false)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
    // Extend edge-to-edge into BOTH system bars (they are transparent): the
    // theme background paints under the status bar, and each page offsets
    // its header content by topInset so nothing hides under the icons.
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    // No clipping anywhere on the path to the screen edge: scrolled rows
    // must be able to paint up through the (clip=false) chain into the
    // status-bar area behind the frosted title bar.
    .clip(false)
  }
}
