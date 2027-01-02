import { HdsNavDestination } from '@kit.UIDesignKit';
import { BreakpointType } from '../common/BreakpointSystem';
import { vibrator } from '@kit.SensorServiceKit';
import { navDestinationTitleBar } from '../common/NavTitleBar';
import { common } from '@kit.AbilityKit';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { Article, Feed, FeedGroup, filterFeedsByDrawer } from '../model/Models';
import { isFeedSyncPending } from '../rss/FeedSyncStatus';
import { remapSelectionToAccount } from '../model/AccountSelection';
import { articleRowKey } from '../model/RowIdentity';
import { selectMarkDirectionIds } from '../model/MarkDirection';
import { collectScrollMarkIndices } from '../model/ScrollMark';
import { rssRepository, isAccountSyncing } from '../rss/RssRepository';
import { ArticleCounts } from '../data/Database';
import { fullContentPrefetcher } from '../rss/FullContentPrefetcher';
import { ArticlePaging, AppendResult } from '../rss/ArticlePaging';
import { Logger } from '../common/Logger';
import { settingsStore } from '../data/SettingsStore';
import { readStatusStore } from '../rss/ReadStatusStore';
import { goBack, navStack, openArticle, openSettings, rootListScroller } from '../common/NavigationService';
import { subscribeAppForeground, unsubscribeAppForeground } from '../common/ForegroundBus';
import {
  ArticleScope, DESC_LONG, DESC_NONE, DESC_SHORT, FILTER_ALL, FILTER_STARRED, FILTER_UNREAD,
  ROUTE_READING, SWIPE_NONE, SWIPE_TOGGLE_READ, SWIPE_TOGGLE_STARRED,
} from '../common/Constants';
import { FilterBarView } from './FilterBarView';
import { HeaderTitleRow } from './HeaderTitleRow';
import {
  uiFontSize, uiFont, themeSurfaceColor, themeTextColor, themeSecondaryColor,
  themePrimaryColor, themeStarColor, themeBackgroundColor, themeDividerColor, themeSelectedBgColor,
  withAlpha,
} from '../common/UiKit';
import { FeedIcon } from '../common/FeedIcon';
import { accountRepository } from '../account/AccountRepository';
import { accountTypeShortName, AccountType, Account } from '../account/AccountModels';
import { FeedListView } from './FeedListView';
import { ArticleRowView } from './ArticleRowView';
import { ReadingView } from './ReadingView';
import { ArticleDataSource } from './ArticleDataSource';
import { CenterMenuView, CenterMenuItem } from './CenterMenuView';
import { FeedEditDialog } from './FeedEditDialog';
import { FeedSubscribeDialog } from './FeedSubscribeDialog';
import { ToastUtil } from '../common/ToastUtil';
import { t } from '../common/I18n';
import { KeyCode } from '@kit.InputKit';
import {
  AppRouter, RouteTarget, ROUTE_KIND_FEED, ROUTE_KIND_FILTER, ROUTE_KIND_SEARCH,
} from '../common/AppRouter';
import { postReaderCommand, readerCommandForKey } from '../common/ReaderCommands';
import { hasErrorCode, ERROR_CODE_NO_ACCOUNT } from '../common/AppError';
import { bumpTick } from '../common/AppTicks';

/** Drawer panel width. The article page is pushed right by the same amount,
 *  so the drawer and the page sit side by side instead of overlaying. */
const DRAWER_WIDTH: string = '66%';
/** Wide/landscape threshold (vp): at or above this width the subscription
 *  list becomes a pinned left pane beside the article list instead of the
 *  overlay drawer. */
const WIDE_LAYOUT_MIN_WIDTH: number = 600;
const SPLIT_MIN_WIDTH: number = 150;
const SPLIT_MAX_WIDTH: number = 480;

/** Offscreen distance (vp) used by the filter/feed slide transition. */
const DISTANCE: number = 1000;
/** Slide duration (ms). Shared by the animation and its cleanup timer so the
 *  snapshot is never removed before the animation actually finishes. */
const SLIDE_DURATION: number = 200;
/** Row count the deferred second batch fills to. Kept modest (Android pages
 *  on demand); scrolling past it triggers loadMore, so there is no need to
 *  eagerly materialize 500 ForEach rows and their component nodes. */
const FULL_PAGE_SIZE: number = 100;
/** Rows added per chunk of the deferred batch, to avoid one long build frame. */
const EXPAND_CHUNK: number = 100;
/** Rows added per loadMore page when scrolling past the expanded batch. */
const LOAD_MORE_STEP: number = 100;
/** Bound in-memory rows in a long scrolling session; older pages stay in DB. */
const MAX_LOADED_ARTICLES: number = 1000;

/** Article list for one feed (or all feeds when feedId is empty). */
@Component
export struct ArticleListView {
  @Prop feedId: string = '';
  @Prop feedTitle: string = '';
  @Prop isRoot: boolean = false;
  onOpenFeeds: () => void = () => {};
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('topInset') topInset: number = 0;
  @StorageProp('windowWidthVp') @Watch('onWindowWidthChanged') windowWidthVp: number = 0;
  // System width breakpoint published by EntryAbility (xs/sm/md/lg/xl). Drives
  // the drawer width through the official BreakpointType helper.
  @StorageProp('widthBreakpoint') widthBreakpoint: string = 'sm';
  private drawerWidthByBreakpoint: BreakpointType<string> = new BreakpointType<string>({
    sm: DRAWER_WIDTH, md: '300vp', lg: '320vp', xl: '360vp',
  });
  // Reactive mirror of the window height so the wide/split decision re-evaluates
  // on rotation (width and height swap together).
  @StorageProp('windowHeightVp') winHeightVp: number = 0;
  // True on tablet / 2in1 / unfolded foldable (published by EntryAbility).
  @StorageProp('wideFormFactor') splitCapable: boolean = false;
  // Control-center rotation lock (published by EntryAbility); split stays off
  // while locked even if the window is landscape.
  @StorageProp('rotationLocked') rotationLocked: boolean = false;
  @State @Watch('onSplitWidthChanged') splitWidth: number = 220;
  @State splitHidden: boolean = false;
  private splitDragStart: number = 220;
  // Split view only: the reader replaces the article column while the
  // subscription pane stays visible. Portrait and the pushed Flow page keep
  // using the root navStack (full-screen).
  @State innerReadingOpen: boolean = false;
  // Measured y of the article page's content top (below the HDS title bar).
  // The split reader is anchored to the window top so it covers the bar and
  // home-indicator bands instead of guessing their heights.
  @State contentTopVp: number = 0;
  private innerArticleId: string = '';
  private innerScope: ArticleScope = { feedId: '', groupId: '', filter: '', searchText: '' };
  private innerListIds: string[] = [];
  @StorageProp('hdsDrawerTick') @Watch('onHdsDrawerTick') hdsDrawerTick: number = 0;
  @StorageProp('hdsSearchTick') @Watch('onHdsSearchTick') hdsSearchTick: number = 0;
  @StorageProp('hdsMarkReadTick') @Watch('onHdsMarkReadTick') hdsMarkReadTick: number = 0;
  @StorageProp('hdsScrollTopTick') @Watch('onHdsScrollTopTick') hdsScrollTopTick: number = 0;
  // External list route (deep link / shortcut / notification): feed, filter or
  // search. Consumed once per tick; also drained at mount for cold starts.
  @StorageProp('listRouteTick') @Watch('onListRouteTick') listRouteTick: number = 0;
  @StorageProp('bottomInset') bottomInset: number = 0;
  // Measured height of the live list viewport; the empty-state item fills it
  // so the hint is vertically centred instead of sitting at a fixed 320vp.
  @State listViewportHeight: number = 0;
  // Fallback only; the real value is read directly from AppStorage. Keeping this
  // as @StorageProp would create the key with 800 and overwrite the real height
  // published by EntryAbility.
  private windowHeightVp: number = 800;
  @StorageProp('fontScale') @Watch('onFontSizeChanged') fontScale: number = 1;
  // Scale fixed UI font sizes with the system font size setting.
  private fs(size: number): number { return uiFontSize(size, this.fontScale); }
  @StorageProp('articleTitleFontSize') articleTitleFontSize: number = 17;
  @StorageProp('articleSummaryFontSize') articleSummaryFontSize: number = 15;
  @StorageProp('articleMetaFontSize') articleMetaFontSize: number = 13;
  // Article-list behavior settings (from Settings > Article List).
  @StorageProp('sortUnreadEarliest') sortUnreadEarliest: boolean = false;
  @StorageProp('swipeStartAction') swipeStartAction: number = SWIPE_TOGGLE_STARRED;
  @StorageProp('swipeEndAction') swipeEndAction: number = SWIPE_TOGGLE_READ;
  @StorageProp('showFeedIcon') showFeedIcon: boolean = true;
  @StorageProp('showFeedName') showFeedName: boolean = true;
  @StorageProp('showArticleImage') showArticleImage: boolean = true;
  @StorageProp('articleDescLength') articleDescLength: number = DESC_SHORT;
  @StorageProp('listSettingsTick') @Watch('onListSettingsChanged') listSettingsTick: number = 0;
  @StorageProp('readStatusTick') @Watch('onReadStatusChanged') readStatusTick: number = 0;
  @StorageProp('readStatusFlushedTick') @Watch('onReadStatusFlushed') readStatusFlushedTick: number = 0;
  @StorageProp('feedIconTick') @Watch('onFeedIconChanged') feedIconTick: number = 0;
  @StorageProp('accountSwitchTick') @Watch('onAccountSwitched') accountSwitchTick: number = 0;
  @StorageProp('feedDataTick') @Watch('onSyncBatch') syncBatchTick: number = 0;
  // Per-feed fetch state (local sync). applyFeedFilter() keeps loading/failed
  // feeds visible under the unread/starred filters; without this tick the
  // projection was never recomputed when a feed STARTED loading, so an
  // imported source stayed hidden (empty drawer) until the user switched
  // filters or the next batch refresh happened.
  @StorageProp('feedSyncStateTick') @Watch('onFeedSyncStateChanged') feedSyncStateTick: number = 0;
  // Global sync signal (page pull OR background): gates loadMore/expand.
  @StorageProp('syncActive') syncActive: boolean = false;
  // Bumped when any account's sync starts/stops. Read by isBusyRefreshing so
  // the empty state can tell whether the VISIBLE account is syncing (the
  // global `syncActive` is true even when only another account is).
  @StorageProp('syncActiveTick') syncActiveTick: number = 0;

  // Per-commit rows/counts signal: bumped on EVERY inserted batch with no time
  // throttle (the 800ms feedDataTick throttle let concurrently committing
  // batches collapse into a single 20 -> 300 jump). Badges stay on the
  // throttled tick; row reloads coalesce inside reloadSyncList.
  @StorageProp('syncRowsTick') @Watch('onSyncRows') syncRowsTick: number = 0;
  @StorageProp('syncFirstBatchTick') @Watch('onSyncFirstBatch') firstBatchTick: number = 0;
  @StorageProp('syncFinishedTick') @Watch('onSyncFinished') syncFinishedTick: number = 0;
  @StorageProp('articleListClearTick') @Watch('onListCleared') listClearTick: number = 0;
  @StorageLink('currentFilter') currentFilter: string = FILTER_UNREAD;

  @State articles: Article[] = [];
  // Lazily rebuilt id snapshot for prev/next navigation (invalidated on every
  // replace/append, not on read/star changes which keep the same ids).
  private articleIdCache: string[] | undefined = undefined;
  // Lazily rebuilt id -> live element map backing articleById(): rows read
  // read/star state through it (id-only row key, in-place mutations), so the
  // lookup must hit the current element, never a copy. Invalidated on
  // replace/append; in-place field writes keep it valid.
  private articleMap: Map<string, Article> | undefined = undefined;
  @State feeds: Feed[] = [];
  // Full, unfiltered feed list used only for article icon lookup. `feeds` is
  // filtered by "only unread feeds" for the drawer, which can drop a source
  // and make its articles lose their icon after marking read.
  @State iconFeeds: Feed[] = [];
  // feedId -> normalized icon src, rebuilt only when the feed list changes.
  // Avoids a linear scan on every article row render.
  private iconSrcMap: Map<string, string> = new Map();
  @State groups: FeedGroup[] = [];
  // Unfiltered group list; used to re-derive `groups` on filter switch without
  // an async DB read (which would momentarily pair new feeds with stale groups).
  private allGroups: FeedGroup[] = [];
  @State currentFeedId: string = '';
  @State currentGroupId: string = '';
  @State showFeedDrawer: boolean = false;
  @State isRefreshing: boolean = false;
  @State isSyncing: boolean = false;
  // False until the first list load (or the load after an account switch)
  // finishes: without this gate the empty-state item rendered for a frame
  // between mount/setArticles([]) and the async DB read, flashing
  // "还没有订阅源 / 暂无文章" even when data exists.
  @State listLoaded: boolean = false;
  @State searchText: string = '';
  // Plain field, NOT @State: onScrollIndex updates it at every row
  // boundary, and as a @State each update rebuilt the whole page — the
  // rebuild reset the HDS title bar's scroll-effect binding (and, in the
  // custom-bar era, cleared the backdrop snapshot), which is exactly why
  // the frost vanished at the moment a row scrolled out. No UI reads it.
  private firstVisibleIndex: number = 0;
  private visibleCount: number = 0;
  // Array generation: bumped by setArticles (the only full-replacement
  // point). firstVisibleGen records the generation the List last reported
  // firstVisibleIndex against; a mismatch means the reported index predates
  // the current array and marking must not use it.
  private layoutGen: number = 0;
  private firstVisibleGen: number = 0;
  // True once the user has genuinely scrolled (Dragging/Inertial) since the
  // current rows were laid out. The Android-aligned sweep marks EVERYTHING
  // above the viewport, so a stale large viewport report that slips past the
  // context-switch guard (a cancelled pre-switch fling delivering its
  // onScrollIndex late, after the guard lifted — the real scenario the old
  // MAX_SCROLL_MARK_STEP re-anchor used to catch) would mass-mark the whole
  // list above the fold; the gen guard cannot stop it because that report is
  // accepted through the normal onScrollIndex branch. Gating the sweep on
  // this flag keeps fast flings markable (unlike a step clamp) while making
  // stale/programmatic settles harmless; a skipped settle is self-healing
  // because the next settle re-sweeps everything above.
  private userScrolledSinceLayout: boolean = false;
  // Pagination state machine (stale-result guards / hasMore / dedupe) is a pure
  // class so it can be unit-tested; the component adds DB/UI side effects.
  private paging: ArticlePaging = new ArticlePaging();
  // Separate guard for badge/count refreshes so overlapping Watch callbacks
  // cannot pair feeds from one filter with groups from another.
  private feedRefreshSeq: number = 0;
  // Guards against an older refreshCounts resolving after a newer one.
  private countsSeq: number = 0;
  // LazyForEach data source mirroring `articles` (single source of truth is
  // still `articles`; every replacement goes through setArticles below).
  private dataSource: ArticleDataSource = new ArticleDataSource((article: Article) => articleRowKey(article));
  // Last DB aggregates (scoped + global). Cached so a purely local diff change
  // (readStatusTick) can re-derive counts instantly without two DB round trips;
  // the DB path (load / onReadStatusFlushed / onSyncBatch) refreshes the cache.
  private cachedScoped: ArticleCounts | undefined = undefined;
  private cachedGlobal: ArticleCounts | undefined = undefined;
  // AppStorage-backed so toggling it in Settings updates this always-mounted
  // list immediately, without relying on load()/onShown refresh timing.
  @StorageProp('markReadOnScroll') markReadOnScroll: boolean = false;
  @State unreadCount: number = 0;
  @State starredCount: number = 0;
  @State allCount: number = 0;
  // Global totals (all sources) for the drawer top row, independent of the
  // currently selected feed/group.
  @State globalUnread: number = 0;
  @State globalStarred: number = 0;
  @State globalAll: number = 0;
  // Slide transition between filter/feed contexts: the previous list slides out
  // while the new one slides in from the opposite edge.
  @State prevArticles: Article[] = [];
  @State curOffset: number = 0;
  @State prevOffset: number = 0;
  @State prevTopSpacer: number = 0; // height of rows scrolled above the snapshot
  // Clips the LIVE list wrapper only while a slide transition runs, so the
  // incoming list enters at the content-region edges — the same treatment the
  // outgoing snapshot gets (统一进出动画). Off at rest so rows scrolled out of
  // the viewport keep rendering behind the frosted bar + status bar (沉浸式).
  @State slideClipping: boolean = false;
  private scrollOffset: number = 0;
  // Current List scroll state; a sync-batch reload is deferred while the user
  // is dragging/flinging so it cannot re-key/re-anchor the list mid-scroll.
  private scrollState: ScrollState = ScrollState.Idle;
  private syncReloadRetryTimer: number = -1;
  // Set once the destination has been shown for the first time; later shows
  // (back from reader/settings) only refresh rows, not feeds/groups/counts.
  private hasBeenShown: boolean = false;
  private foregroundRefreshTimer: number = -1;
  private foregroundListener: () => void = (): void => {
    this.onAppForeground();
  };
  private lastSortUnreadEarliest: boolean = false;
  // Articles inserted above the viewport by a background/sync reload. They were
  // never seen by the user, so the scroll-mark sweep must not mark them read
  // just because they sit above the current scroll position. Each id leaves the
  // set as soon as it appears in the viewport.
  private unseenArticleIds: Set<string> = new Set<string>();
  // Drives the visible article list; used by the title-bar tap to scroll to top
  // and to close the swipe menu after a swipe-action tap.
  private listScroller: ListScroller = new ListScroller();

  /** Root page uses the shared scroller Index binds to the HDS title bar. */
  private scroller(): ListScroller {
    return this.isRoot ? rootListScroller : this.listScroller;
  }

  private isWideLayout(): boolean {
    // Two-pane split is a large-screen feature only: a tablet / unfolded
    // foldable (published by EntryAbility as `wideFormFactor`), in a landscape
    // window, with the control-center rotation lock OFF. A plain phone rotated
    // to landscape must stay single-column, and a locked rotation must never
    // enter split mode even if the window is landscape.
    if (!this.isRoot || !this.splitCapable || this.rotationLocked
      || this.windowWidthVp < WIDE_LAYOUT_MIN_WIDTH) {
      return false;
    }
    const h: number = this.winHeightVp > 0 ? this.winHeightVp : this.fullWindowHeight();
    return h > 0 && this.windowWidthVp > h;
  }

  /** Stored breakpoint string back to the WidthBreakpoint enum. */
  private currentBreakpoint(): WidthBreakpoint {
    if (this.widthBreakpoint === 'xs') {
      return WidthBreakpoint.WIDTH_XS;
    }
    if (this.widthBreakpoint === 'md') {
      return WidthBreakpoint.WIDTH_MD;
    }
    if (this.widthBreakpoint === 'lg') {
      return WidthBreakpoint.WIDTH_LG;
    }
    if (this.widthBreakpoint === 'xl') {
      return WidthBreakpoint.WIDTH_XL;
    }
    return WidthBreakpoint.WIDTH_SM;
  }

  /** Subscription drawer width: a 66% overlay on phones, a comfortable fixed
   *  pane on tablets / 2in1 (official BreakpointType lookup). */
  private drawerWidth(): string {
    return this.drawerWidthByBreakpoint.getValue(this.currentBreakpoint());
  }

  private splitVisible(): boolean {
    return this.isWideLayout() && !this.splitHidden;
  }

  private splitColumnWidth(): number {
    return this.windowWidthVp - this.splitWidth;
  }

  private fullWindowHeight(): number {
    const stored: number | undefined = AppStorage.get<number>('windowHeightVp');
    return stored !== undefined && stored > 0 ? stored : this.windowHeightVp;
  }

  /** Distance from the window top to the article content (status bar + the
   *  HDS title bar), measured from the live layout when available. */
  private embeddedReaderTopInset(): number {
    return this.contentTopVp > 0 ? this.contentTopVp : this.topInset + 66;
  }

  /** Close the split-view reader without touching the root route stack. */
  private dismissInnerReader(): void {
    if (!this.innerReadingOpen) {
      return;
    }
    this.innerReadingOpen = false;
    AppStorage.setOrCreate<boolean>('splitReaderActive', false);
  }

  private closeInnerReader(): void {
    this.dismissInnerReader();
    // The list is not re-shown by a Navigation pop here, so refresh read/star
    // state the reader may have changed.
    this.load(false, this.isSyncing, false);
  }

  /** Leaving split view while an article is open: keep the article by moving
   *  it onto the root stack at full width. When the window shrank (rotation to
   *  portrait), remember enough to restore the split reader once the window
   *  widens again; an explicit split-pane close does not restore later. */
  private pendingSplitRestore: boolean = false;
  private pendingSplitScope: ArticleScope = { feedId: '', groupId: '', filter: '', searchText: '' };
  private pendingSplitListIds: string[] = [];

  private promoteInnerReaderToRoot(restoreOnSplit: boolean): void {
    if (!this.innerReadingOpen) {
      return;
    }
    const articleId: string = this.innerArticleId;
    const scope: ArticleScope = this.innerScope;
    const listIds: string[] = this.innerListIds;
    if (restoreOnSplit) {
      this.pendingSplitRestore = true;
      this.pendingSplitScope = scope;
      this.pendingSplitListIds = listIds;
      // The pushed reader may page to another article; it publishes the
      // current id here so the restore re-opens what the user is reading.
      AppStorage.setOrCreate<string>('routeReaderArticleId', articleId);
    }
    this.dismissInnerReader();
    openArticle(articleId, scope, listIds);
  }

  /** Rotating back to a wide window: if we promoted the reader to the root
   *  stack on shrink, pop it and re-open it inside the split column so the
   *  split reading session survives the rotation round-trip. */
  private restoreSplitReaderIfPending(): void {
    if (!this.pendingSplitRestore) {
      return;
    }
    this.pendingSplitRestore = false;
    const names: string[] = navStack.getAllPathName();
    const top: string = names.length > 0 ? names[names.length - 1] : '';
    // Only restore if our promoted reader is still the top route; if the user
    // navigated elsewhere while in portrait, leave that screen alone.
    if (top !== ROUTE_READING) {
      return;
    }
    const storedId: string | undefined = AppStorage.get<string>('routeReaderArticleId');
    const articleId: string = storedId !== undefined && storedId.length > 0 ? storedId : '';
    if (articleId.length === 0) {
      return;
    }
    this.innerArticleId = articleId;
    this.innerScope = this.pendingSplitScope;
    this.innerListIds = this.pendingSplitListIds;
    this.innerReadingOpen = true;
    AppStorage.setOrCreate<boolean>('splitReaderActive', true);
    // Pop the full-width reader route, revealing the root page whose split
    // column now hosts the reader again.
    goBack();
  }

  /** Page X offset: split pane width in wide mode, drawer width when the
   *  overlay drawer is open, else 0. */
  private pageOffsetX(): string | number {
    if (this.splitVisible()) {
      return this.splitWidth;
    }
    return this.showFeedDrawer ? this.drawerWidth() : '0%';
  }

  private onWindowWidthChanged(): void {
    if (this.isWideLayout()) {
      this.splitHidden = false;
      // Entering wide layout retires the overlay drawer: its dim layer and
      // tap catcher would otherwise linger above the split pane.
      this.showFeedDrawer = false;
      this.restoreSplitReaderIfPending();
    } else {
      // No article column to host the nested reader any more: promote it onto
      // the root stack so portrait gets the real full-screen reader (own
      // header, working list drawer). It is restored to the split column when
      // the window widens again.
      this.promoteInnerReaderToRoot(true);
    }
  }
  // Context switches replace the rows while the List keeps its old scroll
  // offset. Until it snaps back to index 0, onScrollIndex reports the stale
  // offset against the NEW rows and would mark off-screen articles as read.
  private suppressScrollMark: boolean = false;
  private contextSeq: number = 0;
  // True while waiting for onScrollIndex(0) to confirm the snap-to-top after a
  // context switch. A stale large start arriving in this window is ignored.
  private awaitingTopConfirm: boolean = false;
  // Target offsets frozen at prepareSlide time so a late replayed onChange
  // cannot reverse the direction mid-transition.
  private targetCurOffset: number = 0;
  private targetPrevOffset: number = 0;
  // Direction source that only ever changes inside onFilterChange. It is not
  // tied to AppStorage propagation, so it cannot desync from the visible tab.
  private selectedFilterIndex: number = 0;
  private slideTimer: number = 0;
  // Generation counter for the filter/context slide: a new prepareSlide
  // invalidates the previous slide's onFinish / backstop callbacks so they
  // cannot clear the newer slide's fresh snapshot.
  private slideGen: number = 0;
  private contextTimer: number = 0;
  private searchTimer: number = 0;
  private searchInputTimer: number = 0;
  // Final-tick value already turned into a toast; prevents the watcher (which
  // may fire a frame later) from showing a second "同步完成" after sync().
  private lastSyncToastTick: number = 0;
  private slideAnimating: boolean = false;
  // Deferred second batch: fill the rest of the list after the first paint.
  private expandTimer: number = 0;
  // Set on disappear so multi-step async work (expandToFullPage) stops issuing
  // DB queries and touching state after the component is gone.
  private disposed: boolean = false;
  // A sync-batch list reload is in flight: scroll marking defers to the
  // reload's re-anchor so the stale viewport index cannot sweep freshly
  // inserted rows into a scroll mark.
  private syncListRefreshInFlight: boolean = false;
  // Coalesces row reloads during a commit storm into one replace (counts still
  // update per commit via applyCountsDelta).
  private syncRowsReloadTimer: number = -1;
  // Coalesces a tick that arrived while a sync list reload was committing;
  // the in-flight pass re-runs once so the newer committed rows are shown.
  private syncReloadQueued: boolean = false;
  // An account switch rebuilds the list from another account's rows; a sync
  // reload in that window would resurrect the old account's rows mid-switch.
  private accountSwitchInFlight: boolean = false;
  @State showSearch: boolean = false;
  // Cold-start "search" route: opens the search bar shortly after the list
  // layout exists (cleared on dispose).
  private routeSearchTimer: number = 0;
  // Android FlowPage scrolls to the top before revealing the search bar. This
  // flag defers showing it until onScrollIndex reports index 0, so the list
  // reflow caused by inserting the bar cannot immediately auto-hide it again.
  private pendingShowSearch: boolean = false;
  @State accountName: string = '';
  @State accountTypeLabel: string = '';
  @State accountType: AccountType = AccountType.LOCAL;
  // Kept in sync on account switch so global count deltas are scoped to the
  // active account (pending marks from the old account must not leak).
  private activeAccountId: string = '';
  @State showArticleMenu: boolean = false;
  @State menuArticleId: string = '';
  @State menuArticleRead: boolean = false;
  @State menuArticleStarred: boolean = false;
  @State showMarkReadMenu: boolean = false;
  @State editFeed: Feed | undefined = undefined;
  @State showSubscribe: boolean = false;

  private surfaceColor(): string {
    return themeSurfaceColor(this.themeIndex, this.darkMode);
  }

  private textColor(): string {
    return themeTextColor(this.themeIndex, this.darkMode);
  }

  private secondaryColor(): string {
    return themeSecondaryColor(this.themeIndex, this.darkMode);
  }

  private primaryColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  private starColor(): string {
    return themeStarColor(this.themeIndex, this.darkMode);
  }

  /** Canonical setter: keep `articles` and the LazyForEach source in sync. */
  private setArticles(items: Article[]): void {
    // The reported viewport index stays valid across this replacement only
    // when the same article still sits at it; otherwise the List must
    // re-report (onScrollIndex) before scroll marking may use it again.
    const anchorIndex: number = this.firstVisibleIndex;
    const sameAnchor: boolean = anchorIndex < items.length && anchorIndex < this.articles.length
      && items[anchorIndex].id === this.articles[anchorIndex].id;
    this.layoutGen++;
    this.firstVisibleGen = sameAnchor ? this.layoutGen : this.layoutGen - 1;
    // New rows: no user scroll has happened against them yet. The sweep in
    // markScrolledArticles stays disabled until a real Dragging/Inertial
    // frame re-arms it (see userScrolledSinceLayout).
    this.userScrolledSinceLayout = false;
    this.articles = items;
    this.articleIdCache = undefined;
    this.articleMap = undefined;
    this.dataSource.replace(items);
    // Rows render read/star/icon state through live lookups (id-only row
    // key), so a reload must wake reused nodes to re-read the fresh array:
    // without this bump, a server-side state change would not re-render
    // mounted rows until they were recycled.
    bumpTick('rowsTick');
  }

  onReadStatusChanged(): void {
    // The store is the single source of truth. Re-project its diffs onto the
    // loaded rows (keeping read rows gray in the list) and re-derive counts.
    readStatusStore.applyTo(this.articles);
    // Rows re-render on their own readStatusTick @StorageProp; subscriber
    // order versus this @Watch carries no contract (same class as the icon
    // map in onFeedIconChanged), and a row that rendered BEFORE applyTo read
    // the stale array with that tick already consumed (ReadingView marks are
    // NOT pre-flipped list-side, so split mode / returning to the list showed
    // stale read state). Re-arm every mounted row AFTER the projection.
    bumpTick('rowsTick');
    // Rows were mutated in place (applyTo) or swapped (markScrolledArticles);
    // notify ONLY the rows whose articleRowKey changed. The unconditional
    // replace() here fired onDataReloaded on every optimistic mark — that
    // re-keyed and re-anchored the whole list, and the screen blinked the
    // moment unread rows scrolled out and markScrolledArticles ran on finger
    // release.
    //
    // The store also reports WHICH ids changed, so the common path only
    // re-keys those rows; the full diff stays as a fallback for ticks that
    // arrive without a recorded id (e.g. restored/legacy paths).
    const changedIds: string[] = readStatusStore.drainChangedIds();
    if (changedIds.length > 0) {
      this.dataSource.notifyIdsChanged(changedIds);
    } else {
      this.dataSource.notifyKeysChanged();
    }
    // Purely local diff change: re-derive counts from the cached DB baseline.
    this.applyCountsDelta();
  }

  /** The store committed a batch to the DB: re-read per-feed unread badges so
   *  the subscription drawer shows the authoritative counts. */
  private onReadStatusFlushed(): void {
    this.refreshFeeds();
  }

  private async refreshCounts(): Promise<void> {
    const seq: number = ++this.countsSeq;
    // Counts = DB aggregate + local diff delta. No dual counters to keep in sync.
    // When no feed/group scope is selected the scoped and global aggregates are
    // the same query: pay for it once (the default "all" view is common).
    const globalScope: boolean = this.currentFeedId.length === 0 && this.currentGroupId.length === 0;
    let scoped: ArticleCounts;
    let global: ArticleCounts;
    if (globalScope) {
      global = await rssRepository.articleCounts();
      scoped = global;
      if (seq !== this.countsSeq) {
        return;
      }
    } else {
      // The scoped and global aggregates have no data dependency on each other:
      // fetch them together so an optimistic mark does not pay two serial DB
      // round trips on every render.
      const pairs: [ArticleCounts, ArticleCounts] = await Promise.all([
        rssRepository.articleCounts(this.currentFeedId, this.currentGroupId),
        rssRepository.articleCounts(),
      ]);
      if (seq !== this.countsSeq) {
        return;
      }
      scoped = pairs[0];
      global = pairs[1];
    }
    // Cache the authoritative baseline; applyCountsDelta derives the shown
    // values from it so readStatusTick (local-only) needs no DB round trip.
    this.cachedScoped = scoped;
    this.cachedGlobal = global;
    this.applyCountsDelta();
  }

  /** Re-derive the displayed counts from the cached DB baseline + local delta.
   *  No DB access — safe to call on every optimistic mark. */
  private applyCountsDelta(): void {
    const scoped: ArticleCounts | undefined = this.cachedScoped;
    const global: ArticleCounts | undefined = this.cachedGlobal;
    if (scoped === undefined || global === undefined) {
      return; // baseline not loaded yet; the DB path will populate it
    }
    // Without a feed/group scope the scoped aggregate equals the active
    // account's global aggregate: derive its delta per account too, otherwise
    // pending marks from another account leak into this header count.
    const unscoped: boolean = this.currentFeedId.length === 0 && this.currentGroupId.length === 0;
    const scopedUnreadDelta: number = unscoped
      ? readStatusStore.unreadDeltaForAccount(this.activeAccountId)
      : readStatusStore.unreadDelta(this.currentFeedId, this.currentGroupId, false);
    this.unreadCount = Math.max(0, scoped.unread + scopedUnreadDelta);
    // Scope the delta to the feed, like the DB aggregate above; using ''
    // inflated every other feed's starred count after one local star.
    this.starredCount = scoped.starred + (unscoped
      ? readStatusStore.starredDeltaForAccount(this.activeAccountId)
      : readStatusStore.starredDelta(this.currentFeedId));
    this.allCount = scoped.total;
    // Global totals for the drawer top row, never scoped by feed/group.
    this.globalUnread = Math.max(
      0, global.unread + readStatusStore.unreadDeltaForAccount(this.activeAccountId)
    );
    this.globalStarred = global.starred + readStatusStore.starredDeltaForAccount(this.activeAccountId);
    this.globalAll = global.total;
    // Publish the banner total and a monotonically increasing tick. The
    // drawer's banner row is a ForEach keyed by this value, so it rebuilds
    // even while the drawer stays mounted across an account switch.
    AppStorage.setOrCreate<number>('drawerBannerCount', this.drawerTotalCount());
    bumpTick('drawerBannerTick');
    this.publishNavTitle();
  }

  /** First batch size: roughly two screens of rows, adapted to the device.
   *  Once the list has rendered we use the real measured visible-row count,
   *  which automatically accounts for screen height, font scale, orientation
   *  and split view. Before the first render we fall back to an estimate. */
  private firstPageSize(): number {
    const stored: number | undefined = AppStorage.get<number>('windowHeightVp');
    const winH: number = stored !== undefined && stored > 0 ? stored : this.windowHeightVp;
    const chrome: number = this.topInset + this.bottomInset + 160;
    const usable: number = Math.max(240, winH - chrome);
    const estimatedRows: number = Math.max(5, Math.floor(usable / this.estimatedRowHeight()));
    const perScreen: number = this.visibleCount > 0 ? this.visibleCount : estimatedRows;
    return Math.min(80, Math.max(20, perScreen * 2));
  }

  /** Sort ascending only for the unread filter (Android: starred/all are fixed DESC). */
  private sortAscending(): boolean {
    return this.sortUnreadEarliest && this.currentFilter === FILTER_UNREAD;
  }

  /** Identity of the current ordering. Any change invalidates paged appends. */
  private computeOrderKey(): string {
    return [
      this.currentFeedId, this.currentGroupId, this.currentFilter,
      this.searchText, this.sortAscending() ? 'asc' : 'desc',
    ].join('|');
  }

  /** Estimated height of one article row (vp), derived from the same display
   *  settings the row renderer uses. Display toggles change row height, so the
   *  first-page estimate must track them; otherwise the initial batch is too
   *  small (blank space) or too large (wasted rows) before real measurement. */
  private estimatedRowHeight(): number {
    const titleLines: number = 2;
    const summaryLines: number = this.articleDescLength === DESC_NONE
      ? 0 : (this.articleDescLength === DESC_LONG ? 3 : 2);
    // ~1.3 line-height factor, plus top margins and vertical padding.
    const title: number = titleLines * this.articleTitleFontSize * this.fontScale * 1.3;
    const summary: number = summaryLines > 0
      ? 6 * this.fontScale + summaryLines * this.articleSummaryFontSize * this.fontScale * 1.3
      : 0;
    const meta: number = 6 * this.fontScale + this.articleMetaFontSize * this.fontScale * 1.4;
    // A thumbnail sits on the right; when shown it sets a minimum row height.
    const image: number = this.showArticleImage ? 64 : 0;
    const padding: number = 28 * this.fontScale;
    return Math.max(title + summary + meta + padding, image + padding);
  }

  /** Slide travel distance: one full screen height. The old fixed 1000 could
   *  undershoot the list region on large windows (tablet / large fold), so the
   *  outgoing list's tail was still inside the window when the snapshot was
   *  cleared — the leftover old rows flashing away under the see-through
   *  title bar. Traveling exactly one window guarantees the old list is fully
   *  offscreen the moment the animation ends, on any device. */
  private slideDistance(): number {
    const stored: number | undefined = AppStorage.get<number>('windowHeightVp');
    return stored !== undefined && stored > 0 ? stored : DISTANCE;
  }

  /** Begin a slide transition: snapshot old rows on top, covering the list. */
  private prepareSlide(direction: number): void {
    const distance: number = this.slideDistance();
    this.slideGen++;
    // Even when the current list is empty we still run the transition: the new
    // list slides in from the correct edge, there is just no outgoing snapshot.
    // Freeze the direction into concrete offsets now. A later replayed onChange
    // must not be able to change these.
    this.targetCurOffset = 0;
    this.targetPrevOffset = direction > 0 ? -distance : distance;
    // Snapshot only the visible rows (+ a small buffer), not all 500. Rows
    // scrolled above the viewport are represented by a single spacer so the
    // outgoing frame still matches what the user was looking at.
    const start: number = this.firstVisibleIndex;
    const end: number = Math.min(
      this.articles.length,
      start + this.visibleCount + 2
    );
    this.prevArticles = this.articles.slice(start, end);
    this.prevTopSpacer = this.scrollOffset > 0 ? this.scrollOffset : 0;
    this.slideAnimating = true;
    this.slideClipping = true;
    this.prevOffset = 0;
    // New list starts offscreen on the opposite side; it animates in with the
    // new content once loading completes.
    this.curOffset = direction > 0 ? distance : -distance;
  }

  /** Slide old rows out and new rows in using the offsets frozen at prepare. */
  private finishSlide(): void {
    if (!this.slideAnimating) {
      return;
    }
    this.slideAnimating = false;
    if (this.slideTimer !== 0) {
      clearTimeout(this.slideTimer);
      this.slideTimer = 0;
    }
    const gen: number = this.slideGen;
    this.getUIContext().animateTo(
      {
        duration: SLIDE_DURATION,
        curve: Curve.EaseOut,
        // Clear the snapshot when the animation REALLY finishes. The old
        // wall-clock setTimeout(200) ran in parallel with the animation: the
        // heavy re-render right after a tab switch (new rows + counts) delays
        // the animation's first frames, the timer won the race, and the old
        // rows that had not fully exited yet vanished in place under the
        // translucent title bar.
        onFinish: () => {
          if (gen === this.slideGen) {
            this.clearSlideSnapshot();
          }
        },
      },
      () => {
        this.curOffset = this.targetCurOffset;
        this.prevOffset = this.targetPrevOffset;
      }
    );
    // Backstop only: if the animation is interrupted and onFinish never
    // fires, still clean the snapshot up — but late (3x the duration) so a
    // stalled exit is never cut short by the timer again.
    this.slideTimer = setTimeout(() => {
      this.slideTimer = 0;
      if (gen === this.slideGen) {
        this.clearSlideSnapshot();
      }
    }, SLIDE_DURATION * 3);
  }

  /** Unmount the outgoing snapshot and reset its translate. Idempotent; the
   *  slideGen guard in the callers keeps a previous slide's late callbacks
   *  from clearing a newer slide's snapshot. */
  private clearSlideSnapshot(): void {
    if (this.slideTimer !== 0) {
      clearTimeout(this.slideTimer);
      this.slideTimer = 0;
    }
    this.prevArticles = [];
    this.prevOffset = 0;
    // Slide fully done (or cancelled): release the live list's clip so rows
    // scrolled out of its viewport render behind the frosted bar again.
    this.slideClipping = false;
  }

  /** Set feeds + groups together from the cached unfiltered lists, keeping the
   *  drawer group headers and their feeds consistent for the active filter. */
  private applyFeedFilter(): void {
    // Shared rule with the unit-tested filterFeedsByDrawer (unread/starred keep
    // only feeds with a count), extended with a predicate for feeds that are
    // still fetching or failed: an imported source must stay visible — with its
    // spinner/error icon — instead of vanishing before its first article
    // arrives. Feeds keep iconFeeds order so the drawer order never changes
    // while states settle.
    this.feeds = filterFeedsByDrawer(
      this.iconFeeds, this.currentFilter, (feed: Feed): boolean => isFeedSyncPending(feed.id)
    );
    const groupIds: Set<string> = new Set<string>();
    for (const feed of this.feeds) {
      if (feed.groupId.length > 0) {
        groupIds.add(feed.groupId);
      }
    }
    this.groups = this.allGroups.filter((group: FeedGroup): boolean => groupIds.has(group.id));
  }

  /** Refresh the drawer's per-feed unread badges and global totals after a
   *  read/star change, so both the per-source badges and the top banner count
   *  stay in sync with the database. */
  private async refreshFeeds(): Promise<void> {
    const seq: number = ++this.feedRefreshSeq;
    // Feeds and groups are independent DB reads; fetch them together so badge
    // refreshes during a sync do not pay two serial round trips.
    const lists: [Feed[], FeedGroup[]] = await Promise.all([
      rssRepository.listFeeds(),
      rssRepository.listGroups(),
    ]);
    const allFeeds: Feed[] = lists[0];
    const allGroups: FeedGroup[] = lists[1];
    if (seq !== this.feedRefreshSeq) return;
    this.iconFeeds = allFeeds;
    this.rebuildIconMap();
    this.allGroups = allGroups;
    this.applyFeedFilter();
    // Global totals drive the drawer's top "全部/未读/星标" row.
    await this.refreshCounts();
  }

  /** Lightweight mid-sync refresh: per-source badges come from the feed rows,
   *  so they must be re-read on every batch. Groups and the filter projection
   *  are untouched (a sync never renames a feed or changes its group), which
   *  avoids rebuilding the whole drawer four times a second. Counts are NOT
   *  aggregated here: onSyncBatch's reloadSyncList() -> load() ends in
   *  refreshCounts(), so a second refreshCounts in the same tick would double
   *  the two articleCounts queries every 800ms batch. When reloadSyncList is
   *  gated (context/account switch in flight), that switch's own load also
   *  runs refreshCounts, so the counts never go stale beyond one tick. */
  private async refreshFeedBadges(): Promise<void> {
    const seq: number = ++this.feedRefreshSeq;
    const feeds: Feed[] = await rssRepository.listFeeds();
    if (seq !== this.feedRefreshSeq) return;
    this.iconFeeds = feeds;
    this.rebuildIconMap();
    // A sync can hydrate feeds that were imported just before it started. If
    // any of them belongs to a group the drawer has not read yet, refresh the
    // group list too — otherwise the sources render without their folders
    // until the filter/selection changes force a full reload.
    const knownGroups: Set<string> = new Set<string>();
    for (const group of this.allGroups) {
      knownGroups.add(group.id);
    }
    const missingGroup: boolean = feeds.some((feed: Feed): boolean =>
      feed.groupId.length > 0 && !knownGroups.has(feed.groupId)
    );
    if (missingGroup) {
      this.allGroups = await rssRepository.listGroups();
      if (seq !== this.feedRefreshSeq) return;
    }
    this.applyFeedFilter();
  }

  onFeedIconChanged(): void {
    // Rows subscribe to feedIconTick themselves and re-read the icon through
    // their iconSrcFor callback, so no per-row notify is needed here (the old
    // notifyRowsChanged path never re-rendered same-key rows anyway —
    // LazyForEach only re-renders on a key change, faqs-arkui-828). Just
    // refresh the src lookup map and the drawer's feed rows.
    this.rebuildIconMap();
    // The drawer reads icons straight from the feed rows.
    this.feeds = this.feeds.slice();
    this.iconFeeds = this.iconFeeds.slice();
    // Listener order between this @Watch and the rows' own feedIconTick
    // re-render is NOT guaranteed: a row may re-evaluate BEFORE this rebuild
    // and read the stale icon map, and that tick is then spent. Bump
    // rowsTick AFTER the rebuild so every mounted row re-reads the fresh map
    // regardless of order (one extra minimal-update pass, 300ms-coalesced).
    bumpTick('rowsTick');
  }

  /** First content batch landed: stop the spinner AND reload the list so the
   *  new articles appear at once (the batch is already committed). The "同步完成"
   *  toast still comes at sync end. */
  onSyncFirstBatch(): void {
    if (this.isSyncing) {
      this.isRefreshing = false;
    }
    // Reload now with the first batch committed, preserving paging depth and
    // the reader's anchor. Without this the list would keep showing stale data
    // until onSyncFinished, so the UI would jump only when the final toast
    // appears.
    this.cancelQueuedSyncRowsRefresh();
    this.reloadSyncList();
  }

  /** The whole sync has ended. Reload once with everything committed; only
   *  startup syncs (no page-level pull) show their toast here. */
  onSyncFinished(): void {
    this.cancelQueuedSyncRowsRefresh();
    // Per-account syncs can overlap (A syncing in the background, user switched
    // to B): only reload/report when the finished sync belongs to the account
    // currently shown. Legacy/blank ids keep the old behaviour.
    const finishedAccountId: string = AppStorage.get<string>('syncFinishedAccountId') ?? '';
    const activeAccountId: string = settingsStore.get().activeAccountId;
    if (finishedAccountId.length > 0 && activeAccountId.length > 0
      && finishedAccountId !== activeAccountId) {
      return;
    }
    this.reloadSyncList();
    // Read the authoritative AppStorage values: @StorageProp may not have
    // propagated yet, which could otherwise show a stale "success" or miss the
    // toast entirely. Page-level sync() claims the same tick, so this only
    // reports background syncs (EntryAbility) with no awaiting caller.
    const tick: number = AppStorage.get<number>('syncFinishedTick') ?? 0;
    if (!this.isSyncing && tick !== this.lastSyncToastTick) {
      this.lastSyncToastTick = tick;
      const ok: boolean = AppStorage.get<boolean>('syncFinishedOk') ?? true;
      const failed: number = AppStorage.get<number>('syncFailedCount') ?? 0;
      if (ok) {
        ToastUtil.show(this.getUIContext(), t('sync_done'));
      } else {
        ToastUtil.show(this.getUIContext(),
          failed > 0 ? t('sync_done_failed', failed) : t('sync_failed'));
      }
    }
  }

  /** Debug wipe of all articles: reload without a misleading "同步完成" toast. */
  onListCleared(): void {
    this.load(false, true);
  }

  /** A sync batch was committed (throttled to NOTIFY_INTERVAL_MS by the sync
   *  services): refresh unread badges live. Feed rows are the source of
   *  per-feed badges, so re-read them; group/filter state is left alone (a
   *  sync never renames a feed or changes groups) to avoid rebuilding the
   *  whole drawer on every 800ms batch. Rows/counts are NOT refreshed here —
   *  that is onSyncRows below, which fires per commit. */
  onSyncBatch(): void {
    this.refreshFeedBadges();
  }

  /** App resumed: reload feeds/groups/counts/rows from the DB so background
   *  extension writes (invisible to our AppStorage ticks) become visible. */
  onAppForeground(): void {
    // No hasBeenShown guard: the root list's NavDestination.onShown may never
    // run, leaving that flag false, and this event then returned before any
    // refresh. A redundant refresh during startup is harmless.
    // Background sync writes from another process, so its ticks never reach
    // this page. Refresh counts and the drawer explicitly, independently of
    // load(): a concurrent rows-only onShown load can invalidate load's paging
    // sequence before it reaches refreshCounts(), which left the header stuck
    // at the pre-background unread count even though the rows were reloaded.
    // Two list instances can each subscribe (root + split host). Coalesce them
    // so one resume
    // costs one counts query + one reload instead of five.
    if (this.foregroundRefreshTimer !== -1) {
      clearTimeout(this.foregroundRefreshTimer);
    }
    this.foregroundRefreshTimer = setTimeout(() => {
      this.foregroundRefreshTimer = -1;
      const previousTotal: number | undefined = this.cachedGlobal?.total;
      this.refreshCounts().then(() => {
        this.refreshFeedBadges();
        // No rows were added while we were away: only the counts may have
        // changed (e.g. reconciliation). Reloading the list here moved the
        // scroll position for no reason, which is the regression this guard
        // removes.
        if (previousTotal !== undefined && this.cachedGlobal !== undefined
          && this.cachedGlobal.total === previousTotal) {
          return;
        }
        // Product choice (B): when the background refresh inserted unseen rows
        // ABOVE the viewport, jump to the top so the user lands on the newest
        // articles instead of being silently pushed down. Appended-at-the-bottom
        // rows (ascending sort) keep the current position.
        this.reloadSyncList(true).then(() => {
        let insertedAbove: boolean = false;
        for (const article of this.articles.slice(0, Math.max(0, this.firstVisibleIndex))) {
          if (this.unseenArticleIds.has(article.id)) {
            insertedAbove = true;
            break;
          }
        }
        if (insertedAbove) {
          try {
            this.scroller().scrollToIndex(0, false, ScrollAlign.START);
          } catch (error) {
            Logger.warn(`Scroll-to-top after background update failed: ${(error as Error).message}`);
          }
          this.firstVisibleIndex = 0;
        }
        }).catch((error: Error) => {
          Logger.warn(`Foreground reload failed: ${error.message}`);
        });
      }).catch((error: Error) => {
        Logger.warn(`Foreground counts refresh failed: ${error.message}`);
      });
    }, 200);
  }

  /** A feed's fetch state changed (local sync): re-project the drawer rows.
   *  Feeds that are loading/failed are exempt from the unread/starred
   *  count filter (see applyFeedFilter), so this is what makes an imported
   *  source appear with its spinner as soon as its fetch starts instead of
   *  only after the user switched filters. Cheap: it only re-filters the
   *  cached feed list, no DB read. */
  onFeedSyncStateChanged(): void {
    this.applyFeedFilter();
  }

  /** A committed batch's rows: reload the visible list immediately, anchored
   *  to what the reader is looking at (see reloadSyncList). Unthrottled per
   *  commit (Android parity: Room invalidates on every DB write); overlapping
   *  ticks coalesce inside reloadSyncList, so clustered commits still cost at
   *  most one extra reload. */
  onSyncRows(): void {
    // Counts still refresh within one coalescing window (300ms) instead of
    // running the O(pending-diff) delta scans + AppStorage writes on every
    // single commit; rows share the same coalesced reload.
    if (this.syncRowsReloadTimer === -1) {
      this.syncRowsReloadTimer = setTimeout((): void => {
        this.syncRowsReloadTimer = -1;
        this.applyCountsDelta();
        this.reloadSyncList();
      }, 300);
    }
  }

  /** Sync-driven list reload that preserves the reader's anchor: captures the
   *  top visible article before the reload, then realigns scroll to it
   *  afterwards. Rows a batch inserted above the viewport are therefore
   *  never mistaken for "scrolled past" and cannot be mass-marked read by
   *  the next scroll settle (the generation guard also blocks the stale
   *  pre-reload viewport index until the List re-reports). At the top no
   *  realignment is needed: the newly inserted head rows are what the user
   *  should see next. Called from a 300ms coalescing timer (onSyncRows) and
   *  on first/final batch, so a commit storm costs at most one reload per
   *  window. */
  private async reloadSyncList(skipCounts: boolean = false): Promise<void> {
    if (this.disposed) {
      return;
    }
    // Never re-key/re-anchor the list while the user is actively dragging or
    // flinging: retry once the settle callback reports Idle.
    if (this.scrollState !== ScrollState.Idle) {
      this.scheduleSyncReloadRetry();
      return;
    }
    if (this.syncReloadRetryTimer !== -1) {
      clearTimeout(this.syncReloadRetryTimer);
      this.syncReloadRetryTimer = -1;
    }
    // A context switch / slide / account switch owns the list right now; its
    // own load is authoritative and a beginLoad here would supersede it and
    // strand its guards. The next tick retries after it settles.
    if (this.suppressScrollMark || this.slideAnimating || this.accountSwitchInFlight) {
      return;
    }
    // Coalesce a tick that arrived while a reload was still committing: the
    // in-flight pass re-runs once with the newer rows.
    if (this.syncListRefreshInFlight) {
      this.syncReloadQueued = true;
      return;
    }
    const anchorIndex: number = this.firstVisibleIndex;
    const anchorArticle: Article | undefined =
      anchorIndex > 0 && anchorIndex < this.articles.length
        ? this.articles[anchorIndex] : undefined;
    this.syncListRefreshInFlight = true;
    try {
      // rowsOnly: a sync batch only changes article rows; feeds/groups are
      // unaffected and their queries are the expensive ones.
      if (!(await this.load(false, true, true, undefined, true, skipCounts))) {
        return;
      }
      if (anchorArticle === undefined) {
        // At the top (or the list was empty): nothing to realign.
        return;
      }
      const newIndex: number = this.articles.findIndex(
        (item: Article): boolean => item.id === anchorArticle.id
      );
      if (newIndex < 0) {
        // The anchor row left the current filter (e.g. reconciliation marked
        // it read on the UNREAD tab). Do NOT write the List's (possibly
        // stale) position anywhere: the generation guard keeps the stale
        // pre-reload viewport index out of scroll marking until the List
        // re-reports against the new array.
        return;
      }
      if (newIndex !== anchorIndex) {
        try {
          this.scroller().scrollToIndex(newIndex, false);
        } catch (error) {
          // List may not have laid out the new rows yet; the anchor shifts by
          // the inserted count and the next scroll settle re-anchors safely.
        }
      }
      this.firstVisibleIndex = newIndex;
    } finally {
      this.syncListRefreshInFlight = false;
      if (this.syncReloadQueued) {
        this.syncReloadQueued = false;
        this.reloadSyncList();
      }
    }
  }

  /** Drop a queued coalesced sync-rows reload: a first/final batch reload is
   *  about to run, and letting the timer fire afterwards would reload twice. */
  private cancelQueuedSyncRowsRefresh(): void {
    if (this.syncRowsReloadTimer !== -1) {
      clearTimeout(this.syncRowsReloadTimer);
      this.syncRowsReloadTimer = -1;
    }
  }

  /** Retry a scroll-deferred sync reload shortly (also woken immediately by
   *  the Idle scroll callback, so it normally runs on finger-up). */
  private scheduleSyncReloadRetry(): void {
    if (this.syncReloadRetryTimer !== -1) {
      return;
    }
    this.syncReloadRetryTimer = setTimeout((): void => {
      this.syncReloadRetryTimer = -1;
      this.reloadSyncList();
    }, 300);
  }

  async onAccountSwitched(): Promise<void> {
    // Block sync-batch list reloads for the whole switch: they read the OLD
    // account's rows and would resurrect them between the clear below and the
    // new account's load().
    this.accountSwitchInFlight = true;
    try {
    // The old account's rows must not stay on screen under the new account's
    // name while the switch's account-scoped reads are still in flight (the
    // account header updates in loadAccount below, the list only in load()).
    // Clear the rows up front; load() fills in the new account's list.
    this.setArticles([]);
    // Suppress the empty state until the new account's load lands, otherwise
    // "暂无文章" flashes in the gap.
    this.listLoaded = false;
    // Account identity, feed lists and group lists are all account-scoped reads
    // with no dependency between them (remapSelectionToAccount runs after all
    // four are ready). Fetch them together instead of stacking six serial DB
    // round trips on every account switch.
    const previousFeeds: Feed[] = this.iconFeeds;
    const previousGroups: FeedGroup[] = this.allGroups;
    const accountSwitchLists: [Account | undefined, Feed[], FeedGroup[]] = await Promise.all([
      accountRepository.active(),
      rssRepository.listFeeds(),
      rssRepository.listGroups(),
    ]);
    const nextAccount: Account | undefined = accountSwitchLists[0];
    const nextFeeds: Feed[] = accountSwitchLists[1];
    const nextGroups: FeedGroup[] = accountSwitchLists[2];
    await this.loadAccount(nextAccount);
    const selection = remapSelectionToAccount(
      this.currentFeedId, this.currentGroupId,
      previousFeeds, previousGroups, nextFeeds, nextGroups
    );
    this.currentFeedId = selection.feedId;
    this.currentGroupId = selection.groupId;
    // fromSync=true bypasses the isSyncing early-return: switching accounts
    // while a startup sync is running must still show the new account's data.
    // resetPaging=true so the new account starts from a clean scroll position
    // instead of reusing the previous account's depth and suppressScrollMark.
    // The feeds/groups read above are passed through so load() does not issue
    // the same two DB queries again.
    const loadCompleted: boolean = await this.load(true, true, true, [nextFeeds, nextGroups]);
    // load() can still be discarded by a stale-sequence guard (e.g. a sync tick
    // landing mid-switch); refresh feeds and counts explicitly in that case so
    // per-source badges and the banner never stay on the previous account.
    if (!loadCompleted) {
      await this.refreshFeeds();
    }
    // The stale-sequence guard may discard the load above; either way the
    // empty state can be shown from here on (feeds are refreshed in that case).
    this.listLoaded = true;
    } finally {
      this.accountSwitchInFlight = false;
    }
  }

  /** A list-behavior setting changed. Only the sort order needs a DB re-query;
   *  icon/name/image/summary/swipe toggles are @StorageProp-bound inside the
   *  rows and repaint themselves, so reloading the whole list for them just
   *  burned a DB round trip and re-anchored the scroll. */
  onListSettingsChanged(): void {
    if (this.sortUnreadEarliest === this.lastSortUnreadEarliest) {
      return;
    }
    this.lastSortUnreadEarliest = this.sortUnreadEarliest;
    this.load();
  }

  private async loadAccount(prefetched?: Account): Promise<void> {
    const account = prefetched !== undefined ? prefetched : await accountRepository.active();
    if (account) {
      this.activeAccountId = account.id;
      // Prefer the user-entered display name; fall back to the username when
      // no name was provided.
      let name: string = account.name;
      if (name.length === 0) {
        const credentials = accountRepository.credentials(account);
        name = credentials.username;
      }
      this.accountName = name;
      this.accountTypeLabel = accountTypeShortName(account.type);
      this.accountType = account.type;
    }
  }

  async aboutToAppear(): Promise<void> {
    subscribeAppForeground(this.foregroundListener);
    this.disposed = false;
    this.currentFeedId = this.feedId;
    // Cold start from a shortcut/notification: apply the requested feed/filter
    // before the first query so the list opens directly on it.
    this.consumeListRoute(true);
    // Publish the split pane width so the outer title bar can place the
    // reader's back button at the article column's leading edge.
    AppStorage.setOrCreate<number>('splitPaneWidth', this.splitWidth);
    // First paint must not wait on the account DB read: load() only needs the
    // cached activeAccountId (settingsStore). Load account name/type in the
    // background so the header fills in without blocking the list.
    this.loadAccount();
    this.publishNavTitle();
    this.lastSortUnreadEarliest = settingsStore.get().sortUnreadEarliest;
    this.load();
  }

  onSplitWidthChanged(): void {
    AppStorage.setOrCreate<number>('splitPaneWidth', this.splitWidth);
  }

  aboutToDisappear(): void {
    unsubscribeAppForeground(this.foregroundListener);
    if (this.foregroundRefreshTimer !== -1) {
      clearTimeout(this.foregroundRefreshTimer);
      this.foregroundRefreshTimer = -1;
    }
    this.disposed = true;
    // Cancel pending deferred work so it does not keep querying the DB or hold
    // this component alive after the list has been popped.
    if (this.slideTimer !== 0) {
      clearTimeout(this.slideTimer);
      this.slideTimer = 0;
    }
    if (this.expandTimer !== 0) {
      clearTimeout(this.expandTimer);
      this.expandTimer = 0;
    }
    if (this.contextTimer !== 0) {
      clearTimeout(this.contextTimer);
      this.contextTimer = 0;
    }
    if (this.searchTimer !== 0) {
      clearTimeout(this.searchTimer);
      this.searchTimer = 0;
    }
    if (this.searchInputTimer !== 0) {
      clearTimeout(this.searchInputTimer);
      this.searchInputTimer = 0;
    }
    if (this.routeSearchTimer !== 0) {
      clearTimeout(this.routeSearchTimer);
      this.routeSearchTimer = 0;
    }
    if (this.syncRowsReloadTimer !== -1) {
      clearTimeout(this.syncRowsReloadTimer);
      this.syncRowsReloadTimer = -1;
    }
    if (this.syncReloadRetryTimer !== -1) {
      clearTimeout(this.syncReloadRetryTimer);
      this.syncReloadRetryTimer = -1;
    }
    readStatusStore.flush();
  }

  /** Mark rows above the visible range as read; committed in the background by
   *  ReadStatusStore. Called only when scrolling stops (ScrollState.Idle), so a
   *  continuous scroll does not fire it on every frame. Mirrors Android: unread
   *  tab only. */
  /** Articles that reached the viewport are no longer "unseen insertions" and
   *  may be scroll-marked normally afterwards. */
  private markVisibleArticlesSeen(start: number, end: number): void {
    if (this.unseenArticleIds.size === 0) {
      return;
    }
    const last: number = Math.min(end, this.articles.length - 1);
    for (let i: number = Math.max(0, start); i <= last; i++) {
      this.unseenArticleIds.delete(this.articles[i].id);
    }
  }

  private markScrolledArticles(start: number): void {
    if (!this.markReadOnScroll || this.currentFilter !== FILTER_UNREAD) {
      return;
    }
    // The reported viewport index predates the current array (a reload just
    // replaced it and the List has not re-reported yet): marking against it
    // would hit whatever articles NOW sit at those indexes. The next
    // onScrollIndex re-accepts the index.
    if (this.firstVisibleGen !== this.layoutGen) {
      return;
    }
    // No genuine user scroll since these rows were laid out: programmatic
    // settles (anchor re-align, snap-to-top) and the stale large
    // onScrollIndex a cancelled pre-switch fling can deliver after the
    // context-switch guard lifts must not sweep anything. With the full
    // sweep (no cursor, no MAX_SCROLL_MARK_STEP re-anchor) such a report
    // would mark EVERYTHING above the viewport; re-arming happens on the
    // first Dragging/Inertial frame, and a skipped settle self-heals on the
    // next one (the sweep re-scans everything above).
    if (!this.userScrolledSinceLayout) {
      return;
    }
    // A sync-batch reload is mid-flight: load() already replaced the rows and
    // the re-anchor has not run yet, so an Idle here would sweep the rows
    // the batch just inserted above the viewport. Defer to the reload's own
    // re-anchor; the next scroll settle marks normally.
    if (this.syncListRefreshInFlight) {
      return;
    }
    // Android-aligned sweep (FlowPage.kt): every scroll stop re-sweeps
    // EVERYTHING above the first visible row and marks the unread ones —
    // no cursor, no mark-once. A cursor made a manually-reverted row
    // (scroll-marked read, then hand-marked unread) permanently immune to
    // scroll marking once it sat above the cursor (滚出屏幕手动标未读后
    // 再滚出仍为未读). Read rows are skipped, so steady-state scrolling
    // flips exactly the newly exited rows — same work as the old cursor.
    const indices: number[] = collectScrollMarkIndices(this.articles, start);
    let markedCount: number = 0;
    for (let i: number = 0; i < indices.length; i++) {
      const article: Article = this.articles[indices[i]];
      // Inserted above the viewport by a sync that ran while the app was in the
      // background: never visible, so never "scrolled past".
      if (this.unseenArticleIds.has(article.id)) {
        continue;
      }
      // Local diff is the source of truth; the store publishes a tick that
      // re-projects rows and re-derives counts. markRead is silent so the
      // batch publishes ONE tick (notifyChanged below) -> one in-place row
      // re-render instead of one per marked row.
      // Flip the field IN PLACE: the row key is the id only, so rows read
      // state through the live array (articleById) and re-render in place
      // on the tick — replacing the element (the old withReadState) changed
      // the row key and made LazyForEach destroy/rebuild the rows still
      // rendering behind the immersive frosted bar (导航栏背景闪一下).
      article.isRead = true;
      readStatusStore.markRead(article.id, false, true, article.feedId, this.currentGroupId, true);
      markedCount++;
    }
    if (markedCount > 0) {
      readStatusStore.notifyChanged();
    }
    if (markedCount > 0) {
      Logger.info(`Marked ${markedCount} articles read on scroll`);
    }
  }

  /** Optimistic UI update: change rows first, persist in the background. */
  private setLocalRead(ids: string[], read: boolean): void {
    if (ids.length === 0) {
      return;
    }
    // Set lookup keeps this O(rows) instead of O(rows × ids) on big selections.
    const targets: Set<string> = new Set<string>(ids);
    let changed: boolean = false;
    // Flip the matching elements' fields IN PLACE (rows read state through
    // the live array — id-only row key) and wake reused nodes with rowsTick.
    // Rebuilding the array and calling setArticles() fired onDataReloaded,
    // i.e. one tap re-keyed/re-anchored the whole list.
    for (let i: number = 0; i < this.articles.length; i++) {
      const article: Article = this.articles[i];
      if (!targets.has(article.id) || article.isRead === read) {
        continue;
      }
      article.isRead = read;
      changed = true;
    }
    if (changed) {
      bumpTick('rowsTick');
    }
  }

  private setLocalStarred(id: string, starred: boolean): void {
    let changed: boolean = false;
    for (let i: number = 0; i < this.articles.length; i++) {
      const article: Article = this.articles[i];
      if (article.id !== id || article.isStarred === starred) {
        continue;
      }
      article.isStarred = starred;
      changed = true;
    }
    if (changed) {
      bumpTick('rowsTick');
    }
  }

  private async load(
    resetPaging: boolean = true, fromSync: boolean = false, snapToTop: boolean = true,
    prefetchedLists?: [Feed[], FeedGroup[]], rowsOnly: boolean = false,
    skipCounts: boolean = false
  ): Promise<boolean> {
    if (this.disposed) {
      return false;
    }
    // During a sync the DB is being written batch by batch. An externally
    // triggered load would read an intermediate state and reset paging/scroll
    // markers, so ignore it. The sync's own refreshes pass fromSync=true.
    if (this.isSyncing && !fromSync) {
      // A slide was prepared for this load; cancel it so the list is not stuck
      // offscreen.
      if (this.slideAnimating) {
        this.slideAnimating = false;
        this.prevArticles = [];
        this.curOffset = 0;
        this.prevOffset = 0;
        this.slideClipping = false;
      }
      return false;
    }
    // Account-scoped reads start together: the no-account guard used to block
    // the feed/group reads behind its own serial query. The catches narrow
    // only the no-account rejection (「没有可用账号」) to [] so real DB errors
    // still reject load(); on the empty-account path the narrowed promises
    // resolve to [] and are simply discarded. Callers that already read the
    // lists (account switch) pass them in instead of re-querying.
    // rowsOnly (sync-batch reloads) skips feeds/groups: a sync never renames a
    // feed or changes its group, and listFeeds/listGroups are the two most
    // expensive queries (whole-table aggregate + per-group correlated
    // subquery). Drawer badges are refreshed on the throttled feedDataTick.
    const feedsPromise: Promise<Feed[]> = rowsOnly
      ? Promise.resolve<Feed[]>([])
      : (prefetchedLists !== undefined
        ? Promise.resolve(prefetchedLists[0])
        : rssRepository.listFeeds().catch((error: Error): Feed[] => {
          if (hasErrorCode(error, ERROR_CODE_NO_ACCOUNT)) {
            return [];
          }
          throw error;
        }));
    const groupsPromise: Promise<FeedGroup[]> = rowsOnly
      ? Promise.resolve<FeedGroup[]>([])
      : (prefetchedLists !== undefined
        ? Promise.resolve(prefetchedLists[1])
        : rssRepository.listGroups().catch((error: Error): FeedGroup[] => {
          if (hasErrorCode(error, ERROR_CODE_NO_ACCOUNT)) {
            return [];
          }
          throw error;
        }));
    // 首装不再自动创建账号：没有账号时直接呈现空列表，避免 activeAccount()
    // 抛出「没有可用账号」，此时引导页正在让用户添加远程账号。用已缓存的
    // activeAccountId 判空（ensureDefault 之后即权威），省掉每次 load 的一次
    // listAccounts() 查询。
    if (settingsStore.get().activeAccountId.length === 0) {
      // The feed/group reads started above may still be in flight; settle them
      // before returning so an early exit never leaves an unhandled rejection
      // (they normally resolve to [] via the narrowed catches above, but a
      // real DB error must not escape after this branch stops awaiting them).
      try {
        await Promise.all([feedsPromise, groupsPromise]);
      } catch (error) {
        // With no account the empty list below is correct regardless of what
        // these account-scoped reads returned, so any rejection is swallowed.
      }
      this.setArticles([]);
      this.unreadCount = 0;
      this.starredCount = 0;
      this.allCount = 0;
      this.globalUnread = 0;
      this.globalStarred = 0;
      this.globalAll = 0;
      this.listLoaded = true;
      return true;
    }
    // Discard results from an older load: selecting a feed then tapping a filter
    // tab can start two overlapping loads whose DB queries resolve out of order.
    // Reset to the first page only on a genuine context switch (filter/feed/search).
    // A sync-completed refresh passes false to preserve how deep the user scrolled.
    const seq: number = this.paging.beginLoad(
      this.firstPageSize(), this.computeOrderKey(), resetPaging
    );
    if (resetPaging) {
      this.beginContextSwitch();
    }
    // Feeds and groups are independent account-scoped reads; fetch them in one
    // round so the first paint is not delayed by two serial DB queries. A
    // rows-only reload keeps the drawer sources from the previous full load.
    if (!rowsOnly) {
      const lists: [Feed[], FeedGroup[]] = await Promise.all([feedsPromise, groupsPromise]);
      const allFeeds: Feed[] = lists[0];
      const allGroups: FeedGroup[] = lists[1];
      if (this.paging.isStale(seq, this.paging.getPageSeq(), this.paging.getOrderKey())) return false;
      // Update the drawer sources even when the lists were prefetched (account
      // switch): applyFeedFilter() alone keeps the PREVIOUS account's iconFeeds/
      // allGroups, leaving the drawer's feed/group list empty under the new
      // account (only the banner count showed).
      this.iconFeeds = allFeeds;
      this.rebuildIconMap();
      if (seq !== this.paging.getLoadSeq()) return false;
      this.allGroups = allGroups;
      this.applyFeedFilter();
      FeedIcon.prefetch(this.getUIContext().getHostContext() as common.Context, this.feeds);
    }
    const articles: Article[] = await rssRepository.listArticles(
      this.currentFeedId, this.currentFilter, this.paging.getDisplayLimit(),
      this.currentGroupId, this.sortAscending(), this.searchText, true
    );
    if (seq !== this.paging.getLoadSeq()) return false;
    // Re-project local diffs onto DB rows so locally-changed read/star state
    // survives a reload (the DB commit is still pending in the store).
    readStatusStore.applyTo(articles);
    if (resetPaging) {
      this.unseenArticleIds.clear();
    } else if (this.articles.length > 0) {
      const previousIds: Set<string> = new Set<string>();
      for (const previous of this.articles) {
        previousIds.add(previous.id);
      }
      for (const article of articles) {
        if (!previousIds.has(article.id)) {
          this.unseenArticleIds.add(article.id);
        }
      }
    }
    this.setArticles(articles);
    this.paging.updateHasMore(articles.length, this.paging.getDisplayLimit());
    this.finishSlide();
    if (resetPaging) {
      this.finishContextSwitch(snapToTop);
    }
    // Expand the window after every load (including sync-batch reloads):
    // expandToFullPage is append-only and stale-guarded, so it grows the list
    // toward FULL_PAGE_SIZE as batches commit (20 -> 120 -> 220 ...) and still
    // reaches the full page after the sync ends. Gating on !isSyncing left the
    // list stuck at firstPageSize when the final reload ran with isSyncing
    // still true, and behaved differently for background syncs.
    this.scheduleExpand(seq);
    if (seq !== this.paging.getLoadSeq()) return false;
    // Derive counts from DB + local diff (refreshCounts does both queries).
    // Foreground/onShown callers already refreshed them explicitly and pass
    // skipCounts so one resume runs the aggregate queries only once.
    if (!skipCounts) {
      await this.refreshCounts();
      if (seq !== this.paging.getLoadSeq()) return false;
    }
    fullContentPrefetcher.ensureWindow(
      this.articles, this.firstVisibleIndex, this.visibleCount
    );
    this.listLoaded = true;
    return true;
  }

  /** Filter-tab switch: only the article list changes. Skip the feed/group/count
   *  queries and the icon prefetch, which are unaffected by the filter. */
  private async reloadForFilterSwitch(): Promise<void> {
    const seq: number = this.paging.beginLoad(this.firstPageSize(), this.computeOrderKey(), true);
    this.beginContextSwitch();
    // The drawer banner count is published PER FILTER (drawerTotalCount()).
    // Republish immediately from the cached baselines + local deltas (no DB):
    // skipping this — as this fast path originally did — left the drawer
    // banner showing the previous filter's count after a filter switch until
    // the next mark/sync event happened to re-derive it.
    this.applyCountsDelta();
    // Re-derive BOTH feeds and groups from the cached unfiltered lists. Leaving
    // groups stale here is what shows empty groups when switching to starred.
    this.applyFeedFilter();
    const articles: Article[] = await rssRepository.listArticles(
      this.currentFeedId, this.currentFilter, this.paging.getDisplayLimit(),
      this.currentGroupId, this.sortAscending(), this.searchText, true
    );
    if (seq !== this.paging.getLoadSeq()) return;
    readStatusStore.applyTo(articles);
    this.unseenArticleIds.clear();
    this.setArticles(articles);
    this.paging.updateHasMore(articles.length, this.paging.getDisplayLimit());
    this.finishSlide();
    this.finishContextSwitch();
    fullContentPrefetcher.ensureWindow(this.articles, this.firstVisibleIndex, this.visibleCount);
    this.scheduleExpand(seq);
  }

  /** Load the remaining (up to FULL_PAGE_SIZE) lightweight rows after the first
   *  batch has painted and the slide finished. Keeps the tab switch snappy.
   *  During a sync (syncActive) do NOT defer: a pending timer from the first
   *  batch would be cleared by every commit (< 220ms apart) and starve the
   *  fill-in, leaving the list stuck at firstPageSize until sync end. Run
   *  expandToFullPage directly (append-only, stale-guarded). */
  private scheduleExpand(seq: number): void {
    if (this.paging.getDisplayLimit() >= FULL_PAGE_SIZE) {
      return;
    }
    if (this.syncActive) {
      this.expandToFullPage(seq);
      return;
    }
    if (this.expandTimer !== 0) {
      clearTimeout(this.expandTimer);
      this.expandTimer = 0;
    }
    this.expandTimer = setTimeout(() => {
      this.expandTimer = 0;
      this.expandToFullPage(seq);
    }, SLIDE_DURATION + 20);
  }

  /** Append rows from the DB up to `targetLimit`, keeping existing rows so the
   *  list identity and scroll position stay intact. Rows are deduplicated by id
   *  instead of assuming `articles` is a strict prefix of the query result —
   *  under the unread/starred filters, marking a row read/starred removes it from
   *  the query while the optimistic (grayed-out) row stays in the list, so the
   *  two prefixes diverge. Returns true if any genuinely new row was appended. */
  private async fetchAppend(targetLimit: number, seq: number, pageSeq: number): Promise<boolean> {
    // Capture the ordering at request time. If a sort/feed/filter switch lands
    // while the DB query is in flight, orderKey changes and these rows are stale.
    const orderKey: string = this.paging.getOrderKey();
    const pageSize: number = targetLimit - this.paging.getDisplayLimit();
    const last: Article | undefined = this.articles[this.articles.length - 1];
    if (pageSize <= 0 || last === undefined) {
      return false;
    }
    // Keyset paging: fetch only the next slice after the current last row.
    const rows: Article[] = await rssRepository.listArticles(
      this.currentFeedId, this.currentFilter, pageSize,
      this.currentGroupId, this.sortAscending(), this.searchText, true,
      { publishedAt: last.publishedAt, id: last.id }
    );
    if (this.paging.isStale(seq, pageSeq, orderKey)) {
      return false;
    }
    const merged: AppendResult = this.paging.mergeAppend(this.articles, rows);
    const addedCount: number = merged.articles.length - this.articles.length;
    if (addedCount > 0) {
      // mergeAppend keeps every existing row and appends the deduped tail, so
      // push the new rows into the SAME array (dataSource holds it by
      // reference) and notify per-index onDataAdd. A full replace() here fired
      // onDataReloaded mid-scroll and made the list blink whenever loadMore or
      // an expand chunk landed during a fling.
      for (let i: number = this.articles.length; i < merged.articles.length; i++) {
        this.articles.push(merged.articles[i]);
      }
      this.articleIdCache = undefined;
      this.articleMap = undefined;
      this.dataSource.notifyAppended(addedCount);
    }
    // addedCount === 0: mergeAppend returned this.articles unchanged — no
    // reload needed (the cursor simply did not advance).
    this.paging.setDisplayLimit(merged.articles.length);
    // If every row was a duplicate the cursor did not advance; stop paging
    // instead of re-issuing the same keyset query forever. Otherwise a short
    // slice means the data source is exhausted.
    this.paging.updateHasMore(merged.appended ? rows.length : 0, pageSize);
    return merged.appended;
  }

  private async expandToFullPage(seq: number): Promise<void> {
    if (seq !== this.paging.getLoadSeq() || this.paging.getDisplayLimit() >= FULL_PAGE_SIZE
      || this.paging.isLoadingMore()) {
      return;
    }
    const pageSeq: number = this.paging.getPageSeq();
    while (this.paging.getDisplayLimit() < FULL_PAGE_SIZE && this.paging.getHasMore()) {
      if (this.disposed || this.paging.isPageStale(seq, pageSeq) || this.paging.isLoadingMore()) {
        return;
      }
      const target: number = this.paging.nextExpandTarget(FULL_PAGE_SIZE, EXPAND_CHUNK);
      const appended: boolean = await this.fetchAppend(target, seq, pageSeq);
      if (!appended) {
        // No genuinely new rows: either data is exhausted (hasMore now false) or
        // a concurrent load invalidated this page. Stop expanding in both cases.
        break;
      }
      // Yield to the render loop so each chunk paints in its own frame.
      await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 16); });
    }
    fullContentPrefetcher.ensureWindow(this.articles, this.firstVisibleIndex, this.visibleCount);
  }

  /** Load the next page when scrolling reaches the end. Appends to keep the
   *  current scroll position and already-read markings intact. */
  private async loadMore(): Promise<void> {
    if (this.paging.isLoadingMore()) {
      return;
    }
    // While a sync is committing batches the DB holds an intermediate state;
    // loading another page now could mix partial rows into the list. Triggered
    // automatically by scrolling, so ignore silently (no toast) to avoid spam.
    if (this.isSyncing || this.syncActive || !this.paging.getHasMore()
      || this.paging.getDisplayLimit() >= MAX_LOADED_ARTICLES) {
      return;
    }
    const seq: number = this.paging.getLoadSeq();
    const pageSeq: number = this.paging.beginLoadMore();
    if (pageSeq < 0) {
      return;
    }
    try {
      const nextLimit: number = this.paging.getDisplayLimit() + LOAD_MORE_STEP;
      await this.fetchAppend(nextLimit, seq, pageSeq);
    } catch (error) {
      Logger.error(`Load more failed: ${(error as Error).message}`);
    } finally {
      this.paging.endLoadMore();
    }
  }

  /** Root page: external list route delivered by AppRouter (after the root
   *  page drained a deep link / shortcut / notification). */
  private onListRouteTick(): void {
    if (!this.isRoot) {
      return;
    }
    this.consumeListRoute(false);
  }

  /** Apply a pending list-scoped route. `initial` comes from aboutToAppear
   *  (before the first load, so no reload is needed); otherwise the list is
   *  already showing and is reloaded for the new scope/filter. */
  private consumeListRoute(initial: boolean): void {
    if (!this.isRoot) {
      return;
    }
    const target: RouteTarget | undefined = AppRouter.takeListRoute();
    if (target === undefined) {
      return;
    }
    if (target.kind === ROUTE_KIND_SEARCH) {
      if (initial) {
        this.scheduleRouteSearch();
      } else if (!this.showSearch) {
        this.toggleSearch();
      }
      return;
    }
    if (target.kind === ROUTE_KIND_FEED && target.id.length > 0) {
      this.dismissInnerReader();
      if (this.searchInputTimer !== 0) {
        clearTimeout(this.searchInputTimer);
        this.searchInputTimer = 0;
      }
      const key: string = `f:${target.id}`;
      const changed: boolean = key !== this.currentSelectionKey() || this.currentFeedId !== target.id;
      this.currentFeedId = target.id;
      this.currentGroupId = '';
      this.closeDrawer();
      if (!initial) {
        if (changed) {
          this.prepareSlide(this.drawerSlideDirection(key));
        }
        this.load(true, this.isSyncing);
      }
      return;
    }
    if (target.kind === ROUTE_KIND_FILTER && target.id.length > 0) {
      this.dismissInnerReader();
      this.currentFeedId = '';
      this.currentGroupId = '';
      this.closeDrawer();
      const order: string[] = [FILTER_UNREAD, FILTER_STARRED, FILTER_ALL];
      const newIndex: number = order.indexOf(target.id);
      if (newIndex >= 0) {
        this.selectedFilterIndex = newIndex;
      }
      const changed: boolean = this.currentFilter !== target.id;
      this.currentFilter = target.id;
      if (!initial && changed) {
        this.reloadForFilterSwitch();
      }
    }
  }

  /** Cold-start search route: open the search bar once the first list layout
   *  settled (showing it before the list exists would auto-hide it again). */
  private scheduleRouteSearch(): void {
    if (this.routeSearchTimer !== 0) {
      clearTimeout(this.routeSearchTimer);
    }
    this.routeSearchTimer = setTimeout(() => {
      this.routeSearchTimer = 0;
      if (!this.disposed && !this.showSearch) {
        this.toggleSearch();
      }
    }, 450);
  }

  /** 2in1 / external keyboard shortcuts on the article list (capture phase so
   *  they work regardless of which child has focus). Returns true when the
   *  key was consumed. */
  private onListKeyEvent(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    const shift: boolean = event.getModifierKeyState !== undefined
      && event.getModifierKeyState(['Shift']);
    // Split view with the embedded reader open: forward every reader shortcut
    // to the reader; the list itself ignores keys while reading.
    if (this.innerReadingOpen) {
      const command: string = readerCommandForKey(event.keyCode, shift);
      if (command.length > 0) {
        postReaderCommand(command);
        return true;
      }
      return false;
    }
    // Do not hijack typing in the search field.
    if (this.showSearch && event.keyCode !== KeyCode.KEYCODE_ESCAPE) {
      return false;
    }
    if (event.keyCode === KeyCode.KEYCODE_R) {
      this.sync();
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_SLASH) {
      this.toggleSearch();
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_SPACE || event.keyCode === KeyCode.KEYCODE_PAGE_DOWN
      || event.keyCode === KeyCode.KEYCODE_PAGE_UP) {
      const step: number = Math.max(240, Math.round(this.fullWindowHeight() * 0.8));
      let down: boolean = true;
      if (event.keyCode === KeyCode.KEYCODE_SPACE) {
        down = !shift;
      } else if (event.keyCode === KeyCode.KEYCODE_PAGE_UP) {
        down = false;
      }
      try {
        this.scroller().scrollBy(0, down ? step : -step);
      } catch (error) {
        Logger.warn(`List keyboard scroll failed: ${(error as Error).message}`);
      }
      return true;
    }
    if (event.keyCode === KeyCode.KEYCODE_ESCAPE) {
      if (this.showArticleMenu) {
        this.setArticleMenuVisible(false);
        return true;
      }
      if (this.showMarkReadMenu) {
        this.setMarkReadMenuVisible(false);
        return true;
      }
      if (this.showFeedDrawer) {
        this.closeDrawer();
        return true;
      }
      if (this.showSearch) {
        this.toggleSearch();
        return true;
      }
      if (this.showSubscribe) {
        this.closeSubscribeDialog();
        return true;
      }
      if (this.editFeed !== undefined) {
        this.closeEditFeed();
        return true;
      }
    }
    return false;
  }

  /** Root page: the HDS system title bar (configured in Index) hosts the
   *  drawer/search/mark-read actions; Index bumps these ticks on tap. */
  private onHdsDrawerTick(): void {
    if (!this.isRoot) {
      return;
    }
    if (this.isWideLayout()) {
      this.toggleSplitPane();
      return;
    }
    // Toggle: the title bar stays put above the open drawer, so the
    // button must close it too, not just re-open.
    this.getUIContext().animateTo({ duration: 240, curve: Curve.EaseInOut }, () => {
      this.showFeedDrawer = !this.showFeedDrawer;
    });
  }

  /** Open/close the pinned split pane with the article column sliding to the
   *  matching edge (same 240ms EaseInOut as the overlay drawer). */
  private toggleSplitPane(): void {
    if (this.splitHidden) {
      this.getUIContext().animateTo({ duration: 240, curve: Curve.EaseInOut }, () => {
        this.splitHidden = false;
      });
      return;
    }
    this.closeSplitPane();
  }

  private closeSplitPane(): void {
    if (this.splitHidden) {
      return;
    }
    // Collapsing while reading moves the article full width instead of
    // hiding the embedded reader with the column (no split restore on resize).
    this.promoteInnerReaderToRoot(false);
    this.getUIContext().animateTo({ duration: 240, curve: Curve.EaseInOut }, () => {
      this.splitHidden = true;
    });
  }

  private onHdsSearchTick(): void {
    if (this.isRoot) {
      this.toggleSearch();
    }
  }

  private onHdsMarkReadTick(): void {
    if (this.isRoot) {
      this.setMarkReadMenuVisible(true);
    }
  }

  private onHdsScrollTopTick(): void {
    if (this.isRoot) {
      this.scrollToTop();
    }
  }

  /** Mirror the computed title into AppStorage for the HDS root title bar. */
  private publishNavTitle(): void {
    if (!this.isRoot) {
      return;
    }
    const title: string = this.titleText();
    if (AppStorage.get<string>('navMainTitle') !== title) {
      AppStorage.setOrCreate<string>('navMainTitle', title);
    }
  }

  private isBusyRefreshing(): boolean {
    // `syncActive` is global (any account); the empty state/overlay must only
    // claim "刷新中…" when the account being SHOWN is the one syncing, or an
    // empty account would spin forever while another one syncs in background.
    const activeId: string = settingsStore.get().activeAccountId;
    const syncingThisAccount: boolean = this.syncActiveTick >= 0 && isAccountSyncing(activeId);
    return this.isRefreshing || this.isSyncing || syncingThisAccount;
  }

  private emptyStateTitle(): string {
    if (this.iconFeeds.length === 0) {
      return t('list_empty_no_feeds');
    }
    if (this.currentFilter === FILTER_STARRED) {
      return t('list_empty_starred');
    }
    if (this.currentFilter === FILTER_UNREAD) {
      return t('list_empty_unread');
    }
    return t('list_empty_articles');
  }

  private emptyStateHint(): string {
    return this.iconFeeds.length === 0 ? t('list_empty_add_hint') : '';
  }

  private titleText(): string {
    let base: string = this.feedTitle.length > 0 ? this.feedTitle : t('list_title_all');
    // On the global page the base title follows the selected filter.
    if (this.feedId.length === 0) {
      if (this.currentFilter === FILTER_STARRED) {
        base = t('list_title_starred');
      } else if (this.currentFilter === FILTER_ALL) {
        base = t('list_title_all');
      } else {
        base = t('list_title_unread');
      }
    }
    if (this.currentFilter === FILTER_STARRED) {
      return `${base} (${this.starredCount})`;
    }
    if (this.currentFilter === FILTER_ALL) {
      return `${base} (${this.allCount})`;
    }
    return `${base} (${this.unreadCount})`;
  }

  private filterColor(value: string): string {
    return this.currentFilter === value ? this.primaryColor() : this.secondaryColor();
  }

  private async sync(): Promise<void> {
    // Ignore duplicate pull while a sync is still committing batches; stop its
    // spinner and notify instead of silently returning.
    if (this.isSyncing) {
      this.isRefreshing = false;
      ToastUtil.show(this.getUIContext(), t('sync_in_progress'));
      return;
    }
    this.isSyncing = true;
    this.isRefreshing = true;
    try {
      const result = await rssRepository.syncAll();
      // onSyncFinished performs the final reload. The toast belongs here so it
      // reflects the real result instead of the first-batch UI-ready signal.
      // Claim the authoritative tick: @StorageProp may lag a frame behind the
      // AppStorage write that triggered the watcher, so reading the component
      // field here could claim the previous tick and double-toast.
      this.lastSyncToastTick = AppStorage.get<number>('syncFinishedTick') ?? 0;
      if (result.failed === 0) {
        ToastUtil.show(this.getUIContext(), t('sync_done'));
      } else {
        ToastUtil.show(this.getUIContext(), t('sync_done_failed', result.failed));
      }
    } catch (error) {
      // Claim the final tick here too, otherwise the watcher can show a second
      // failure toast after this one when its deferred callback runs.
      this.lastSyncToastTick = AppStorage.get<number>('syncFinishedTick') ?? 0;
      ToastUtil.show(this.getUIContext(), t('sync_failed_detail', (error as Error).message));
    } finally {
      this.isSyncing = false;
      this.isRefreshing = false;
    }
  }

  /** Visible-list id snapshot for prev/next, cached per load (the same ids are
   *  rebuilt as a fresh array on every row tap otherwise). */
  private articleIdsSnapshot(): string[] {
    if (this.articleIdCache === undefined) {
      this.articleIdCache = this.articles.map((item: Article): string => item.id);
    }
    return this.articleIdCache;
  }

  /** Live-element lookup by id for row rendering and row interactions. The
   *  row key is the id only (RowIdentity), so a reused row node's captured
   *  data is frozen at node-build time; every read of mutable state (read /
   *  star / icon) must go through the live array instead. In-place mutations
   *  keep the map valid; replaces and appends invalidate it. */
  private articleById(id: string): Article | undefined {
    if (this.articleMap === undefined) {
      const map: Map<string, Article> = new Map<string, Article>();
      for (const article of this.articles) {
        map.set(article.id, article);
      }
      this.articleMap = map;
    }
    return this.articleMap.get(id);
  }

  private open(article: Article): void {
    // A long press that opens the menu can still be followed by a click event.
    if (this.showArticleMenu) {
      return;
    }
    // Carry the visible list scope so prev/next in the reader stay inside it
    // (e.g. the "全部" tab spans every feed, not just this article's feed).
    const scope: ArticleScope = {
      feedId: this.currentFeedId,
      groupId: this.currentGroupId,
      filter: this.currentFilter,
      searchText: this.searchText,
    };
    const listIds: string[] = this.articleIdsSnapshot();
    if (this.splitVisible()) {
      // Split view: show the reader inside the article column only, leaving
      // the subscription pane on the left untouched.
      this.innerArticleId = article.id;
      this.innerScope = scope;
      this.innerListIds = listIds;
      this.innerReadingOpen = true;
      AppStorage.setOrCreate<boolean>('splitReaderActive', true);
      return;
    }
    openArticle(article.id, scope, listIds);
  }

  /** Mark unread articles as read. `days <= 0` means all; otherwise only
   *  articles older than N days (Android MarkAsReadBar 1/3/7/All). */
  private doMarkRead(days: number): void {
    const before: number = days > 0 ? Date.now() - days * 24 * 60 * 60 * 1000 : 0;
    const ids: string[] = [];
    for (const article of this.articles) {
      if (article.isRead) {
        continue;
      }
      if (days <= 0 || article.publishedAt < before) {
        ids.push(article.id);
      }
    }
    if (ids.length === 0) {
      ToastUtil.show(this.getUIContext(), t('list_no_matching_articles'));
      return;
    }
    // Local diff drives rows and counts; the bulk service call persists to DB
    // and server in the background. On failure, drop the local diff and re-read.
    this.setLocalRead(ids, true);
    const targetIds: Set<string> = new Set<string>(ids);
    let marked: number = 0;
    for (const article of this.articles) {
      if (targetIds.has(article.id)) {
        // Display-only diff; markAllRead persists via its own service call, so
        // do not schedule a duplicate flush (avoids double-push race).
        readStatusStore.markReadLocal(article.id, false, true, article.feedId, this.currentGroupId, true);
        marked++;
      }
    }
    if (marked > 0) {
      readStatusStore.notifyChanged();
    }
    const task: Promise<void> = days <= 0
      ? rssRepository.markAllRead(this.currentFeedId, this.currentGroupId)
      : rssRepository.markAllReadBefore(this.currentFeedId, this.currentGroupId, before);
    task.then(async () => {
      // Commit succeeded: clear the local diffs that are now persisted, then
      // re-derive counts. The store's publish tick drives the rest.
      for (const id of ids) {
        readStatusStore.clearReadConfirmed(id);
      }
      // markAllRead wrote the DB directly. Reload rows from the DB too: the
      // optimistic diff above only covered loaded rows, so without this the
      // rest of the list keeps showing the old unread state.
      await this.load(false, true, false);
      this.refreshFeeds();
    }).catch((error: Error) => {
      for (const id of ids) {
        readStatusStore.clearReadConfirmed(id);
      }
      this.setLocalRead(ids, false);
      this.refreshFeeds();
      Logger.error(`Mark read failed: ${error.message}`);
    });
  }

  /** Optimistically toggle read state for one row (shared by swipe + menu). */
  private toggleRead(article: Article): void {
    // Capture the baseline BEFORE setLocalRead: it flips the field IN PLACE,
    // so reading article.isRead afterwards yields the NEW value and the store
    // would see target === baseline, drop the diff and never persist/push
    // (the swipe-toggle regression: UI flips, DB and server never hear).
    const wasRead: boolean = article.isRead;
    const read: boolean = !wasRead;
    // Immediate local row update for instant UI; markRead publishes a tick that
    // re-derives counts and re-projects all rows (no explicit refreshCounts).
    this.setLocalRead([article.id], read);
    readStatusStore.markRead(article.id, !read, !wasRead, article.feedId, this.currentGroupId);
  }

  /** Optimistically toggle starred state for one row (shared by swipe + menu). */
  private toggleStar(article: Article): void {
    // Same baseline rule as toggleRead: setLocalStarred flips isStarred in
    // place, so the previous value must be captured first.
    const wasStarred: boolean = article.isStarred;
    const starred: boolean = !wasStarred;
    this.setLocalStarred(article.id, starred);
    readStatusStore.markStarred(article.id, starred, wasStarred, article.feedId);
  }

  /** Mark-as-read time-window options (Android MarkAsReadBar): the newest N
   *  days of the current scope, or everything when 0. */
  private markReadMenuItems(): CenterMenuItem[] {
    const items: CenterMenuItem[] = [];
    for (const days of [1, 3, 7, 0]) {
      items.push(new CenterMenuItem(
        days === 0 ? t('filter_all') : t('mark_read_within_days', days),
        undefined, undefined, () => this.doMarkRead(days),
      ));
    }
    return items;
  }

  /** Rows of the article long-press menu. Icon colors follow the long-standing
   *  convention: star tinted when it means "collect", neutral otherwise. */
  private articleMenuItems(): CenterMenuItem[] {
    const items: CenterMenuItem[] = [];
    items.push(new CenterMenuItem(
      this.menuArticleRead ? t('article_mark_unread') : t('article_mark_read'),
      this.menuArticleRead ? $r('app.media.ic_filter_unread') : $r('app.media.ic_mark_read'),
      this.primaryColor(), () => this.menuToggleRead(),
    ));
    items.push(new CenterMenuItem(
      this.menuArticleStarred ? t('article_unstar') : t('article_star'),
      this.menuArticleStarred ? $r('app.media.ic_star_outline') : $r('app.media.ic_filter_star'),
      this.primaryColor(),
      () => this.menuToggleStarred(),
    ));
    items.push(new CenterMenuItem(
      t('article_share'), $r('app.media.ic_share'), this.primaryColor(), () => this.menuShare(),
    ));
    items.push(new CenterMenuItem(
      t('article_mark_above_read'), $r('app.media.ic_arrow_up'), this.primaryColor(), () => this.menuMarkByDate(true),
    ));
    items.push(new CenterMenuItem(
      t('article_mark_below_read'), $r('app.media.ic_arrow_down'), this.primaryColor(), () => this.menuMarkByDate(false),
    ));
    return items;
  }

  /** The action configured in Settings for one swipe direction. Resolved live
   *  so every open row / pending gesture follows the current setting instead
   *  of an action captured when the row was first built. */
  private configuredSwipeAction(isStart: boolean): number {
    return isStart ? this.swipeStartAction : this.swipeEndAction;
  }

  /** Slight haptic tick when a swipe crosses into the auto-trigger zone, so the
   *  user feels the threshold before releasing. Uses the system soft preset
   *  (same feel as system swipe interactions) and silently does nothing if the
   *  device lacks haptics or the effect. */
  private swipeTriggerFeedback(): void {
    try {
      const effectId: string = vibrator.HapticFeedback.EFFECT_SOFT;
      if (!vibrator.isSupportEffectSync(effectId)) {
        return;
      }
      vibrator.startVibration(
        { type: 'preset', effectId: effectId },
        { usage: 'touch' }
      ).catch(() => {
        // Feedback is optional; never let it interrupt the swipe.
      });
    } catch (error) {
      // Unsupported device/effect: keep the gesture silent.
    }
  }

  /** Run the swipe action for a row and retract its action area. Shared by the
   *  action button tap and the long-swipe auto trigger (onAction). */
  private performSwipeAction(articleId: string, isStart: boolean): void {
    const action: number = this.configuredSwipeAction(isStart);
    const live: Article | undefined = this.articleById(articleId);
    if (live === undefined) {
      return;
    }
    if (action === SWIPE_TOGGLE_READ) {
      this.toggleRead(live);
    } else if (action === SWIPE_TOGGLE_STARRED) {
      this.toggleStar(live);
    } else {
      return;
    }
    // A swipe-triggered toggle must also retract the open action area:
    // otherwise the row stays swiped while its icon flips to the opposite
    // action, and the next tap hits the wrong intent.
    this.scroller().closeAllSwipeActions();
  }

  /** Icon-only action button shown by a swipe. A fixed-size container with a
   *  centred icon avoids the icon being squeezed by padding (ArkUI width/height
   *  includes padding), which otherwise shows only a small gray circle.
   *  Takes the article ID, not the element: a reused node's swipe closure can
   *  hold an element object from before a reload (same id, new object), so the
   *  state must be resolved live at render/tap time. The direction is likewise
   *  resolved from the live setting, never baked into the row. */
  @Builder
  swipeActionButton(articleId: string, isStart: boolean): void {
    if (this.configuredSwipeAction(isStart) === SWIPE_TOGGLE_READ
      || this.configuredSwipeAction(isStart) === SWIPE_TOGGLE_STARRED) {
      Row() {
        // Icons show the ACTION (what a tap will do), consistent with the
        // long-press menu and the reader menu: a filled star means "collect",
        // an outline star means "uncollect"; a check means "mark read", a ring
        // means "mark unread".
        Image(this.swipeActionIcon(articleId, this.configuredSwipeAction(isStart)))
          .width(22)
          .height(22)
          // Android uses a soft tertiaryContainer background with a tertiary
          // (accent) icon, not a solid accent circle with a white icon.
          .fillColor(this.configuredSwipeAction(isStart) === SWIPE_TOGGLE_STARRED
            ? this.starColor() : this.primaryColor())
      }
      .width(52)
      .height(52)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .margin({ left: 8, right: 8 })
      .backgroundColor(themeSelectedBgColor(this.themeIndex, this.darkMode))
      .borderRadius(26)
      .accessibilityText(this.swipeActionLabel(articleId, isStart))
      .onClick(() => this.performSwipeAction(articleId, isStart))
    }
  }

  /** Spoken label for a swipe action button (the icon alone has no text). */
  private swipeActionLabel(articleId: string, isStart: boolean): string {
    const action: number = this.configuredSwipeAction(isStart);
    const live: Article | undefined = this.articleById(articleId);
    if (action === SWIPE_TOGGLE_STARRED) {
      return live !== undefined && live.isStarred ? t('article_unstar') : t('article_star_short');
    }
    if (action === SWIPE_TOGGLE_READ) {
      return live !== undefined && live.isRead ? t('article_mark_unread') : t('article_mark_read');
    }
    return t('article_swipe_quick');
  }

  /** Icon for a swipe action button, resolved from the live list state. */
  private swipeActionIcon(articleId: string, action: number): Resource {
    const live: Article | undefined = this.articleById(articleId);
    // The id is gone from the live list only on a stale node about to be
    // recycled; any icon keeps the button measureable until then.
    const isRead: boolean = live !== undefined ? live.isRead : false;
    const isStarred: boolean = live !== undefined ? live.isStarred : false;
    // Icons show the ACTION (what a tap will do): a check means "mark read",
    // a ring "mark unread"; an outline star "collect", a filled one "uncollect".
    if (action === SWIPE_TOGGLE_READ) {
      return isRead ? $r('app.media.ic_filter_unread') : $r('app.media.ic_mark_read');
    }
    return isStarred ? $r('app.media.ic_star_outline') : $r('app.media.ic_filter_star');
  }

  @Builder
  articleItem(article: Article): void {
    // Reuses the same row layout as the Settings > Article List preview.
    ArticleRowView({
      article: article,
      // Rows read read/star state and icons through these live lookups: the
      // row key is the id only (RowIdentity), so a reused node's @Prop copy
      // never re-syncs and must not be the source of mutable display state.
      liveArticleFor: (id: string): Article | undefined => this.articleById(id),
      iconSrcFor: (feedId: string): string => this.iconForFeed(feedId),
      onLongPress: () => {
        this.openArticleMenu(article);
      },
      onSecondaryClick: () => {
        // 2in1 right-click opens the same article menu as long-press.
        this.openArticleMenu(article);
      },
    })
  }

  /** Open the long-press / right-click article menu for a row. */
  private openArticleMenu(article: Article): void {
    // Resolve the live element: the captured `article` is the live array
    // element while the row is fresh, but a reused node can still hold an
    // element object from before a reload (same id, new object).
    const live: Article | undefined = this.articleById(article.id);
    this.menuArticleId = article.id;
    this.menuArticleRead = live !== undefined ? live.isRead : article.isRead;
    this.menuArticleStarred = live !== undefined ? live.isStarred : article.isStarred;
    this.setArticleMenuVisible(true);
  }

  /** Android ArticleListReaderViewModel.markAsReadFromListByDate. The actual
   *  selection lives in model/MarkDirection.ets (pure, unit-tested): positional
   *  on the loaded snapshot, ties included — Android's strict date comparison
   *  skips rows whose publishedAt equals the pressed row, which left the row
   *  directly below immune to "标记以下为已读". */
  private menuMarkByDate(above: boolean): void {
    const ids: string[] = selectMarkDirectionIds(this.articles, this.menuArticleId, above);
    if (ids.length === 0) {
      return;
    }
    // Local diff drives the immediate gray-out and count; the service persists
    // in the background via the store's own batch path (no double push here).
    this.setLocalRead(ids, true);
    const targetIds: Set<string> = new Set<string>(ids);
    let marked: number = 0;
    for (const article of this.articles) {
      if (targetIds.has(article.id)) {
        readStatusStore.markRead(article.id, false, true, article.feedId, this.currentGroupId, true);
        marked++;
      }
    }
    if (marked > 0) {
      readStatusStore.notifyChanged();
    }
    // One tick for the whole batch; the watcher re-derives rows and counts.
    // This path uses the store's background flush, so failures retry.
  }

  private menuToggleRead(): void {
    const id: string = this.menuArticleId;
    const read: boolean = !this.menuArticleRead;
    const article: Article | undefined = this.articles.find((a: Article): boolean => a.id === id);
    const dbUnread: boolean = article !== undefined ? !article.isRead : !read;
    this.setLocalRead([id], read);
    this.menuArticleRead = read;
    readStatusStore.markRead(id, !read, dbUnread, article?.feedId ?? '', this.currentGroupId);
  }

  private menuToggleStarred(): void {
    const id: string = this.menuArticleId;
    const starred: boolean = !this.menuArticleStarred;
    const article: Article | undefined = this.articles.find((a: Article): boolean => a.id === id);
    this.setLocalStarred(id, starred);
    this.menuArticleStarred = starred;
    readStatusStore.markStarred(id, starred, !starred, article?.feedId ?? '');
  }

  /** Share the long-pressed article via the system share sheet (Android menu item). */
  private async menuShare(): Promise<void> {
    const article: Article | undefined = await rssRepository.getArticleMeta(this.menuArticleId);
    const link: string = article?.link ?? '';
    if (link.length === 0) {
      ToastUtil.show(this.getUIContext(), t('article_no_link'));
      return;
    }
    try {
      const title: string = article?.title ?? '';
      const shareData: systemShare.SharedData = new systemShare.SharedData({
        utd: utd.UniformDataType.HYPERLINK,
        content: link,
        title: title,
        description: title,
      });
      const controller: systemShare.ShareController = new systemShare.ShareController(shareData);
      const context: common.UIAbilityContext =
        this.getUIContext().getHostContext() as common.UIAbilityContext;
      await controller.show(context, {
        selectionMode: systemShare.SelectionMode.SINGLE,
        previewMode: systemShare.SharePreviewMode.DETAIL,
      });
    } catch (error) {
      ToastUtil.show(this.getUIContext(), t('article_share_failed', (error as Error).message));
    }
  }

  private setArticleMenuVisible(visible: boolean): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.showArticleMenu = visible;
    });
  }

  private setMarkReadMenuVisible(visible: boolean): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.showMarkReadMenu = visible;
    });
  }

  /** Full-screen modal content for the two centered menus (mutually
   *  exclusive in practice: the scrim covers every control that could open
   *  the other menu). Rendered in the app-top layer via bindContentCover —
   *  see the bind on the outer Stack — so the scrim dims the HDS bars too. */
  @Builder
  menuCover(): void {
    if (this.showArticleMenu) {
      CenterMenuView({
        items: this.articleMenuItems(),
        alignStart: true,
        compactWidth: true,
        dialogWidth: '80%',
        onDismiss: () => { this.setArticleMenuVisible(false); },
      })
        // A custom component has no implicit size; without 100%x100% the
        // internal percentage sizes collapse to a content-sized wrapper.
        .width('100%')
        .height('100%')
    } else if (this.showMarkReadMenu) {
      CenterMenuView({
        title: t('article_mark_read'),
        items: this.markReadMenuItems(),
        onDismiss: () => { this.setMarkReadMenuVisible(false); },
      })
        .width('100%')
        .height('100%')
    }
  }

  @Builder
  searchBar(): void {
    TextInput({ placeholder: t('list_search_placeholder'), text: this.searchText })
      .id('searchInput')
      .onAppear(() => {
        this.getUIContext().getFocusController().requestFocus('searchInput');
      })
      .width('100%')
      .height(38)
      .fontSize(this.fs(14))
      .fontFamily(this.appFont())
      .backgroundColor(this.surfaceColor())
      .fontColor(this.textColor())
      .placeholderColor(this.secondaryColor())
      .caretColor(this.primaryColor())
      .onChange((value: string) => {
        this.searchText = value;
        // Debounce: each keystroke otherwise triggers a full reload with an
        // expensive content LIKE scan. The debounced reload only re-queries
        // rows: feeds, groups and counts do not depend on searchText.
        if (this.searchInputTimer !== 0) {
          clearTimeout(this.searchInputTimer);
        }
        this.searchInputTimer = setTimeout((): void => {
          this.searchInputTimer = 0;
          this.reloadForSearch();
        }, 300);
      })
  }

  /** Debounced search: only the article query depends on searchText, so skip
   *  the feed/group re-reads and the count refresh of a full load() and just
   *  re-query rows, snapping to top with the same scroll-mark guard as a
   *  filter switch. */
  private async reloadForSearch(): Promise<void> {
    const seq: number = this.paging.beginLoad(this.firstPageSize(), this.computeOrderKey(), true);
    this.beginContextSwitch();
    const articles: Article[] = await rssRepository.listArticles(
      this.currentFeedId, this.currentFilter, this.paging.getDisplayLimit(),
      this.currentGroupId, this.sortAscending(), this.searchText, true
    );
    if (seq !== this.paging.getLoadSeq()) return;
    readStatusStore.applyTo(articles);
    this.unseenArticleIds.clear();
    this.setArticles(articles);
    this.paging.updateHasMore(articles.length, this.paging.getDisplayLimit());
    this.finishSlide();
    this.finishContextSwitch();
    fullContentPrefetcher.ensureWindow(this.articles, this.firstVisibleIndex, this.visibleCount);
    this.scheduleExpand(seq);
  }

  private rebuildIconMap(): void {
    this.iconSrcMap.clear();
    for (const feed of this.iconFeeds) {
      this.iconSrcMap.set(feed.id, FeedIcon.src(feed.iconUrl));
    }
  }

  private iconForFeed(feedId: string): string {
    const src: string | undefined = this.iconSrcMap.get(feedId);
    return src === undefined ? '' : src;
  }

  private feedsInGroup(groupId: string): Feed[] {
    return this.feeds.filter((feed: Feed) => feed.groupId === groupId);
  }

  private ungroupedFeeds(): Feed[] {
    const ids: string[] = this.groups.map((group: FeedGroup) => group.id);
    return this.feeds.filter((feed: Feed) => ids.indexOf(feed.groupId) < 0);
  }

  /** Selection keys in the exact order shown in the drawer: top banner first,
   *  then each group followed by its feeds, then ungrouped feeds. */
  private drawerOrder(): string[] {
    const order: string[] = ['__global__'];
    for (const group of this.groups) {
      order.push(`g:${group.id}`);
      for (const feed of this.feedsInGroup(group.id)) {
        order.push(`f:${feed.id}`);
      }
    }
    for (const feed of this.ungroupedFeeds()) {
      order.push(`f:${feed.id}`);
    }
    return order;
  }

  private currentSelectionKey(): string {
    if (this.currentGroupId.length > 0) {
      return `g:${this.currentGroupId}`;
    }
    if (this.currentFeedId.length > 0) {
      return `f:${this.currentFeedId}`;
    }
    return '__global__';
  }

  /** Below the current selection -> up (1); above or the top banner -> down (-1). */
  private drawerSlideDirection(key: string): number {
    const order: string[] = this.drawerOrder();
    const from: number = order.indexOf(this.currentSelectionKey());
    const to: number = order.indexOf(key);
    return to > from ? 1 : -1;
  }

  /** Total article count for the active filter (shown on the drawer "全部" row). */
  private drawerTotalCount(): number {
    if (this.currentFilter === FILTER_STARRED) return this.globalStarred;
    if (this.currentFilter === FILTER_ALL) return this.globalAll;
    return this.globalUnread;
  }

  /** Drawer callbacks. The drawer panel (FeedListView) reports the selection;
   *  this view keeps the slide animation and scope switching. */
  private onDrawerSelectGlobal(): void {
    this.dismissInnerReader();
    const key: string = '__global__';
    if (key !== this.currentSelectionKey()) {
      this.prepareSlide(this.drawerSlideDirection(key));
    }
    this.currentFeedId = '';
    this.currentGroupId = '';
    this.closeDrawer();
    this.load(true, this.isSyncing);
  }

  private onDrawerSelectFeed(feedId: string): void {
    this.dismissInnerReader();
    const key: string = `f:${feedId}`;
    if (key !== this.currentSelectionKey()) {
      this.prepareSlide(this.drawerSlideDirection(key));
    }
    // Cancel a pending debounced search so it cannot re-load the old scope.
    if (this.searchInputTimer !== 0) {
      clearTimeout(this.searchInputTimer);
      this.searchInputTimer = 0;
    }
    this.currentFeedId = feedId;
    this.currentGroupId = '';
    this.closeDrawer();
    // fromSync=true during a running sync bypasses load()'s early-return, so a
    // user-driven scope switch is never silently dropped.
    this.load(true, this.isSyncing);
  }

  private onDrawerSelectGroup(groupId: string): void {
    this.dismissInnerReader();
    const key: string = `g:${groupId}`;
    if (key !== this.currentSelectionKey()) {
      this.prepareSlide(this.drawerSlideDirection(key));
    }
    if (this.searchInputTimer !== 0) {
      clearTimeout(this.searchInputTimer);
      this.searchInputTimer = 0;
    }
    this.currentFeedId = '';
    this.currentGroupId = groupId;
    this.closeDrawer();
    this.load(true, this.isSyncing);
  }

  private closeDrawer(): void {
    this.getUIContext().animateTo({ duration: 240, curve: Curve.EaseInOut }, () => {
      this.showFeedDrawer = false;
    });
  }

  private onDrawerDeletedFeed(): void {
    this.refreshFeeds();
    this.load(true, this.isSyncing);
  }

  private openEditFeed(feed: Feed): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.editFeed = feed;
    });
  }

  private closeEditFeed(): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.editFeed = undefined;
    });
  }

  /** Rename/move saved: reload rows + feeds/groups/badges so both the drawer
   *  and the article rows (feed name when showFeedName) reflect the change
   *  immediately. resetPaging=false keeps the user's scroll depth. */
  private onFeedEdited(): void {
    this.closeEditFeed();
    this.load(false, this.isSyncing, false);
  }

  /** Unsubscribed from the edit dialog: same reload path as a drawer delete. */
  private onFeedUnsubscribed(): void {
    this.closeEditFeed();
    this.onDrawerDeletedFeed();
  }

  private openSubscribeDialog(): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.showSubscribe = true;
    });
  }

  private closeSubscribeDialog(): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.showSubscribe = false;
    });
  }

  /** Subscribed from the add dialog: reload feeds, groups, badges and the
   *  article list so the new feed shows up in the drawer immediately. */
  private onFeedSubscribed(): void {
    this.closeSubscribeDialog();
    this.onDrawerDeletedFeed();
  }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
  }

  /** Force the row list to rebuild when an article font size changes. */
  onFontSizeChanged(): void {
    if (this.articles.length > 0) {
      this.dataSource.replace(this.articles);
    }
  }

  /** Tap the title bar to smoothly scroll the article list back to the top.
    *  Index 0 is always the first article: the top spacer lives only in the
    *  outgoing snapshot list, not in the current list. */
  private scrollToTop(): void {
    try {
      this.scroller().scrollToIndex(0, true, ScrollAlign.START);
    } catch (error) {
      // List may not have laid out yet (e.g. tapped before the first paint).
    }
  }

  /** Begin a genuine context switch (filter/feed/group/search): freeze scroll
   *  marking immediately so the stale List offset can't mark off-screen rows. */
  private beginContextSwitch(): void {
    this.contextSeq++;
    this.suppressScrollMark = true;
    this.awaitingTopConfirm = true;
    // The pre-switch scroll (including any cancelled fling) does not count
    // as scrolling against the incoming rows.
    this.userScrolledSinceLayout = false;
  }

  /** Settle a replaced list and release the marking guard. When snapToTop is
   *  true (filter/feed/group/search switches) scroll to index 0; when false
   *  (page re-shown after reading) keep the current offset. Either way the
   *  guard stays until layout settles, so a stale offset can't mark rows. */
  private finishContextSwitch(snapToTop: boolean = true): void {
    const seq: number = this.contextSeq;
    if (snapToTop) {
      this.firstVisibleIndex = 0;
      try {
        this.scroller().scrollToIndex(0, false, ScrollAlign.START);
      } catch (error) {
        // List may not have laid out yet.
      }
    } else {
      // Keeping position (page re-shown): no top confirmation is coming.
      this.awaitingTopConfirm = false;
    }
    // Safety net only. Normal release happens when onScrollIndex reports 0.
    if (this.contextTimer !== 0) {
      clearTimeout(this.contextTimer);
    }
    this.contextTimer = setTimeout(() => {
      this.contextTimer = 0;
      if (seq !== this.contextSeq) return;
      if (snapToTop) {
        // Re-snap in case the first one ran before the new rows were measured.
        try {
          this.scroller().scrollToIndex(0, false, ScrollAlign.START);
        } catch (error) {
          // ignore
        }
        // Force-release even if no onScrollIndex fired (e.g. empty list):
        // also accept the generation so the generation guard does not keep
        // scroll marking blocked forever (an accepted index of 0 sweeps
        // nothing, and the next genuine onScrollIndex re-accepts anyway).
        this.firstVisibleIndex = 0;
        this.firstVisibleGen = this.layoutGen;
      }
      this.awaitingTopConfirm = false;
      this.suppressScrollMark = false;
    }, 150);
  }

  /** Search button, mirroring Android FlowPage.kt: when scrolled down, animate
    *  the list to the top first and only then reveal the search bar. Showing it
    *  while scrolled makes the list reflow and emit onScrollIndex(start > 0),
    *  whose auto-hide would make the bar flash and vanish. */
  /** Collapse/expand the bar with a short height animation so the list shifts
   *  smoothly instead of jumping by the bar height. */
  private setSearchVisible(visible: boolean): void {
    this.getUIContext().animateTo({ duration: 180, curve: Curve.EaseOut }, () => {
      this.showSearch = visible;
    });
  }

  private toggleSearch(): void {
    if (this.showSearch) {
      this.pendingShowSearch = false;
      this.setSearchVisible(false);
      return;
    }
    if (this.firstVisibleIndex > 0) {
      this.pendingShowSearch = true;
      this.scrollToTop();
      // Safety net: if the smooth scroll never reports index 0 (e.g. before
      // first layout), snap to the top instantly before revealing the bar so
      // the reflow can't re-trigger the auto-hide. Also covers an empty list.
      if (this.searchTimer !== 0) {
        clearTimeout(this.searchTimer);
      }
      this.searchTimer = setTimeout(() => {
        this.searchTimer = 0;
        if (this.pendingShowSearch) {
          this.pendingShowSearch = false;
          try {
            this.scroller().scrollToIndex(0, false, ScrollAlign.START);
          } catch (error) {
            // List may not be laid out yet; revealing the bar is still useful.
          }
          this.setSearchVisible(true);
        }
      }, 800);
    } else {
      this.setSearchVisible(true);
    }
  }

  /** Pushed-page header hosted by the destination's title bar, so the icon
   *  buttons get the system 沉浸光感 material (content-area material is not
   *  rendered by the platform). */
  @Builder
  navTitleContent(): void {
    HeaderTitleRow({
      leadingIcon: $r('app.media.ic_back'),
      headerTitle: this.titleText(),
      padTop: 14,
      padBottom: 4,
      onLeadingClick: (): void => { goBack(); },
      onSearchClick: (): void => { this.toggleSearch(); },
      onMarkReadClick: (): void => { this.setMarkReadMenuVisible(true); },
      onRowClick: (): void => { this.scrollToTop(); },
    })
  }

  /** 10vp strip below the title row: grows the system 56vp slot to the same
   *  66vp as the root article list bar, so bar heights match across pages. */
  @Builder
  navTitleBottomSpacer(): void {
    Column()
      .width('100%')
      .height(10)
      // The bottom strip sits outside the title bar's background plate; paint
      // it with the page background or a white 10vp block sweeps in with the
      // destination transition.
      .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
  }

  build() {
    HdsNavDestination() {
      Stack() {
      Column() {
        // Pushed pages render their header in HdsNavDestination.titleBar
        // (see navTitleContent) so the system 沉浸光感 material applies to
        // its buttons; the root page keeps the HDS bar from Index.

        // Fixed wrapper outside the conditional node: collapsing the bar
        // animates its height to 0 instead of removing a sibling above the
        // list in one frame (which reflowed mid-scroll and made the screen
        // jump / appear to scroll extra).
        Column() {
          if (this.showSearch) {
            Column() {
              this.searchBar()
            }
            .width('100%')
            .padding({ left: 16, right: 16, bottom: 10 })
          }
        }
        .width('100%')
        .height(this.showSearch ? 48 : 0)
        .clip(true)

        // The pull gesture translates the Refresh CHILD, so the "刷新中…" label
        // lives in this wrapper (a sibling of Refresh) instead of inside it:
        // otherwise pulling the list dragged the text down with the content.
        Stack() {
        Refresh({ refreshing: $$this.isRefreshing }) {
          Stack() {
            // Previous snapshot slides out; non-interactive during the transition.
            // Keep this wrapper + List in the tree at all times (hide the List
            // with Visibility when idle) — conditionally inserting it shifts the
            // current list from child 0 to child 1 and ArkUI's component reuse
            // then mixes up which translate binding belongs to which list.
            Stack() {
              List() {
                if (this.prevTopSpacer > 0) {
                  ListItem() {
                    Row().width('100%').height(this.prevTopSpacer)
                  }
                }
                ForEach(this.prevArticles, (article: Article) => {
                  ListItem() {
                    this.articleItem(article)
                  }
                }, (article: Article) => `${article.id}`)
              }
              .visibility(this.prevArticles.length > 0 ? Visibility.Visible : Visibility.None)
              .width('100%')
              .height('100%')
              .translate({ y: this.prevOffset })
              .clip(false)
              .divider({ strokeWidth: 1, color: themeDividerColor(this.themeIndex, this.darkMode) })
            }
            .width('100%')
            .height('100%')
            // Clip ONLY the outgoing snapshot to the content region. The live
            // list must stay unclipped so rows scrolled out of its viewport
            // keep rendering behind the frosted HDS bar + status bar (沉浸式);
            // but the snapshot's rows used to linger behind the see-through
            // bar at the end of an upward exit — the 导航栏动画残留 seen on
            // 新下进旧上出 (downward exits pass behind the opaque bottom chrome,
            // which is why only that direction showed it). Clipped here, the
            // old rows exit at the bar's bottom edge instead.
            .clip(true)
            .hitTestBehavior(HitTestMode.None)

            // Current list slides in from the opposite edge.
            Stack() {
              List({ scroller: this.scroller() }) {
              LazyForEach(this.dataSource, (article: Article) => {
                ListItem() {
                  this.articleItem(article)
                }
                .onClick(() => this.open(article))
                .swipeAction({
                  start: this.swipeStartAction === SWIPE_NONE ? undefined : {
                    builder: () => { this.swipeActionButton(article.id, true); },
                    onAction: () => { this.performSwipeAction(article.id, true); },
                    onEnterActionArea: () => { this.swipeTriggerFeedback(); },
                  },
                  end: this.swipeEndAction === SWIPE_NONE ? undefined : {
                    builder: () => { this.swipeActionButton(article.id, false); },
                    onAction: () => { this.performSwipeAction(article.id, false); },
                    onEnterActionArea: () => { this.swipeTriggerFeedback(); },
                  },
                })
              // Id-only identity (RowIdentity): read/star/icon display state
              // lives outside the key and re-renders rows IN PLACE through
              // live lookups + in-row ticks, so a mark never rebuilds a node.
              // (A state-bearing key made LazyForEach destroy/rebuild the rows
              // still rendering behind the immersive frosted bar — the 导航栏
              // background flash on scroll mark / finger release.)
              }, (article: Article) => articleRowKey(article))

              if (this.articles.length === 0 && this.listLoaded && !this.isBusyRefreshing()) {
                // Empty state lives inside the List (not only as an overlay) so
                // the page is never blank after a failed sync, and the list
                // stays draggable for pull-to-refresh retries.
                ListItem() {
                  Column({ space: 8 }) {
                    Text(this.emptyStateTitle())
                      .fontFamily(this.appFont())
                      .fontSize(this.fs(15))
                      .fontColor(this.secondaryColor())
                    if (this.emptyStateHint().length > 0) {
                      Text(this.emptyStateHint())
                        .fontFamily(this.appFont())
                        .fontSize(this.fs(13))
                        .fontColor(this.secondaryColor())
                    }
                  }
                  .width('100%')
                  .height(this.listViewportHeight > 0 ? this.listViewportHeight : 320)
                  .justifyContent(FlexAlign.Center)
                  .alignItems(HorizontalAlign.Center)
                  // The list starts below the title bar; lift by half of that
                  // top inset so the hint centres on the window (same rule as
                  // the "刷新中…" label).
                  .offset({ y: -this.embeddedReaderTopInset() / 2 })
                }
              }

              if (this.isRoot) {
                // Trailing spacer: the floating HdsTabs capsule sits ~64vp above
                // the bottom, so keep enough room for the last row to scroll fully
                // above it instead of being covered.
                ListItem() {
                  Row().width('100%').height(144)
                }
              }
            }
            .width('100%')
            .height('100%')
            .translate({ y: this.curOffset })
            .cachedCount(8, true)
            .clip(false)
            // No divider when the list is empty: the empty-state item and the
            // trailing spacer would otherwise draw a stray line mid-page.
            .divider({ strokeWidth: this.articles.length === 0 ? 0 : 1, color: themeDividerColor(this.themeIndex, this.darkMode) })
            .onReachEnd(() => { this.loadMore(); })
            .onAreaChange((oldValue: Area, newValue: Area) => {
              const h: number = newValue.height as number;
              if (h > 0 && Math.abs(h - this.listViewportHeight) > 0.5) {
                this.listViewportHeight = h;
              }
            })
            .onScrollIndex((start: number, end: number) => {
              // A context switch swaps the rows but the List briefly keeps the
              // OLD scroll offset. A stale large `start` against the new rows
              // would mark off-screen articles as read, so gate everything on
              // the snap-to-top confirmation.
              if (this.suppressScrollMark) {
                if (this.awaitingTopConfirm) {
                  if (start === 0) {
                    // Snap confirmed: the visible list is genuinely at the top.
                    this.firstVisibleIndex = 0;
                    this.visibleCount = end >= start ? end - start + 1 : 0;
                    this.firstVisibleGen = this.layoutGen;
                    this.awaitingTopConfirm = false;
                    this.suppressScrollMark = false;
                  }
                  // start > 0 here is a stale offset from before the switch —
                  // ignore it entirely (no mark, no search toggle).
                } else {
                  // Page re-shown while keeping position: track it, but still
                  // suppress marking until the safety net releases the guard.
                  this.firstVisibleIndex = start;
                  this.visibleCount = end >= start ? end - start + 1 : 0;
                  this.firstVisibleGen = this.layoutGen;
                }
                return;
              }

              // Only after the stale-viewport guard: a context switch reports
              // indices against the OLD array and must not clear unseen marks.
              this.markVisibleArticlesSeen(start, end);
              this.firstVisibleIndex = start;
              this.visibleCount = end >= start ? end - start + 1 : 0;
              this.firstVisibleGen = this.layoutGen;
              // Deferred reveal from toggleSearch: the list is now at the top,
              // so inserting the search bar cannot trigger the auto-hide below.
              if (start === 0 && this.pendingShowSearch) {
                this.pendingShowSearch = false;
                this.setSearchVisible(true);
              }
              // NO full-content prefetch here: during a fling through hundreds
              // of rows this fired an origin-page fetch + parse per few rows,
              // all on the UI thread's shared heap — the "shared heap oom"
              // crash while scrolling a 400-article list. Android has no scroll
              // prefetch at all (its ReaderWorker runs in the background with
              // Semaphore(2)); we prefetch when scrolling settles (onDidScroll
              // Idle below) and on list load/expand.
              // Scroll marking runs only on Idle (see onScroll below), not every frame.
            })
            // Scroll-settle hook: the scroll marking and full-content prefetch
            // below run once on Idle instead of on every scroll frame.
            .onDidScroll((offset: number, scrollState: ScrollState) => {
              this.scrollOffset = offset;
              this.scrollState = scrollState;
              if (scrollState !== ScrollState.Idle) {
                // Genuine user scrolling against the current layout: arm the
                // sweep (see userScrolledSinceLayout).
                this.userScrolledSinceLayout = true;
              }
              if (scrollState === ScrollState.Idle) {
                // Auto-hide only once scrolling settles: changing the list's
                // available height during an active drag reflows it mid-gesture
                // (the screen jittered and appeared to scroll extra). The
                // animated collapse then shifts content smoothly.
                if (this.firstVisibleIndex > 0 && this.showSearch && !this.pendingShowSearch) {
                  this.setSearchVisible(false);
                }
                // Mark everything scrolled past in one pass when scrolling
                // stops (single readStatusTick -> one LazyForEach reload).
                // The generation guard keeps a stale jump (from a replaced
                // list) from being mistaken for genuine scrolling.
                this.markScrolledArticles(this.firstVisibleIndex);
                // Scrolling settled: now fill the full-content window for the
                // rows the user is likely to tap next.
                fullContentPrefetcher.ensureWindow(this.articles, this.firstVisibleIndex, this.visibleCount);
                // A sync reload deferred during the drag/fling can run now.
                if (this.syncReloadRetryTimer !== -1) {
                  clearTimeout(this.syncReloadRetryTimer);
                  this.syncReloadRetryTimer = -1;
                  this.reloadSyncList();
                }
              }
            })
            }
            .width('100%')
            .height('100%')
            // Clip the LIVE list only while a slide runs (slideClipping): the
            // incoming list then enters at the content-region edges, matching
            // the clipped outgoing snapshot (统一进出动画). Off at rest so rows
            // scrolled out of the viewport keep rendering behind the frosted
            // bar + status bar (沉浸式).
            .clip(this.slideClipping)
          }
          .width('100%')
          .height('100%')
          .clip(false)
        }
        .width('100%')
        .height('100%')
        // Keep the immersive rows visible beyond the viewport (see the live
        // list's clip(false)); the wrapper must not clip the Refresh content.
        .clip(false)
        .onRefreshing(() => this.sync())

          // Empty list + an in-flight sync: there is no row area to pull, so
          // surface the refresh state instead of a blank page (first install
          // / first launch after adding an account). Centered on the WINDOW,
          // not on the content area: the content starts below the status/title
          // bars, which made the label look too low; the offset removes half of
          // that top band.
          if (this.articles.length === 0 && this.prevArticles.length === 0
            && this.isBusyRefreshing()) {
            Text(t('list_refreshing'))
              .fontFamily(this.appFont())
              .fontSize(this.fs(15))
              .fontColor(this.secondaryColor())
              .hitTestBehavior(HitTestMode.None)
            .offset({ y: -this.embeddedReaderTopInset() / 2 })
          }
        }
        .width('100%')
        .layoutWeight(1)
        .clip(false)

      }
      // In wide split mode the article column must FIT the space right of the
      // pane (Android two-pane), not keep full width and overflow the screen:
      // full width + translate would clip every row and push the floating
      // filter capsule out of the column.
      .width(this.splitVisible() ? this.windowWidthVp - this.splitWidth : '100%')
      .height('100%')
      .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
      .clip(false)
      // Side-by-side drawer: opening pushes the whole article page right by
      // the drawer width. The translate animates inside the same animateTo
      // that flips showFeedDrawer, so page and panel move as one unit.
      .translate({ x: this.pageOffsetX() })
      // Measure the article column's top (status bar + HDS title bar). Its
      // globalPosition is already in vp, so the split reader can be pinned to
      // the real window top (the immersive title bar then blurs the reader
      // content behind it). The filter capsule must NOT be measured here: it
      // floats near the bottom.
      .onAreaChange((oldValue: Area, newValue: Area) => {
        const top: number = newValue.globalPosition.y as number;
        if (top > 0 && top < 200 && Math.abs(top - this.contentTopVp) > 0.5) {
          this.contentTopVp = top;
        }
      })

      if (this.splitVisible() && this.innerReadingOpen) {
        // The reader is anchored to the window top and sized to the full
        // window, so its own background covers the title-bar and
        // home-indicator bands (no overlay needed).
        Stack() {
          ReadingView({
            articleId: this.innerArticleId,
            scope: this.innerScope,
            listIds: this.innerListIds,
            embedded: true,
            embeddedTopInset: this.embeddedReaderTopInset(),
            onBack: (): void => { this.closeInnerReader(); },
            onArticleChanged: (articleId: string): void => { this.innerArticleId = articleId; },
          })
            .width('100%')
            .height('100%')
        }
        .width(this.splitColumnWidth())
        .height(this.fullWindowHeight())
        .position({ x: this.splitWidth, y: -this.embeddedReaderTopInset() })
        .clip(false)
        .transition(
          TransitionEffect.translate({ x: '100%' })
            .animation({ duration: 260, curve: Curve.EaseOut })
        )
        .zIndex(20)
      }


      if (this.splitVisible()) {
        // Wide/landscape split: the subscription list (same FeedListView as
        // the drawer) pinned on the left; the article column is translated
        // right by splitWidth via pageOffsetX. Selecting a feed keeps the
        // pane open; its close button collapses the pane (the title-bar
        // drawer button toggles it back).
        FeedListView({
          feeds: this.feeds,
          groups: this.groups,
          currentFilter: this.currentFilter,
          accountName: this.accountName,
          accountTypeLabel: this.accountTypeLabel,
          accountType: this.accountType,
          bannerLabel: this.currentFilter === FILTER_STARRED ? t('filter_starred')
            : (this.currentFilter === FILTER_ALL ? t('filter_all') : t('filter_unread')),
          selectedFeedId: this.currentFeedId,
          selectedGroupId: this.currentGroupId,
          onSelectFeed: (feedId: string) => this.onDrawerSelectFeed(feedId),
          onSelectGroup: (groupId: string) => this.onDrawerSelectGroup(groupId),
          onSelectGlobal: () => this.onDrawerSelectGlobal(),
          onClose: () => { this.closeSplitPane(); },
          onEditFeed: (feed: Feed) => this.openEditFeed(feed),
          onAddFeed: () => this.openSubscribeDialog(),
        })
          .width(this.splitWidth)
          .height('100%')
          // The root Stack centers its children by default (the floating
          // filter capsule relies on it), so the pane must pin itself to
          // the left edge explicitly, like the divider does.
          .position({ x: 0, y: 0 })
          .transition(
            TransitionEffect.translate({ x: '-100%' })
              .animation({ duration: 240, curve: Curve.EaseInOut })
          )

        // Draggable divider: resizes the left pane (clamped to a usable
        // range and at most 60% of the window width).
        Column() {
          Column()
            .width(1)
            .height('100%')
            .backgroundColor(themeDividerColor(this.themeIndex, this.darkMode))
        }
        .width(16)
        .height('100%')
        .justifyContent(FlexAlign.Center)
        .alignItems(HorizontalAlign.Center)
        .position({ x: this.splitWidth - 8, y: 0 })
        .transition(TransitionEffect.OPACITY.animation({ duration: 240, curve: Curve.EaseInOut }))
        .gesture(
          PanGesture({ direction: PanDirection.Horizontal })
            .onActionStart((): void => { this.splitDragStart = this.splitWidth; })
            .onActionUpdate((event: PanGestureEvent): void => {
              const maxWidth: number = Math.min(SPLIT_MAX_WIDTH, Math.max(SPLIT_MIN_WIDTH, this.windowWidthVp * 0.6));
              const next: number = this.splitDragStart + event.offsetX;
              this.splitWidth = Math.max(SPLIT_MIN_WIDTH, Math.min(maxWidth, next));
            })
        )
      }

      if (this.isRoot) {
        FilterBarView({
          onFilterChange: (filter: string) => {
            // Switching the bottom filter keeps the current feed/group scope,
            // matching Android's changeFilter(filterState.copy(filter = it)).
            if (this.currentFilter === filter) {
              return;
            }
            this.dismissInnerReader();
            const order: string[] = [FILTER_UNREAD, FILTER_STARRED, FILTER_ALL];
            const newIndex: number = order.indexOf(filter);
            const direction: number = newIndex > this.selectedFilterIndex ? 1 : -1;
            this.selectedFilterIndex = newIndex;
            this.currentFilter = filter;
            this.prepareSlide(direction);
            this.reloadForFilterSwitch();
          },
        })
          // Keep the floating capsule inside the article column in split mode
          // (same width rule as the column itself); portrait keeps full width.
          .width(this.splitVisible() ? this.windowWidthVp - this.splitWidth : '100%')
          // Transparent must sit on THIS node — the Stack's direct child and
          // therefore the TOPMOST node of the bottom band. Hit-test blocking
          // happens at the topmost overlapping node (ts-appendix-enums): the
          // custom-component wrapper defaults to HitTestMode.Default, which
          // blocks the list sibling across the whole 144vp band — clicks on
          // rows near the capsule were dead even though HdsTabs itself is
          // Transparent (its setting cannot unblock past the wrapper).
          // With the wrapper Transparent the band's empty area falls through
          // to the rows; capsule taps still win the gesture arena over the
          // row behind (topmost chain claims the tap, faqs-arkui-component-1).
          .hitTestBehavior(HitTestMode.Transparent)
          // The floating filter capsule belongs to the pushed article page.
      .translate({ x: this.pageOffsetX() })
      }

      // Dim layer over the pushed article page (Android modal-drawer scrim).
      // It rides the same DRAWER_WIDTH translate as the page and its opacity
      // flips inside the same animateTo, so the page darkens as it is pushed
      // and clears as it returns. A rendered full-screen node joins touch
      // dispatch by default (HitTestMode.Default blocks lower siblings even
      // with no event handlers), which made every button on the page dead.
      // HitTestMode.None keeps the layer purely visual: taps fall through to
      // the article page, and when the drawer is open the catcher above
      // (zIndex 30) still consumes them first.
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor('#000000')
        .opacity(this.showFeedDrawer ? 0.32 : 0)
        .translate({ x: this.showFeedDrawer ? this.drawerWidth() : '0%' })
        .hitTestBehavior(HitTestMode.None)

      if (this.showFeedDrawer) {
        Stack() {
          // Transparent catcher: the drawer no longer dims the page (the
          // article page is pushed right, see the translate on the main
          // Column), so this layer closes the drawer on any outside tap and
          // blocks interaction with the pushed page while the drawer is open.
          Column()
            .width('100%')
            .height('100%')
            // Fade with the panel so the catcher keeps blocking taps to the
            // pushed page during the whole 240ms close animation.
            .transition(TransitionEffect.OPACITY.animation({ duration: 240, curve: Curve.EaseInOut }))
            .onClick(() => { this.closeDrawer(); })

          FeedListView({
            feeds: this.feeds,
            groups: this.groups,
            currentFilter: this.currentFilter,
            accountName: this.accountName,
            accountTypeLabel: this.accountTypeLabel,
            accountType: this.accountType,
            bannerLabel: this.currentFilter === FILTER_STARRED ? t('filter_starred')
              : (this.currentFilter === FILTER_ALL ? t('filter_all') : t('filter_unread')),
            selectedFeedId: this.currentFeedId,
            selectedGroupId: this.currentGroupId,
            onSelectFeed: (feedId: string) => this.onDrawerSelectFeed(feedId),
            onSelectGroup: (groupId: string) => this.onDrawerSelectGroup(groupId),
            onSelectGlobal: () => this.onDrawerSelectGlobal(),
            onClose: () => this.closeDrawer(),
            onEditFeed: (feed: Feed) => this.openEditFeed(feed),
            onAddFeed: () => this.openSubscribeDialog(),
          })
          .width(this.drawerWidth())
          .height('100%')
          // '-100%' (the panel's own width, i.e. the same distance the page
          // travels) keeps the panel's right edge flush with the page's left
          // edge through the whole animation on every screen width. The old
          // fixed -240 left a mismatch strip that flashed the bare page
          // background (white) during open/close.
          .transition(TransitionEffect.translate({ x: '-100%' })
            .animation({ duration: 240, curve: Curve.EaseInOut }))

        }
        .width('100%')
        .height('100%')
        .alignContent(Alignment.Start)
        .zIndex(30)
      }

      if (this.editFeed !== undefined) {
        FeedEditDialog({
          feed: this.editFeed!,
          groups: this.allGroups,
          onSaved: () => this.onFeedEdited(),
          onDeleted: () => this.onFeedUnsubscribed(),
          onClose: () => this.closeEditFeed(),
        })
          // A custom component has no implicit size; without 100%x100% the
          // internal percentage sizes collapse to a content-sized wrapper.
          .width('100%')
          .height('100%')
          .zIndex(50)
      }

      if (this.showSubscribe) {
        FeedSubscribeDialog({
          groups: this.allGroups,
          onSubscribed: () => this.onFeedSubscribed(),
          onClose: () => this.closeSubscribeDialog(),
        })
          // A custom component has no implicit size; without 100%x100% the
          // internal percentage sizes collapse to a content-sized wrapper.
          .width('100%')
          .height('100%')
          .zIndex(50)
      }
      }
      .width('100%')
      .height('100%')
      // Paint the page root so any region the pushed page vacates during the
      // drawer animation shows the theme background instead of the bare
      // window background (white in light mode).
      .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
      // BottomStart (not Bottom): the narrowed split-mode article column and
      // filter capsule must lay out from the LEFT edge plus their translate —
      // horizontal Center would re-shift them by half the pane width.
      .alignContent(Alignment.BottomStart)
      // Immersive: the page background (and the list bleeding behind the
      // frosted title bar) extends under the transparent status bar; the
      // bar's own topInset padding keeps its buttons below the icons.
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
      .clip(false)
      // Keyboard shortcuts (2in1 / external keyboard): capture phase on the
      // page root so they work wherever focus currently sits in the list.
      .focusable(true)
      .defaultFocus(this.isRoot)
      .onKeyEventDispatch((event: KeyEvent): boolean => this.onListKeyEvent(event))
      // The two centered menus live in the app-top modal layer, NOT in this
      // Stack: in-page overlays render BELOW the HDS title bar / floating
      // filter bar, whose frosted material + gradient mask painted whitish
      // bands over the scrim in the status- and nav-bar strips. The full
      // modal spans the whole physical screen (enableSafeArea defaults to
      // false) at the app-top interaction layer, so the scrim dims the bars
      // too. backgroundColor must be Transparent (its default is White) so
      // the 60%-black scrim is the only dim. The cover transition mirrors
      // the internal scrim/card 220ms EaseInOut; onWillDismiss routes back
      // presses through the same animateTo-wrapped setters.
      .bindContentCover(
        this.showArticleMenu || this.showMarkReadMenu,
        this.menuCover(),
        {
          backgroundColor: Color.Transparent,
          transition: TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.EaseInOut }),
          onWillDismiss: (action: DismissContentCoverAction) => {
            if (this.showArticleMenu) {
              this.setArticleMenuVisible(false);
            } else if (this.showMarkReadMenu) {
              this.setMarkReadMenuVisible(false);
            }
            action.dismiss();
          },
        },
      )
    }
    // Paint the whole destination (including the area behind the title
    // bar) with the theme background: the push transition otherwise
    // reveals the window's default white plate as it slides in.
    .backgroundColor(themeBackgroundColor(this.themeIndex, this.darkMode))
    .titleBar(navDestinationTitleBar(
      themeBackgroundColor(this.themeIndex, this.darkMode),
      themeTextColor(this.themeIndex, this.darkMode),
      (): void => { this.navTitleContent(); },
      (): void => { this.navTitleBottomSpacer(); }
    ))
    .hideBackButton(true)
    .hideTitleBar(this.isRoot)
    // System back in split view closes the embedded reader (through the reader
    // so in-article WebView history is walked first) instead of exiting.
    .onBackPressed(() => {
      if (this.innerReadingOpen) {
        bumpTick('splitReaderBackTick');
        return true;
      }
      return false;
    })
    .clip(false)
    // The destination itself extends edge-to-edge under the transparent
    // system bars (explicit, not relying on defaults).
    .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.TOP, SafeAreaEdge.BOTTOM])
    // Returning from the reader / accounts page. The first onShown right after
    // aboutToAppear would duplicate that initial load, so skip it. Later shows
    // only need the article rows re-queried (to pick up read/star changes);
    // feeds, groups and count baselines are already maintained by the store
    // ticks and the account-switch path, so a full load here was two extra
    // expensive queries on every back navigation.
    .onShown(async () => {
      if (!this.hasBeenShown) {
        this.hasBeenShown = true;
        return;
      }
      // Background sync writes in another process; returning to this page is
      // also a chance to pick its counts up (rows-only load skips them).
      this.refreshCounts().catch((error: Error) => {
        Logger.warn(`onShown counts refresh failed: ${error.message}`);
      });
      this.refreshFeedBadges();
      await this.load(false, this.isSyncing, false, undefined, true, true);
    })
  }
}
