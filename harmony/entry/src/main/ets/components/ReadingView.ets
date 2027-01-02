import { HdsNavDestination } from '@kit.UIDesignKit';
import { FormatDate } from '../common/DateFormatUtil';
import { webview } from '@kit.ArkWeb';
import { buffer } from '@kit.ArkTS';
import { common } from '@kit.AbilityKit';
import { pasteboard } from '@kit.BasicServicesKit';
import { systemShare } from '@kit.ShareKit';
import { uniformTypeDescriptor as utd } from '@kit.ArkData';
import { Article, ArticleNeighbors } from '../model/Models';
import { rssRepository } from '../rss/RssRepository';
import { HtmlBuilder } from '../rss/HtmlBuilder';
import { goBack } from '../common/NavigationService';
import { ArticleScope } from '../common/Constants';
import { neighborIdsFromList } from '../model/AccountSelection';
import { settingsStore } from '../data/SettingsStore';
import { Logger } from '../common/Logger';
import { t } from '../common/I18n';
import { FontManager } from '../common/FontManager';
import {
  uiFontSize, uiFont, themeBackgroundColor, themeOnPrimaryColor, themePrimaryColor,
  themeSecondaryColor, themeSurfaceColor, themeTextColor, withAlpha,
} from '../common/UiKit';
import { FeedIcon } from '../common/FeedIcon';
import { ArticleImageConverter } from '../common/ArticleImageConverter';
import { ReaderWebSupport } from '../common/ReaderWebSupport';
import { isAllowedWebNavigation, isHttpUrl } from '../rss/HtmlSanitizer';
import { isSafeFetchUrl } from '../common/NetworkPolicy';
import { readStatusStore } from '../rss/ReadStatusStore';
import { ToastUtil } from '../common/ToastUtil';
import { ImageRect } from '../common/ImageFit';
import { ReaderImageViewer } from './ReaderImageViewer';
import {
  readerCommandForKey, takeReaderCommand, READER_CMD_BACK, READER_CMD_NEXT,
  READER_CMD_OPEN_ORIGINAL, READER_CMD_PAGE_DOWN, READER_CMD_PAGE_UP, READER_CMD_PREV,
  READER_CMD_STAR, READER_CMD_TOGGLE_READ,
} from '../common/ReaderCommands';
import { CenterMenuView, CenterMenuItem } from './CenterMenuView';

/** Minimum vertical pull (vp) at a scroll edge that switches articles. Applies
 *  to both pull-down (previous) and pull-up (next). Large enough that ordinary
 *  overscroll bounces never switch articles. */
const PULL_TRIGGER_VP: number = 140;

/** Extra lift (vp) for the bottom hint so its centred position stays clear of
 *  the system navigation bar even when the exposed gap is shallow. */
const PULL_HINT_LIFT: number = 24;

/** The page reports its own exact scroll boundaries to ArkTS. This avoids
 *  guessing from getPageHeight()/yOffset, which could mark mid-article as the
 *  bottom and make a normal scroll switch articles. A class (not an interface
 *  literal) is required so ArkTS accepts it as a JS bridge target. */
class ReaderBridgeHandler {
  private readonly onBoundary: (atTop: boolean, atBottom: boolean) => void;
  private readonly onReady: () => void;
  private readonly onImage: (url: string, x: number, y: number, w: number, h: number) => void;
  private readonly onLink: () => void;

  constructor(
    callback: (atTop: boolean, atBottom: boolean) => void, onReady: () => void,
    onImage: (url: string, x: number, y: number, w: number, h: number) => void,
    onLink: () => void
  ) {
    this.onBoundary = callback;
    this.onReady = onReady;
    this.onImage = onImage;
    this.onLink = onLink;
  }

  onScrollBoundary(atTop: boolean, atBottom: boolean): void {
    this.onBoundary(atTop, atBottom);
  }

  /** Called by the page script once its document is rendered and visible. */
  onPageReady(): void {
    this.onReady();
  }

  onImageClick(url: string, x: number, y: number, w: number, h: number): void {
    this.onImage(url, x, y, w, h);
  }

  /** An in-article link was tapped; the WebView now has in-page history. */
  onLinkClick(): void {
    this.onLink();
  }
}

/** Reader screen. Uses the same WebView rendering approach as the Android app. */
@Component
export struct ReadingView {
  @StorageProp('fontScale') uiFontScale: number = 1;
  // Scale fixed UI font sizes with the system font size setting.
  private fs(size: number): number { return uiFontSize(size, this.uiFontScale); }

  @Prop articleId: string = '';
  // Scope of the list this article was opened from; prev/next follow it.
  @Prop scope: ArticleScope = { feedId: '', groupId: '', filter: '', searchText: '' };
  // Ordered ids of the visible list. Prev/next walks THIS snapshot (Android
  // parity) so a 2-article unread list does not wander into hidden read rows.
  @Prop listIds: string[] = [];
  // Split view: the reader is nested in the article column below the root
  // title bar, so the status-bar inset is already handled by the host.
  @Prop embedded: boolean = false;
  // Split view: height of the area above the article column (status bar +
  // outer title bar). The embedded reader extends under it and pads its HTML
  // by this amount, so scrolling text passes under the immersive bar.
  @Prop embeddedTopInset: number = 0;
  // Navigation owner: the root stack by default. In split view ArticleListView
  // passes its own pop so the reader closes inside the article column instead
  // of the whole page.
  onBack: () => void = (): void => { goBack(); };
  // Split view only: keep the host's copy of the open article in sync so a
  // later promotion to full-screen reopens the article actually being read.
  onArticleChanged: (articleId: string) => void = (_articleId: string): void => {};
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') @Watch('onStyleChanged') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('topInset') topInset: number = 0;
  @StorageProp('bottomInset') bottomInset: number = 0;
  // Outer-bar actions in split view (the embedded reader has no header of its
  // own): ticks route the root title bar's back/more buttons here.
  @StorageProp('splitReaderBackTick') @Watch('onSplitReaderBack') splitReaderBackTick: number = 0;
  @StorageProp('splitReaderMoreTick') @Watch('onSplitReaderMore') splitReaderMoreTick: number = 0;
  @StorageProp('readerBodyFontSize') @Watch('onStyleChanged') readerBodyFontSize: number = 17;
  @StorageProp('readerPageMargin') @Watch('onStyleChanged') readerPageMargin: number = 16;
  @StorageProp('readerLineSpacing') @Watch('onStyleChanged') readerLineSpacing: number = 1.75;
  @StorageProp('readerFontFamily') @Watch('onStyleChanged') readerFontFamily: string = 'sans-serif';
  @StorageProp('readingTextLetterSpacing') @Watch('onStyleChanged') letterSpacing: number = 0.5;
  @StorageProp('readingTextAlign') @Watch('onStyleChanged') textAlign: number = 0;
  @State article: Article | undefined = undefined;
  @State html: string = '';
  // True when the requested article id no longer exists in the DB (deleted by
  // a prune/clear): show an explicit message instead of a permanent spinner.
  @State loadMissing: boolean = false;
  @State isStarred: boolean = false;
  // Mirrors article.isRead so keyboard / menu "mark read" can toggle it and
  // show the right label without awaiting a reload.
  @State isRead: boolean = false;
  @StorageProp('readerCommandTick') @Watch('onReaderCommandTick') readerCommandTick: number = 0;
  @State previousId: string = '';
  @State nextId: string = '';
  @State feedIconUrl: string = '';
  // Pull-to-switch state: only a pull starting at the WebView's very top or
  // very bottom is eligible, and only a large enough release switches article.
  @State pullHint: string = '';
  // Which edge the hint is shown at. Short articles are at top AND bottom at
  // once, so this must follow the gesture direction, not the boundary flags.
  @State pullAtBottom: boolean = false;
  // Rubber-band offset of the whole WebView, so the page follows the finger.
  @State pullOffset: number = 0;
  // Scroll-linked header: how far the floating header overlay is pushed up,
  // 0 = fully visible, headerTotalVp() = fully hidden. The WebView geometry
  // never moves; only the overlay translates with the reading scroll.
  @State headerOffset: number = 0;
  private lastScrollY: number = 0;
  private webHeight: number = 0;
  private pageMaxScroll: number = 0;
  private atTopNow: boolean = true;
  private atBottomNow: boolean = false;
  private boundaryReported: boolean = false;
  @State zoomImageUrl: string = '';
  @State zoomOrigin: ImageRect = { x: 0, y: 0, width: 0, height: 0 };
  @State showMoreMenu: boolean = false;
  // True once an article link opened a page inside this WebView. Back must then
  // walk the WebView history before it is allowed to close the reader page.
  private webNavigated: boolean = false;
  // WebView's global position, used to convert the image rect reported by JS
  // (relative to the WebView) into window coordinates for the open animation.
  private webGlobalX: number = 0;
  private webGlobalY: number = 0;
  private bridge: ReaderBridgeHandler = new ReaderBridgeHandler(
    (atTop: boolean, atBottom: boolean): void => {
      this.boundaryReported = true;
      this.atTopNow = atTop;
      this.atBottomNow = atBottom;
      // Landing back on the very top settles the header fully visible: a
      // partially hidden header would leave the HTML top padding exposed as
      // a blank strip instead of the feed row.
      if (atTop && this.headerOffset > 0) {
        this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
          this.headerOffset = 0;
        });
      }
    },
    (): void => this.onPageRendered(),
    (url: string, x: number, y: number, w: number, h: number): void => {
      // Script running in the WebView (our page script or a navigated page) can
      // call the bridge: accept only absolute http(s) image URLs and finite,
      // bounded geometry so it cannot steer native requests at file:/data: or
      // inject NaN/negative sizes into the zoom animation.
      if (!isHttpUrl(url) || !isSafeFetchUrl(url) || !Number.isFinite(x) || !Number.isFinite(y)
        || !Number.isFinite(w) || !Number.isFinite(h)) {
        return;
      }
      const safeX: number = Math.max(0, Math.min(10000, x));
      const safeY: number = Math.max(0, Math.min(10000, y));
      const safeW: number = Math.max(0, Math.min(10000, w));
      const safeH: number = Math.max(0, Math.min(10000, h));
      this.zoomOrigin = {
        // CSS pixels from the WebView map 1:1 to vp; converting with px2vp
        // would shrink the rect by the device density and start the animation
        // from a tiny point at the top-left corner.
        x: safeX + this.webGlobalX,
        y: safeY + this.webGlobalY,
        width: safeW,
        height: safeH,
      };
      this.zoomImageUrl = url;
    },
    (): void => { this.webNavigated = true; }
  );
  private pullStartY: number = 0;
  private lastPullY: number = 0;
  private pullFromTop: boolean = false;
  private pullFromBottom: boolean = false;
  private pullTracking: boolean = false;
  // The route param seeds this, but prev/next switches articles in place
  // (like Android) instead of pushing a new destination. @Prop is one-way
  // synced from the parent, so keep a local mutable copy for in-place switches.
  @State currentArticleId: string = '';

  // Prev/next page-switch animation. The WebView container slides out one way
  // while the new content is swapped in at the peak, then slides in from the
  // opposite edge. `switching` freezes touch handling during the transition.
  @State switchOffset: number = 0;
  private switching: boolean = false;
  // Resolved when the WebView finishes rendering a page. Used by the page-turn
  // animation to wait for the new article's content before sliding it in;
  // loadData() itself is async, so awaiting load() is not enough.
  private pageRenderedResolve?: () => void;
  private renderTimer: number = -1;
  // Coalesce style-setting changes: a slider's onChange fires on every frame,
  // but each change rebuilds the whole HTML and reloads the WebView. Debounce to
  // a single re-render after the user stops dragging.
  private styleTimer: number = -1;
  // pushHtml has three callers (renderHtml / onAppear / onControllerAttached).
  // Before the controller is attached loadData is lost; after attach all three
  // would push the same HTML. Guard on attach state + last-pushed HTML so the
  // same document is loaded exactly once (a new article/style changes `html`).
  private controllerAttached: boolean = false;
  // Only a short signature is kept for the duplicate-push guard. Retaining a
  // second full HTML string (with full article text) doubled the reader's live
  // memory for every open article.
  private lastPushedSignature: string = '';
  /** Fingerprint of the current this.html, computed once at assignment. */
  private htmlSignatureCached: string = '';

  private controller: webview.WebviewController | undefined = new webview.WebviewController();
  // buildHtml is async (AVIF conversion). Guard so a stale render (e.g. an
  // older style change finishing after a newer one) cannot overwrite the HTML.
  private htmlSeq: number = 0;
  // Guard rapid prev/next taps: discard results from a superseded article load.
  private loadSeq: number = 0;

  aboutToAppear(): void {
    this.currentArticleId = this.articleId;
    this.load();
  }

  aboutToDisappear(): void {
    this.loadSeq++;
    // Invalidate in-flight renders too: a background AVIF conversion can take
    // up to 15s, and must not re-allocate the released HTML or loadData into a
    // WebView that is being destroyed.
    this.htmlSeq++;
    this.controllerAttached = false;
    if (this.styleTimer >= 0) {
      clearTimeout(this.styleTimer);
      this.styleTimer = -1;
    }
    if (this.renderTimer >= 0) {
      clearTimeout(this.renderTimer);
      this.renderTimer = -1;
    }
    // Settle a pending waitForPageRender() before dropping the handle: otherwise
    // openNeighbor()'s await never resolves and retains this component.
    const pendingRender: (() => void) | undefined = this.pageRenderedResolve;
    if (pendingRender !== undefined) {
      pendingRender();
    }
    this.pageRenderedResolve = undefined;
    // Release the several MB of rendered HTML when leaving the reader.
    this.html = '';
    this.htmlSignatureCached = '';
    this.lastPushedSignature = '';
    this.article = undefined;
    // Note: unregisterJavaScriptProxy is not available in current SDK.
    // Clearing the controller reference allows the WebView controller and its
    // native resources to be garbage collected along with the component.
    this.controller = undefined;
  }

  private async load(): Promise<void> {
    const seq: number = ++this.loadSeq;
    const articleId: string = this.currentArticleId;
    this.onArticleChanged(articleId);
    // DB-only read: render the cached body immediately. A body-less row
    // (empty server html / read-state-only ids) is backfilled in the
    // background below instead of blocking the first frame on the network.
    let article: Article | undefined = await rssRepository.getArticle(articleId);
    if (seq !== this.loadSeq) {
      return;
    }
    if (!article) {
      this.article = undefined;
      this.html = '';
      this.htmlSignatureCached = '';
      this.lastPushedSignature = '';
      this.loadMissing = true;
      this.isRead = false;
      return;
    }
    this.loadMissing = false;
    // Render immediately from whatever body is cached; full content arrives in background.
    this.article = article;
    this.isStarred = article.isStarred;
    this.isRead = article.isRead;
    if (seq !== this.loadSeq) {
      return;
    }
    // Render the cached body first; the icon row lookup is unrelated to the
    // document and must not sit on the first-frame critical path.
    await this.renderHtml(article);
    Logger.info(`Open article: cachedFull=${article.fullContent.length} cachedBody=${article.content.length}`);
    this.feedIconUrl = FeedIcon.src(await rssRepository.feedIconUrl(article.feedId));
    if (seq !== this.loadSeq) {
      return;
    }

    if (article.content.length === 0) {
      // Background body backfill: the shell is already on screen and
      // navigation stays live; re-render once the real body lands.
      rssRepository.ensureArticleContent(articleId).then(async (fetched: Article | undefined) => {
        if (seq !== this.loadSeq || !fetched || fetched.content.length === 0) {
          return;
        }
        this.article = fetched;
        await this.renderHtml(fetched);
      }).catch((error: Error) => {
        Logger.error(`Background body fetch failed: ${error.message}`);
      });
    }

    if (!rssRepository.hasCurrentFullContent(article) && article.link.length > 0) {
      // Pass the loaded article through: re-reading it by id would marshal the
      // whole body a second time.
      rssRepository.ensureFullContentFor(article).then(async (updated: Article | undefined) => {
        if (seq !== this.loadSeq) {
          return; // user already switched to another article
        }
        if (updated && updated.fullContent.length > 0) {
          this.article = updated;
          await this.renderHtml(updated);
        }
      }).catch((error: Error) => {
        Logger.error(`Background full content failed: ${error.message}`);
      });
    }

    // Mark read locally; the store commits + pushes in the background with
    // bounded retry, so no rollback bookkeeping is needed here.
    const currentArticle: Article = article;
    if (settingsStore.get().markReadOnOpen && !currentArticle.isRead) {
      currentArticle.isRead = true;
      this.isRead = true;
      readStatusStore.markRead(
        currentArticle.id, false, true, currentArticle.feedId, this.scope.groupId
      );
    }
    // Prefer the visible-list snapshot (Android itemSnapshotList parity). Fall
    // back to the DB query only when no list ids were supplied (e.g. deep link).
    let neighbors: ArticleNeighbors;
    if (this.listIds.length > 0) {
      neighbors = neighborIdsFromList(this.listIds, currentArticle.id);
    } else {
      neighbors = await rssRepository.neighborIds(
        currentArticle, this.scope.feedId, this.scope.filter,
        this.scope.groupId, this.scope.searchText
      );
    }
    if (seq !== this.loadSeq) {
      return;
    }
    this.previousId = neighbors.previous;
    this.nextId = neighbors.next;
  }

  /** Switch to an adjacent article in place, matching Android's onLoadArticle:
   *  keep the same NavDestination so Back always returns to the article list.
   *  Page-turn animation: `toPrevious` slides the old page DOWN and out, then
   *  the new page enters from the TOP; `toNext` is the reverse. */
  private async openNeighbor(id: string, toPrevious: boolean): Promise<void> {
    if (this.switching || id.length === 0 || id === this.currentArticleId) {
      return;
    }
    this.switching = true;
    const outSign: number = toPrevious ? 1 : -1;
    const screenH: number = AppStorage.get<number>('windowHeightVp') ?? 800;
    const dist: number = screenH > 0 ? screenH : 800;

    // Phase 1: slide the current content out.
    this.pullHint = '';
    this.pullOffset = 0;
    this.getUIContext().animateTo({ duration: 150, curve: Curve.EaseIn }, () => {
      this.switchOffset = outSign * dist;
    });
    await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 190); });

    // Phase 2: off-screen, swap content and jump to the opposite edge (no anim).
    // Start waiting for the WebView paint BEFORE load() triggers loadData();
    // awaiting load() alone is not enough because loadData renders asynchronously.
    // Otherwise the slide-in would carry the OLD article and only swap after it.
    const rendered: Promise<void> = this.waitForPageRender();
    this.switchOffset = -outSign * dist;
    this.currentArticleId = id;
    this.previousId = '';
    this.nextId = '';
    this.isStarred = false;
    this.isRead = false;
    this.loadMissing = false;
    this.pageMaxScroll = 0;
    this.atTopNow = true;
    this.atBottomNow = false;
    this.boundaryReported = false;
    this.lastScrollY = 0;
    this.headerOffset = 0;
    await this.load();
    await rendered;

    // Phase 3: slide the new content in to rest.
    this.getUIContext().animateTo({ duration: 150, curve: Curve.EaseOut }, () => {
      this.switchOffset = 0;
    });
    await new Promise<void>((resolve: () => void) => { setTimeout(resolve, 230); });
    this.switching = false;
  }

  /** Two jobs: (1) drive the scroll-linked header on every native scroll
   *  event; (2) fallback boundary estimation until the page's own JS bridge
   *  reports a boundary. Once reported, the precise DOM-based state always
   *  wins — a rough native estimate here could otherwise mark mid-article as
   *  "bottom" and make a normal scroll switch articles. */
  private onWebScroll(event: OnScrollEvent): void {
    // Header tracking runs before the boundaryReported early return: the JS
    // bridge only owns the boundary flags, the header follows native scroll
    // events for the whole lifetime of the page.
    this.trackHeaderOffset(event.yOffset);
    if (this.boundaryReported) {
      return;
    }
    const y: number = event.yOffset;
    if (this.pageMaxScroll <= 0) {
      try {
        const pageHeight: number = this.controller?.getPageHeight() ?? 0;
        this.pageMaxScroll = Math.max(0, pageHeight - this.webHeight);
      } catch (error) {
        this.pageMaxScroll = 0;
      }
    }
    this.atTopNow = y <= 20;
    this.atBottomNow = this.pageMaxScroll <= 40
      ? true
      : y >= this.pageMaxScroll - 40;
  }

  /** Scroll-linked header: reading forward gradually pushes the floating
   *  header out of the screen, scrolling back slides it in. OnScrollEvent
   *  .yOffset is the page's global scroll position in vp, so deltas apply 1:1
   *  to the overlay offset without any unit conversion. */
  private trackHeaderOffset(y: number): void {
    const delta: number = y - this.lastScrollY;
    this.lastScrollY = y;
    const total: number = this.headerTotalVp();
    if (total <= 0 || Math.abs(delta) < 0.1) {
      return;
    }
    if (delta > 0) {
      if (this.headerOffset < total) {
        this.headerOffset = Math.min(total, this.headerOffset + delta);
      }
    } else if (this.headerOffset > 0) {
      this.headerOffset = Math.max(0, this.headerOffset + delta);
    }
  }

  /** Inject a scroll listener once per loaded page. The page knows its own
   *  scrollTop/scrollHeight exactly and reports real edge state via the bridge,
   *  so pull-to-switch can only be armed at a genuine top or bottom. */
  private onWebPageEnd(): void {
    // Walking WebView history back to the original article means there is no
    // in-page history left; the next Back should close the reader.
    const articleUrl: string = this.article?.link ?? '';
    if (this.webNavigated && articleUrl.length > 0) {
      try {
        if (this.controller?.getUrl() === articleUrl) {
          this.webNavigated = false;
        }
      } catch (error) {
        Logger.warn(`getUrl failed: ${(error as Error).message}`);
      }
    }
    const script: string =
      '(function(){' +
      'if(window.__ryBoundaryReady)return;' +
      'window.__ryBoundaryReady=true;' +
      'function u(){' +
      'var d=document.documentElement,b=document.body;' +
      'var t=window.pageYOffset||d.scrollTop||b.scrollTop||0;' +
      'var h=window.innerHeight;' +
      'var s=Math.max(d.scrollHeight,b.scrollHeight);' +
      'if(window.readYouBridge&&window.readYouBridge.onScrollBoundary){' +
      'window.readYouBridge.onScrollBoundary(t<=2,t+h>=s-2);' +
      '}}' +
      'window.addEventListener("scroll",u,{passive:true});' +
      'window.addEventListener("resize",u,{passive:true});' +
      'u();' +
      '})();';
    this.controller?.runJavaScript(script).catch(() => {
      // JS bridge unavailable; onWebScroll keeps the native fallback working.
    });
  }

  /** Called from the page script (via readYouBridge.onPageReady) when the newly
   *  loaded document is rendered and visible. This is the deterministic signal
   *  for the page-turn animation: unlike native onPageEnd it cannot be a stale
   *  event from a previous load. */
  private onPageRendered(): void {
    const done: (() => void) | undefined = this.pageRenderedResolve;
    if (done) {
      this.pageRenderedResolve = undefined;
      done();
    }
  }

  /** Wait until the WebView's own script reports the new page is rendered.
   *  Timeout fallback in case the script/bridge fails to fire on this build. */
  private waitForPageRender(): Promise<void> {
    return new Promise<void>((resolve: () => void) => {
      let settled: boolean = false;
      let timer: number = -1;
      const finish = (): void => {
        if (settled) return;
        settled = true;
        if (timer >= 0) {
          clearTimeout(timer);
          timer = -1;
        }
        if (this.renderTimer >= 0) {
          clearTimeout(this.renderTimer);
          this.renderTimer = -1;
        }
        this.pageRenderedResolve = undefined;
        resolve();
      };
      this.pageRenderedResolve = finish;
      // Align with the page script's 1200ms visibility fallback (plus margin).
      timer = setTimeout(finish, 1300);
      this.renderTimer = timer;
    });
  }

  /** Pull down at the top -> previous (newer) article; pull up at the bottom ->
   *  next (older) article. The page follows the finger with damping, and only
   *  a release beyond PULL_TRIGGER_VP switches articles. */
  private onWebTouch(event: TouchEvent): void {
    // Ignore all touch input while a page-turn animation is running.
    if (this.switching) {
      return;
    }
    const touches: TouchObject[] = event.changedTouches;
    // On Up some WebViews report an empty changedTouches; use the last known
    // position so the release is still evaluated instead of being dropped.
    const y: number = touches.length > 0 ? touches[0].y : this.lastPullY;
    if (event.type === TouchType.Down) {
      // A fresh gesture must start from a clean state. A previous spring-back
      // animation may still be running during rapid consecutive pulls; let the
      // new gesture own pullOffset instead of fighting the old animation.
      this.pullOffset = 0;
      this.pullStartY = y;
      this.lastPullY = y;
      // A short article is simultaneously at top and bottom. Keep both flags
      // independent so pull-down still means "previous" and pull-up "next";
      // the gesture direction decides which one applies.
      this.pullFromTop = this.atTopNow;
      this.pullFromBottom = this.atBottomNow;
      this.pullTracking = this.pullFromTop || this.pullFromBottom;
      // Do not show the hint at touch-down: pullOffset is still 0, so a bottom
      // hint would sit at the very bottom of the screen (over the nav bar) with
      // no exposed gap yet. The first Move reveals the direction and position.
      this.pullHint = '';
    } else if (event.type === TouchType.Move && this.pullTracking) {
      this.lastPullY = y;
      const delta: number = y - this.pullStartY;
      let hint: string = '';
      if (this.pullFromTop && delta > 0) {
        this.pullAtBottom = false;
        this.pullOffset = Math.min(delta * 0.5, 160);
        // Only promise a switch when a neighbor actually exists.
        if (this.previousId.length === 0) {
          hint = t('reader_first_article');
        } else {
          hint = delta >= PULL_TRIGGER_VP ? t('reader_release_prev') : t('reader_pull_prev');
        }
      } else if (this.pullFromBottom && delta < 0) {
        this.pullAtBottom = true;
        this.pullOffset = Math.max(delta * 0.5, -160);
        if (this.nextId.length === 0) {
          hint = t('reader_last_article');
        } else {
          hint = -delta >= PULL_TRIGGER_VP ? t('reader_release_next') : t('reader_pull_next');
        }
      } else {
        // Direction reversed: the user resumed normal reading, so stop the pull.
        this.pullOffset = 0;
      }
      if (this.pullHint !== hint) {
        this.pullHint = hint;
      }
    } else if (event.type === TouchType.Up || event.type === TouchType.Cancel) {
      const delta: number = y - this.pullStartY;
      const wasTracking: boolean = this.pullTracking;
      const fromTop: boolean = this.pullFromTop;
      const fromBottom: boolean = this.pullFromBottom;
      this.pullHint = '';
      this.pullTracking = false;
      if (event.type === TouchType.Cancel || !wasTracking) {
        this.pullOffset = 0;
        return;
      }
      const switchPrev: boolean =
        fromTop && delta >= PULL_TRIGGER_VP && this.previousId.length > 0;
      const switchNext: boolean =
        fromBottom && delta <= -PULL_TRIGGER_VP && this.nextId.length > 0;
      if (switchPrev || switchNext) {
        // Reset immediately. Animating here would keep mutating pullOffset for
        // 220ms and wipe the hint of a quickly-following consecutive pull.
        this.pullOffset = 0;
        this.openNeighbor(switchPrev ? this.previousId : this.nextId, switchPrev);
      } else {
        // Not far enough: spring the page back with an animation.
        this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseOut }, () => {
          this.pullOffset = 0;
        });
      }
    }
  }

  /** Re-render the reader when its appearance settings change. Debounced so
   *  dragging a settings slider rebuilds/reloads the WebView only once. */
  private async onStyleChanged(): Promise<void> {
    if (!this.article) {
      return;
    }
    if (this.styleTimer >= 0) {
      clearTimeout(this.styleTimer);
    }
    this.styleTimer = setTimeout(() => {
      this.styleTimer = -1;
      if (this.article) {
        this.renderHtml(this.article);
      }
    }, 150);
  }

  /** Build HTML synchronously from the cached body so the reader can paint the
   *  first frame immediately. AVIF proxy conversion is a progressive enhancement
   *  applied afterwards in renderHtml — it must never block the white screen. */
  private buildHtml(article: Article): string {
    return HtmlBuilder.build(
      article,
      this.darkMode,
      this.readerBodyFontSize,
      this.readerPageMargin,
      this.readerLineSpacing,
      FontManager.familyFor(this.readerFontFamily),
      this.letterSpacing,
      this.textAlign,
      this.customFontCss() + this.headerInsetCss(),
      this.themeIndex
    );
  }

  /** Publish the raw document first, then upgrade it with AVIF conversion behind
   *  the same htmlSeq guard. Stale upgrades are discarded, so fast article
   *  switching and style changes cannot resurrect an older document. */
  private async renderHtml(article: Article): Promise<void> {
    const seq: number = ++this.htmlSeq;
    const raw: string = this.buildHtml(article);
    if (seq !== this.htmlSeq) {
      return; // a newer style/content render won; discard this stale result
    }
    this.setHtml(raw);
    this.pushHtml();
    // AVIF conversion goes through an external proxy (up to 15s per image).
    // Render the cached body now; swap in the converted document only when this
    // render is still the latest one.
    ArticleImageConverter.convertAvif(raw).then((converted: string) => {
      if (seq !== this.htmlSeq || this.html.length === 0 || converted === raw) {
        return;
      }
      this.setHtml(converted);
      this.pushHtml();
    }).catch((error: Error) => {
      Logger.warn(`AVIF conversion skipped: ${(error as Error).message}`);
    });
  }

  /** Assign this.html and cache its fingerprint once: pushHtml() runs on every
   *  attach/appear for the same document and must not re-hash the whole (up to
   *  ~1 MB) HTML each time. */
  private setHtml(html: string): void {
    this.html = html;
    this.htmlSignatureCached = this.htmlSignature(html);
  }

  /** ArkUI's getFont().registerFont only affects native Text, not ArkWeb, and
   *  data: URI fonts are not decoded here either. Serve the font bytes through
   *  a single fixed virtual URL intercepted by onInterceptRequest; the response
   *  carries CORS + long-lived cache headers so ArkWeb keeps only one copy. */
  private customFontCss(): string {
    // Shared with the live preview so both surfaces load the same font CSS.
    return ReaderWebSupport.fontCss(this.readerFontFamily, settingsStore.get().customFontPath);
  }

  private topInsetVp(): number {
    return this.embedded ? 0 : this.topInset;
  }

  /** Total on-screen height of the reader header: status-bar inset, the
   *  vertical paddings and the 38vp control row. */
  private headerTotalVp(): number {
    // Embedded in the split article column: the reader draws no floating
    // header (the host's outer navigation bar carries back/more). It extends
    // under the bar, and the HTML is padded by that height so the first line
    // starts below it while scrolled text passes underneath.
    if (this.embedded) {
      return this.embeddedTopInset;
    }
    return this.topInset + 14 + 38 + 20;
  }

  /** Top padding injected into the article HTML so the content starts below
   *  the floating header overlay. CSS px maps 1:1 to vp. */
  private headerInsetCss(): string {
    return `main{padding-top:${this.headerTotalVp()}px !important;}`;
  }

  /** Document-start script for linked pages opened inside the reader WebView.
   *  Those external documents do not carry our article template, so without a
   *  top inset the status bar and floating header cover their first lines.
   *  Only the main frame is padded (iframes stay untouched) and our own
   *  article document is skipped via its data-ry-article marker. */
  private externalHeaderPadScript(): string {
    const pad: number = Math.max(0, Math.round(this.headerTotalVp()));
    return '(function(){' +
      'if(window.top!==window.self)return;' +
      'function a(){' +
      'var d=document;' +
      'if(!d.documentElement)return;' +
      'if(d.documentElement.getAttribute("data-ry-article")==="1")return;' +
      'if(d.getElementById("__ry-header-pad"))return;' +
      'var s=d.createElement("style");' +
      's.id="__ry-header-pad";' +
      's.textContent="body{padding-top:' + pad + 'px !important;}";' +
      '(d.head||d.documentElement).appendChild(s);' +
      '}' +
      'if(document.readyState==="loading"){' +
      'document.addEventListener("DOMContentLoaded",a);' +
      '}else{a();}' +
      '})();';
  }

  private documentStartScripts(): Array<ScriptItem> {
    return [{ script: this.externalHeaderPadScript(), scriptRules: ['*'] }];
  }

  /** Full-string FNV-1a fingerprint. No second copy of the HTML is retained,
   *  and unlike a few sampled characters it cannot collide on an AVIF upgrade
   *  that changes only a URL in the middle of the document. */
  private htmlSignature(html: string): string {
    let hash: number = 2166136261;
    for (let i: number = 0; i < html.length; i++) {
      hash ^= html.charCodeAt(i);
      hash = Math.imul(hash, 16777619) >>> 0;
    }
    return `${html.length}|${hash}`;
  }

  private pushHtml(): void {
    // Skip before the controller is attached (loadData would be discarded) and
    // skip when the HTML is unchanged (onAppear / onControllerAttached both call
    // this for the same document). A new article or style change alters `html`.
    // The fingerprint was cached by setHtml(); no full-document re-hash here.
    const signature: string = this.htmlSignatureCached;
    if (!this.controllerAttached || this.html.length === 0 || signature === this.lastPushedSignature) {
      return;
    }
    this.lastPushedSignature = signature;
    try {
      Logger.info(`Reader html length=${this.html.length}`);
      // Only an http(s) article link may become the document base; a feed can
      // put anything in <link>, and file:/javascript: bases would let relative
      // URLs resolve against local resources.
      const rawBase: string = this.article?.link ?? '';
      const baseUrl: string = isHttpUrl(rawBase) ? rawBase : '';
      if (baseUrl.length > 0) {
        // With a website baseUrl the engine treats data as a plain string and
        // ignores base64 decoding, so pass the raw HTML as UTF-8. The site
        // origin also gives image requests the Referer needed by hotlink CDNs.
        this.controller?.loadData(this.html, 'text/html', 'UTF-8', baseUrl, '');
      } else {
        const encoded: string = buffer.from(this.html, 'utf-8').toString('base64');
        this.controller?.loadData(encoded, 'text/html', 'base64', '', '');
      }
      Logger.info(`Reader WebView loaded html length=${this.html.length}`);
    } catch (error) {
      Logger.warn(`WebView loadData retry: ${(error as Error).message}`);
    }
  }

  private toggleStar(): void {
    const next: boolean = !this.isStarred;
    const id: string = this.currentArticleId;
    this.isStarred = next;
    ToastUtil.show(this.getUIContext(), next ? t('article_starred') : t('article_unstarred'));
    readStatusStore.markStarred(id, next, !next, this.article?.feedId ?? '');
  }

  /** Toggle read/unread for the open article (M key / more-menu item). The
   *  store updates the DB optimistically and commits to the server later. */
  private toggleRead(): void {
    const id: string = this.currentArticleId;
    if (id.length === 0) {
      return;
    }
    const wasRead: boolean = this.isRead;
    const nextRead: boolean = !wasRead;
    this.isRead = nextRead;
    if (this.article !== undefined) {
      this.article.isRead = nextRead;
    }
    readStatusStore.markRead(id, !nextRead, !wasRead, this.article?.feedId ?? '', this.scope.groupId);
    ToastUtil.show(this.getUIContext(),
      nextRead ? t('article_mark_read') : t('article_mark_unread'));
  }

  /** Scroll the article WebView by roughly one viewport (Space / PageUp /
   *  PageDown). Uses the page's own scrolling so the boundary bridge and the
   *  scroll-linked header keep tracking. */
  private scrollReaderPage(direction: number): void {
    if (!this.controllerAttached || this.html.length === 0) {
      return;
    }
    const height: number = this.webHeight > 0 ? this.webHeight : 600;
    const step: number = Math.max(200, Math.round(height * 0.85)) * direction;
    const script: string = `window.scrollBy(0, ${step});`;
    try {
      this.controller?.runJavaScript(script).catch((error: Error) => {
        Logger.warn(`Reader keyboard scroll failed: ${error.message}`);
      });
    } catch (error) {
      Logger.warn(`Reader keyboard scroll skipped: ${(error as Error).message}`);
    }
  }

  /** Execute one reader command (keyboard or split-host forwarded). */
  private execReaderCommand(command: string): void {
    if (command === READER_CMD_PAGE_DOWN) {
      this.scrollReaderPage(1);
    } else if (command === READER_CMD_PAGE_UP) {
      this.scrollReaderPage(-1);
    } else if (command === READER_CMD_NEXT) {
      if (this.nextId.length > 0) {
        this.openNeighbor(this.nextId, false);
      }
    } else if (command === READER_CMD_PREV) {
      if (this.previousId.length > 0) {
        this.openNeighbor(this.previousId, true);
      }
    } else if (command === READER_CMD_STAR) {
      this.toggleStar();
    } else if (command === READER_CMD_TOGGLE_READ) {
      this.toggleRead();
    } else if (command === READER_CMD_OPEN_ORIGINAL) {
      this.openOriginal();
    } else if (command === READER_CMD_BACK) {
      if (this.showMoreMenu) {
        this.setMoreMenuVisible(false);
      } else if (this.zoomImageUrl.length > 0) {
        this.zoomImageUrl = '';
      } else {
        this.handleBack();
      }
    }
  }

  /** Split view: the host list forwards reader keys as commands. */
  private onReaderCommandTick(): void {
    const command: string = takeReaderCommand();
    if (command.length > 0) {
      this.execReaderCommand(command);
    }
  }

  /** 2in1 / external keyboard shortcuts while reading. Capture phase so the
   *  WebView does not swallow Space/PageUp before the reader sees them. */
  private onReaderKeyEvent(event: KeyEvent): boolean {
    if (event.type !== KeyType.Down) {
      return false;
    }
    const shift: boolean = event.getModifierKeyState !== undefined
      && event.getModifierKeyState(['Shift']);
    const command: string = readerCommandForKey(event.keyCode, shift);
    if (command.length === 0) {
      return false;
    }
    this.execReaderCommand(command);
    return true;
  }

  private openOriginal(): void {
    const link: string = this.article?.link ?? '';
    if (link.length === 0) {
      ToastUtil.show(this.getUIContext(), t('article_no_link'));
      return;
    }
    try {
      const hostContext = this.getUIContext().getHostContext();
      if (hostContext) {
        const context: common.UIAbilityContext = hostContext as common.UIAbilityContext;
        context.startAbility({ action: 'ohos.want.action.viewData', uri: link });
      }
    } catch (error) {
      ToastUtil.show(this.getUIContext(), t('reader_open_link_failed', (error as Error).message));
    }
  }

  private async copyLink(): Promise<void> {
    const link: string = this.article?.link ?? '';
    if (link.length === 0) {
      ToastUtil.show(this.getUIContext(), t('article_no_link'));
      return;
    }
    try {
      const pasteData: pasteboard.PasteData = pasteboard.createData(pasteboard.MIMETYPE_TEXT_PLAIN, link);
      await pasteboard.getSystemPasteboard().setData(pasteData);
      ToastUtil.show(this.getUIContext(), t('reader_link_copied'));
    } catch (error) {
      ToastUtil.show(this.getUIContext(), t('reader_copy_failed', (error as Error).message));
    }
  }

  private async shareArticle(): Promise<void> {
    const link: string = this.article?.link ?? '';
    if (link.length === 0) {
      ToastUtil.show(this.getUIContext(), t('article_no_link'));
      return;
    }
    try {
      const title: string = this.article?.title ?? '';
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

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
  }

  /** Rows of the "more" menu. Same icon conventions as the article long-press
   *  menu: a filled star means "collect" (tinted), an outline star means
   *  "uncollect" (neutral). */
  private moreMenuItems(): CenterMenuItem[] {
    const items: CenterMenuItem[] = [];
    items.push(new CenterMenuItem(
      this.isStarred ? t('article_unstar') : t('article_star'),
      this.isStarred ? $r('app.media.ic_star_outline') : $r('app.media.ic_filter_star'),
      this.primaryColor(),
      () => this.toggleStar(),
    ));
    items.push(new CenterMenuItem(
      this.isRead ? t('article_mark_unread') : t('article_mark_read'),
      this.isRead ? $r('app.media.ic_filter_unread') : $r('app.media.ic_mark_read'),
      this.primaryColor(),
      () => this.toggleRead(),
    ));
    items.push(new CenterMenuItem(
      t('reader_open_in_browser'), $r('app.media.ic_open_browser'), this.primaryColor(), () => this.openOriginal(),
    ));
    items.push(new CenterMenuItem(
      t('reader_copy_link'), $r('app.media.ic_copy_link'), this.primaryColor(), () => this.copyLink(),
    ));
    items.push(new CenterMenuItem(
      t('reader_share_article'), $r('app.media.ic_share'), this.primaryColor(), () => this.shareArticle(),
    ));
    return items;
  }

  private setMoreMenuVisible(visible: boolean): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.showMoreMenu = visible;
    });
  }

  /** Reader overlays in the app-top modal layer so their scrims cover the
   *  outer HDS navigation bar too (an in-page overlay would sit below it). */
  @Builder
  readerCover(): void {
    if (this.showMoreMenu) {
      CenterMenuView({
        items: this.moreMenuItems(),
        alignStart: true,
        compactWidth: true,
        dialogWidth: '80%',
        onDismiss: () => { this.setMoreMenuVisible(false); },
      })
        .width('100%')
        .height('100%')
    } else if (this.zoomImageUrl.length > 0) {
      ReaderImageViewer({
        url: this.zoomImageUrl,
        originRect: this.zoomOrigin,
        referer: this.article?.link ?? '',
        onClose: (): void => { this.zoomImageUrl = ''; },
      })
        .width('100%')
        .height('100%')
    }
  }

  private textColor(): string {
    return themeTextColor(this.themeIndex, this.darkMode);
  }

  private secondaryColor(): string {
    return themeSecondaryColor(this.themeIndex, this.darkMode);
  }

  private surfaceColor(): string {
    return themeSurfaceColor(this.themeIndex, this.darkMode);
  }

  private primaryColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  private bgColor(): string {
    return themeBackgroundColor(this.themeIndex, this.darkMode);
  }

  /** Semi-transparent theme wash behind the system status bar. The header
   *  overlay slides away with the reading scroll, but this fixed backdrop
   *  stays, so the status bar never sits directly on the scrolling text —
   *  translucent enough that the text underneath keeps showing through. */
  private statusScrimColor(): string {
    // bgColor() is a #RRGGBB theme background; prepend 80% alpha (CC).
    return `#CC${this.bgColor().replace('#', '')}`;
  }

  /** Root title bar back/more actions while embedded in the split column. */
  onSplitReaderBack(): void {
    if (this.embedded) {
      this.handleBack();
    }
  }

  onSplitReaderMore(): void {
    if (this.embedded) {
      this.setMoreMenuVisible(true);
    }
  }

  /** Back prioritises WebView history created by in-article links: the first
   *  presses walk back through those pages, and only when history is exhausted
   *  does it close the reader (same as the original behaviour). */
  private handleBack(): void {
    if (this.webNavigated) {
      let canGoBack: boolean = false;
      try {
        canGoBack = this.controller?.accessBackward() ?? false;
      } catch (error) {
        Logger.warn(`accessBackward failed: ${(error as Error).message}`);
      }
      if (canGoBack) {
        try {
          this.controller?.backward();
        } catch (error) {
          Logger.warn(`WebView backward failed: ${(error as Error).message}`);
        }
        return;
      }
      this.webNavigated = false;
    }
    this.onBack();
  }

  /** System back follows the same rule as the on-screen button. Called only
   *  from NavDestination.onBackPressed to avoid double WebView history steps. */
  private handleSystemBack(): boolean {
    if (this.webNavigated) {
      let canGoBack: boolean = false;
      try {
        canGoBack = this.controller?.accessBackward() ?? false;
      } catch (error) {
        Logger.warn(`accessBackward failed: ${(error as Error).message}`);
      }
      if (canGoBack) {
        try {
          this.controller?.backward();
        } catch (error) {
          Logger.warn(`WebView backward failed: ${(error as Error).message}`);
        }
        return true;
      }
      this.webNavigated = false;
    }
    // Close through the owner-provided action so an embedded stack (split
    // view) pops only the article column instead of being dismissed by the
    // root Navigation behind it.
    this.onBack();
    return true;
  }

  private dateText(): string {
    const time: number = this.article?.publishedAt ?? 0;
    if (time <= 0) {
      return '';
    }
    return FormatDate.formatDate(new Date(time), 'YYYY-M-D H:mm');
  }

  @Builder
  readerContent(): void {
      Stack() {
      Column() {
        if (this.html.length > 0) {
          Stack() {
            // Inner layer follows the finger; the outer layer stays fixed so
            // the hint sits in the exposed space instead of covering text.
            Stack() {
              Web({ src: '', controller: this.controller })
              // JavaScript stays on for the reader's own nonce-gated page
              // script (boundary reports, image taps, page-ready signal).
              // Untrusted article HTML is script-free via HtmlSanitizer, and
              // the CSP nonce in WebViewHtml refuses anything that slips past.
              .javaScriptAccess(true)
              // Article rendering needs neither persistent DOM storage nor
              // local-file access; both only widen the attack surface for
              // scripts running in a navigated page.
              .domStorageAccess(false)
              .fileAccess(false)
              // No http subresources inside an https document: whitelisted
              // video iframes are https-only, and article images load over the
              // page's own scheme. Blocks http-in-https request forgery/mixed
              // content.
              .mixedMode(MixedMode.None)
              .width('100%')
              .height('100%')
              .padding({ bottom: 16 })
              .backgroundColor(this.bgColor())
              .onAppear(() => this.pushHtml())
              .onControllerAttached(() => {
                this.controller?.setCustomUserAgent(
                  'Mozilla/5.0 (Linux; Android 13) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0 Mobile Safari/537.36'
                );
                this.controller?.registerJavaScriptProxy(
                  this.bridge, 'readYouBridge',
                  ['onScrollBoundary', 'onPageReady', 'onImageClick', 'onLinkClick']
                );
                // Mark attached BEFORE pushHtml so the pending HTML (possibly
                // rendered while the controller was not ready) finally loads.
                this.controllerAttached = true;
                this.pushHtml();
              })
              .javaScriptOnDocumentStart(this.documentStartScripts())
              // Main-frame navigation policy: only http(s) links, about:blank
              // and the data:text/html document produced by the base64 loadData
              // path may load. file:, javascript:, intent: and custom schemes
              // are blocked even if a link or redirect tries to reach them.
              .onLoadIntercept((event) => {
                const target: string = event ? event.data.getRequestUrl() : '';
                return !isAllowedWebNavigation(target);
              })
              .onAreaChange((oldValue: Area, newValue: Area) => {
                this.webHeight = newValue.height as number;
                this.webGlobalX = newValue.globalPosition.x as number;
                this.webGlobalY = newValue.globalPosition.y as number;
              })
              .onTouch((event: TouchEvent) => this.onWebTouch(event))
              .onScroll((event: OnScrollEvent) => this.onWebScroll(event))
              .onPageEnd(() => this.onWebPageEnd())
              .onInterceptRequest((event) => {
              const url: string = event ? event.request.getRequestUrl() : '';
              if (ArticleImageConverter.isVirtualUrl(url)) {
                const key: string = ArticleImageConverter.keyFromUrl(url);
                const bytes: ArrayBuffer | undefined = ArticleImageConverter.getBytes(key);
                if (bytes) {
                  const response: WebResourceResponse = new WebResourceResponse();
                  response.setResponseData(bytes);
                  response.setResponseMimeType('image/jpeg');
                  response.setResponseCode(200);
                  response.setReasonMessage('OK');
                  response.setResponseIsReady(true);
                  return response;
                }
              }
              if (ReaderWebSupport.isFontUrl(url)) {
                // Read on demand instead of keeping a 22MB buffer resident.
                const bytes: ArrayBuffer | undefined =
                  ReaderWebSupport.fontBytes(url, settingsStore.get().customFontPath);
                if (bytes) {
                  const response: WebResourceResponse = new WebResourceResponse();
                  response.setResponseData(bytes);
                  response.setResponseMimeType('font/ttf');
                  response.setResponseCode(200);
                  response.setReasonMessage('OK');
                  // Fixed URL is cross-origin to the article, so @font-face
                  // needs CORS; the cache header makes ArkWeb reuse the one
                  // parsed copy across articles instead of fetching per page.
                  response.setResponseHeader([
                    { headerKey: 'Access-Control-Allow-Origin', headerValue: '*' },
                    { headerKey: 'Cache-Control', headerValue: 'public, max-age=31536000' },
                  ]);
                  response.setResponseIsReady(true);
                  return response;
                }
              }
              return null;
            })
            }
            .width('100%')
            .height('100%')
            .translate({ y: this.pullOffset + this.switchOffset })

            // Pull hint, like pull-to-refresh. Non-interactive so the touch
            // still reaches the WebView underneath. It lives in the fixed
            // outer Stack, centred in the space exposed by the rubber band.
            if (this.pullHint.length > 0) {
              Column() {
                Text(this.pullHint)
                  .fontFamily(this.appFont())
                  .fontSize(this.fs(14))
                  .fontColor(this.textColor())
                  .padding({ left: 16, right: 16, top: 8, bottom: 8 })
                  .borderRadius(18)
                  .backgroundColor(this.surfaceColor())
              }
              .width('100%')
              .height('100%')
              .justifyContent(this.pullAtBottom ? FlexAlign.End : FlexAlign.Start)
              .alignItems(HorizontalAlign.Center)
              // Both directions centre the hint in the exposed gap by following
              // pullOffset with the same |offset|/2 - halfHeight formula.
              // Pull-up additionally keeps a floor at bottomInset + 48 (the
              // known-good spot above the nav bar) plus a manual lift, so a
              // shallow early gap can never drop the hint behind the nav bar.
              .padding({
                // The WebView now starts under the floating header, so a
                // top-edge pull must shift the hint down by the header height
                // to centre it in the gap below the header, exactly where it
                // sat when the header was still in flow.
                top: this.pullAtBottom
                  ? 0
                  : this.headerTotalVp() + Math.max(0, this.pullOffset / 2 - 16),
                bottom: this.pullAtBottom
                  ? Math.max(
                      this.bottomInset + 48,
                      -this.pullOffset / 2 - 16 + PULL_HINT_LIFT
                    )
                  : 0,
              })
              .hitTestBehavior(HitTestMode.None)
            }
          }
          .width('100%')
          .layoutWeight(1)
          .backgroundColor(this.bgColor())
        } else {
          Column() {
            Text(this.loadMissing ? t('reader_missing_article') : t('reader_loading_article')).fontFamily(this.appFont())
              .fontSize(this.fs(15))
              .fontColor(this.secondaryColor())
          }
          .width('100%')
          .layoutWeight(1)
          .justifyContent(FlexAlign.Center)
          .padding({ top: this.headerTotalVp() })
        }
      }
      .width('100%')
      .height('100%')
      .backgroundColor(this.bgColor())

      // Fixed status-bar backdrop, below the header overlay in z-order: it
      // never translates with the scroll, so once the header overlay is
      // pushed out the system status bar keeps a theme-tinted translucent
      // wash behind it instead of overlapping the raw article text.
      Column()
        .width('100%')
        .height(this.topInsetVp())
        .backgroundColor(this.statusScrimColor())

      // Scroll-linked header overlay. The WebView fills the full height and
      // its HTML pads the content from below this header, so the title keeps
      // its previous on-screen position; reading forward pushes the overlay
      // out of the screen, scrolling back slides it in. Solid background so
      // the text scrolling underneath never bleeds through; stays below the
      // image viewer and the "more" menu in z-order.
      // Embedded mode hides it: the host's outer navigation bar owns the
      // back/more actions, so they never scroll out of reach.
      if (!this.embedded) {
      Column() {
        Row() {
          this.readerNavButton($r('sys.symbol.chevron_backward'), { right: 8 }, (): void => {
            this.handleBack();
          }, t('common_back'), true)
          if (this.feedIconUrl.length > 0) {
            // 30% larger than the old 14vp (matches the article list).
            Image(this.feedIconUrl)
              .width(18)
              .height(18)
              .borderRadius(4)
              .margin({ right: 5 })
          } else {
            // Same footprint as a real icon: the old 24vp fallback looked
            // oversized next to the 15fp feed title.
            Image($r('app.media.app_icon'))
              .width(24)
              .height(24)
              .borderRadius(4)
              .margin({ right: 5 })
          }
          Text(this.article?.feedTitle ?? '').fontFamily(this.appFont())
            .fontSize(this.fs(15))
            .fontColor(this.secondaryColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
            .constraintSize({ maxWidth: 160 })
          if (this.dateText().length > 0) {
            Text('  ·  ' + this.dateText()).fontFamily(this.appFont())
              .fontSize(this.fs(15))
              .fontColor(this.secondaryColor())
          }
          Blank()
          this.readerNavButton($r('app.media.ic_more'), { left: 8 }, (): void => {
            this.setMoreMenuVisible(true);
          }, t('common_more'))
        }
        .width('100%')
      }
      .width('100%')
      .alignItems(HorizontalAlign.Start)
      .padding({ left: 12, right: 16, top: this.topInsetVp() + 14, bottom: 20 })
      .backgroundColor(this.bgColor())
      .translate({ y: -this.headerOffset })
      }

      // Full-screen image viewer / more menu are rendered via
      // bindContentCover below so their scrims cover the outer navigation bar.
      }
      .alignContent(Alignment.TopStart)
      .width('100%')
      .height('100%')
      // Same bottom-safe-area extension as the full-screen route: without it
      // the split column leaves the home-indicator strip uncovered, showing
      // the previous page. Route mode already expands on HdsNavDestination;
      // repeating it on the child is a no-op there.
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
      .bindContentCover(
        this.showMoreMenu || this.zoomImageUrl.length > 0,
        this.readerCover(),
        {
          backgroundColor: Color.Transparent,
          transition: TransitionEffect.OPACITY.animation({ duration: 220, curve: Curve.EaseInOut }),
          onWillDismiss: (action: DismissContentCoverAction) => {
            if (this.showMoreMenu) {
              this.setMoreMenuVisible(false);
            } else if (this.zoomImageUrl.length > 0) {
              this.zoomImageUrl = '';
            }
            action.dismiss();
          },
        },
      )
      .focusable(true)
      .defaultFocus(!this.embedded)
      .onKeyEventDispatch((event: KeyEvent): boolean => this.onReaderKeyEvent(event))
  }


  /** Base hue of the glass rim: the theme's light role — surface in light
   *  mode, text in dark mode. No literal colors, so every palette gets its
   *  own neutral highlight. */
  private haloRimBase(): string {
    // Light: the theme's white (on-primary) is the specular rim — the same
    // role the system material exposes for highlights; dark: the theme's
    // light text role. No hard-coded colors.
    return this.darkMode
      ? themeTextColor(this.themeIndex, this.darkMode)
      : themeOnPrimaryColor(false);
  }

  private haloShadowColor(): string {
    const base: string = this.darkMode
      ? themeBackgroundColor(this.themeIndex, this.darkMode)
      : themeTextColor(this.themeIndex, this.darkMode);
    return withAlpha(base, this.darkMode ? 0.50 : 0.055);
  }

  /** Reading-page nav button with the system title-bar look: the same 38vp
   *  surface circle, a crisp 1vp specular rim and a light drop shadow. The
   *  system 沉浸光感 material only renders inside a Navigation/NavDestination
   *  title bar, and this page keeps its scroll-linked floating header, so the
   *  rim is drawn from theme roles instead. No layout/interaction change. */
  @Builder
  readerNavButton(icon: Resource, marginValue: Margin, action: () => void, label: string,
    isSymbol: boolean = false) {
    Button() {
      if (isSymbol) {
        SymbolGlyph(icon)
          .fontSize(20)
          .fontColor([this.primaryColor()])
      } else {
        Image(icon)
          .width(19)
          .height(19)
          .fillColor(this.primaryColor())
      }
    }
    .type(ButtonType.Circle)
    .width(38)
    .height(38)
    // Slightly translucent surface: the system material's fill is a light
    // wash over the bar, not the opaque card color (matches its +6 luma).
    .backgroundColor(withAlpha(this.surfaceColor(), this.darkMode ? 0.75 : 0.45))
    // Crisp specular rim + light drop shadow: matches the system material
    // title-bar button (a thin white edge with a slight lift, no wide glow).
    // Colors come from theme roles via haloRimBase(), not literals.
    .border({
      width: 0.75,
      color: withAlpha(this.haloRimBase(), this.darkMode ? 0.60 : 0.95),
    })
    // The system material's shadow is a wide, soft drop shadow (mostly
    // below/right), not a tight halo: large radius with a low alpha.
    .shadow({
      radius: 28,
      color: this.haloShadowColor(),
      offsetX: 0,
      offsetY: 18,
    })
    .margin(marginValue)
    .accessibilityText(label)
    .onClick((): void => { action(); })
  }

  build() {
    if (this.embedded) {
      // Split view: rendered as a plain child of the article column.
      this.readerContent()
    } else {
      HdsNavDestination() {
        this.readerContent()
      }
      .onBackPressed(() => this.handleSystemBack())
      .hideTitleBar(true)
      .expandSafeArea([SafeAreaType.SYSTEM], [SafeAreaEdge.BOTTOM])
    }
  }
}
