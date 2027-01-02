import { t } from '../common/I18n';
import { Feed, FeedGroup } from '../model/Models';
import { openAccounts } from '../common/NavigationService';
import { uiFontSize, uiFont, themeSurfaceColor, themeTextColor, themeSecondaryColor, themePrimaryColor, themeSelectedBgColor } from '../common/UiKit';
import { FeedIcon } from '../common/FeedIcon';
import { FILTER_ALL, FILTER_STARRED } from '../common/Constants';
import { readStatusStore } from '../rss/ReadStatusStore';
import { FeedListRow, buildFeedListRows } from '../model/FeedListRows';
import { FeedSyncState, feedSyncState } from '../rss/FeedSyncStatus';
import { DANGER_COLOR } from '../common/ThemePalette';
import { AccountType } from '../account/AccountModels';
import { accountTypeIcon } from '../common/AccountTypeArtwork';

/**
 * Subscription drawer panel. A controlled component: the parent
 * (ArticleListView) owns the feed/group/count data and the slide animation;
 * this view only renders the list and reports selections via callbacks.
 */
@Component
export struct FeedListView {
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('fontScale') uiFontScale: number = 1;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('bottomInset') bottomInset: number = 0;
  // Re-render badges as soon as a local status diff changes, without waiting
  // for the parent to re-read the DB (which only happens on flush/sync).
  @StorageProp('readStatusTick') readStatusTick: number = 0;
  // Banner count: published by ArticleListView.refreshCounts() and read on
  // every tick. The banner row is a ForEach keyed by this value, so a change
  // rebuilds just that item instead of the whole drawer.
  @StorageProp('drawerBannerTick') @Watch('onBannerDataChanged') bannerDataTick: number = 0;
  // Per-feed fetch state (local sync). Read through feedSyncState() when each
  // row builds; this tick is what makes the row rebuild when a feed settles.
  @StorageProp('feedSyncStateTick') feedSyncStateTick: number = 0;
  @State displayBannerCount: number = 0;

  private scroller: Scroller = new Scroller();
  // Three @Watch callbacks plus aboutToAppear can each schedule a 30ms
  // scroll-to-selection in one selection change. Coalesce into one trailing
  // timer and cancel it when the drawer closes.
  private scrollTimer: number = -1;

  // @Link (not @Prop): a @Prop deep-copies on parent reassignment, but this
  // ArkUI build does not reliably re-sync array props into an already-mounted
  // child — the drawer went stale after an edit-dialog save/unsubscribe until
  // it was closed and reopened (remount). @Link shares the parent's @State
  // reference, so listFeeds/refreshFeeds reassignments propagate live.
  @Link feeds: Feed[];
  @Link groups: FeedGroup[];
  @Prop @Watch('onSelectionChanged') currentFilter: string = FILTER_ALL;
  @Prop accountName: string = '';
  @Prop accountTypeLabel: string = '';
  @Prop accountType: AccountType = AccountType.LOCAL;
  @Prop bannerLabel: string = '';
  @Prop @Watch('onSelectionChanged') selectedFeedId: string = '';
  @Prop @Watch('onSelectionChanged') selectedGroupId: string = '';

  private scheduleScrollToSelection(): void {
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
    }
    this.scrollTimer = setTimeout(() => {
      this.scrollTimer = -1;
      this.scrollToSelection();
    }, 30);
  }

  onSelectionChanged(): void {
    // Re-scroll when filter/selection changes while the drawer is open.
    this.scheduleScrollToSelection();
  }

  onSelectFeed: (feedId: string) => void = () => {};
  onSelectGroup: (groupId: string) => void = () => {};
  onSelectGlobal: () => void = () => {};
  onClose: () => void = () => {};
  onEditFeed: (feed: Feed) => void = () => {};
  onAddFeed: () => void = () => {};

  aboutToAppear(): void {
    this.displayBannerCount = AppStorage.get<number>('drawerBannerCount') ?? 0;
    // Scroll the last-selected source/group into view when the drawer opens.
    this.scheduleScrollToSelection();
  }

  onBannerDataChanged(): void {
    this.displayBannerCount = AppStorage.get<number>('drawerBannerCount') ?? 0;
  }

  aboutToDisappear(): void {
    if (this.scrollTimer >= 0) {
      clearTimeout(this.scrollTimer);
      this.scrollTimer = -1;
    }
  }

  /** Locate the selected row in listRows and center it in the List. */
  private scrollToSelection(): void {
    const feed: string = this.selectedFeedId;
    const group: string = this.selectedGroupId;
    if (feed.length === 0 && group.length === 0) {
      return;
    }
    const rows: FeedListRow[] = this.listRows();
    let rowIndex: number = -1;
    for (let i: number = 0; i < rows.length; i++) {
      const row: FeedListRow = rows[i];
      if (feed.length > 0 && row.feed !== undefined && row.feed!.id === feed) {
        rowIndex = i;
        break;
      }
      if (group.length > 0 && row.groupId === group) {
        rowIndex = i;
        break;
      }
    }
    let index: number;
    if (rowIndex < 0) {
      // The selected feed/group does not exist under the current filter (e.g.
      // after switching starred/unread). Fall back to the top banner.
      index = 0;
    } else {
      // Two leading ListItems: banner + separator. No empty-state row when
      // feeds is non-empty (the only case a selection can exist).
      index = rowIndex + 2;
    }
    try {
      this.scroller.scrollToIndex(index, false, ScrollAlign.CENTER);
    } catch (error) {
      // Ignore: list may not have laid out yet.
    }
  }

  private fs(size: number): number { return uiFontSize(size, this.uiFontScale); }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
  }

  private surfaceColor(): string {
    return themeSurfaceColor(this.themeIndex, this.darkMode);
  }

  private textColor(): string {
    return themeTextColor(this.themeIndex, this.darkMode);
  }

  private secondaryColor(): string {
    return themeSecondaryColor(this.themeIndex, this.darkMode);
  }

  private selectedBg(): string {
    return themeSelectedBgColor(this.themeIndex, this.darkMode);
  }

  private primaryColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  private badgeCount(feed: Feed): number {
    // Badge = authoritative DB count + locally-pending diff delta, so it
    // updates the instant a row is marked (not after the 5s flush).
    const delta: number = this.currentFilter === FILTER_STARRED
      ? readStatusStore.starredDelta(feed.id)
      : readStatusStore.unreadDelta(feed.id, '', false);
    return Math.max(0, (this.currentFilter === FILTER_STARRED
      ? feed.starredCount : feed.unreadCount) + delta);
  }

  /**
   * Row projection delegates to the pure buildFeedListRows() (review fix
   * 1.6): the grouping pass was moved out of the component so it no longer
   * rescans the feed array per group on every build. The result is still a
   * fresh array — ForEach key semantics stay intact.
   */
  private listRows(): FeedListRow[] {
    const rows: FeedListRow[] = buildFeedListRows(this.feeds, this.groups);
    // ForEach reuses a node whose key is unchanged and does NOT re-run its
    // builder, so a feed row keyed only by id/title/group kept rendering the
    // badge it had at first build: after an imported source finished syncing
    // the spinner disappeared but the unread count never appeared until the
    // drawer was closed and reopened (fresh mount). Carry the mutable display
    // state in the key — same pattern as articleRowKey — so a settled sync
    // state or a changed unread/starred badge rebuilds its own row in place.
    for (const row of rows) {
      if (row.feed !== undefined) {
        const feed: Feed = row.feed;
        const hasError: number = (feed.lastError ?? '').length > 0 ? 1 : 0;
        row.key = `${row.key}:${this.badgeCount(feed)}:${feedSyncState(feed.id)}:${hasError}:`
          + `${feed.paused === true ? 1 : 0}`;
      }
    }
    return rows;
  }

  private isSelected(feedId: string, groupId: string): boolean {
    if (feedId.length > 0) {
      return this.selectedFeedId === feedId;
    }
    if (groupId.length > 0) {
      return this.selectedGroupId === groupId;
    }
    return this.selectedFeedId.length === 0 && this.selectedGroupId.length === 0;
  }

  @Builder
  header(): void {
    Row() {
      // Protocol icon, mirroring the account list rows.
      Image(accountTypeIcon(this.accountType))
        .width(30).height(30)
        .fillColor(this.primaryColor())
        .margin({ right: 10 })
      Column() {
        Text(this.accountName.length > 0 ? this.accountName : t('feed_list_fallback_title'))
          .fontFamily(this.appFont())
          .fontSize(this.fs(18))
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textColor())
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
        Text(this.accountTypeLabel)
          .fontFamily(this.appFont())
          .fontSize(this.fs(12))
          .fontColor(this.secondaryColor())
          .margin({ top: 2 })
      }
      .alignItems(HorizontalAlign.Start)
      .layoutWeight(1)
      .onClick(() => openAccounts())

      // Add-subscription entry. Both header actions use matched vector icons
      // (same 24dp viewBox, same 14dp ink box) in identical 28vp tappable
      // boxes — text glyphs ("＋" is fullwidth, "✕" is narrow) rendered at
      // visibly different sizes and could not be made to look even.
      Row() {
        Image($r('app.media.ic_add'))
          .width(20)
          .height(20)
          .fillColor(this.secondaryColor())
      }
      .width(28)
      .height(28)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .margin({ right: 6 })
      .accessibilityText(t('feed_subscribe_title'))
      .onClick(() => this.onAddFeed())

      Row() {
        Image($r('app.media.ic_close'))
          .width(20)
          .height(20)
          .fillColor(this.secondaryColor())
      }
      .width(28)
      .height(28)
      .justifyContent(FlexAlign.Center)
      .alignItems(VerticalAlign.Center)
      .accessibilityText(t('feed_list_close_a11y'))
      .onClick(() => this.onClose())
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 10, bottom: 10 })
  }

  /** Shared badge so the banner count and per-feed counts use identical
   *  styling and margins — with the same parent right padding (16vp) their
   *  right edges land on the same vertical line. */
  @Builder
  countBadge(count: number, leadingGap: number): void {
    if (count > 0) {
      Text(`${count}`).fontFamily(this.appFont())
        .fontSize(this.fs(12))
        .fontColor(this.textColor())
        .backgroundColor(this.surfaceColor())
        .borderRadius(10)
        .padding({ left: 7, right: 7, top: 2, bottom: 2 })
        .margin({ left: leadingGap })
    }
  }

  @Builder
  banner(count: number): void {
    Row() {
      Text(this.bannerLabel).fontFamily(this.appFont())
        .fontSize(this.fs(17))
        .fontWeight(FontWeight.Medium)
        .fontColor(this.textColor())
        .layoutWeight(1)
      this.countBadge(count, 0)
    }
    .width('100%')
    .padding({ left: 16, right: 16, top: 14, bottom: 14 })
    .backgroundColor(this.isSelected('', '') ? this.selectedBg() : Color.Transparent)
    .onClick(() => this.onSelectGlobal())
  }

  @Builder
  groupHeader(name: string, groupId: string): void {
    Row() {
      Text(name).fontFamily(this.appFont())
        .fontSize(this.fs(13))
        .fontWeight(FontWeight.Medium)
        .fontColor(this.textColor())
        .layoutWeight(1)
    }
    .width('100%')
    .height(44)
    .padding({ left: 16, right: 16 })
    .backgroundColor(groupId.length > 0 && this.selectedGroupId === groupId
      ? this.selectedBg() : Color.Transparent)
    .onClick(() => {
      if (groupId.length > 0) {
        this.onSelectGroup(groupId);
      }
    })
  }

  @Builder
  feedIcon(feed: Feed): void {
    if (FeedIcon.src(feed.iconUrl).length > 0) {
      Image(FeedIcon.src(feed.iconUrl))
        .width(20).height(20).borderRadius(4).margin({ right: 8 })
    } else {
      Image($r('app.media.app_icon'))
        .width(20).height(20).borderRadius(4).margin({ right: 8 })
    }
  }

  /** Icon-only edit button shown by a feed row swipe. Mirrors the article
   *  list's swipeActionButton: fixed 52x52 circle, soft selected background,
   *  22px primary-colored icon. */
  @Builder
  editAction(feed: Feed): void {
    Row() {
      SymbolGlyph($r('sys.symbol.square_and_pencil'))
        .fontSize(20)
        .fontColor([this.primaryColor()])
    }
    .width(40)
    .height(40)
    .justifyContent(FlexAlign.Center)
    .alignItems(VerticalAlign.Center)
    .margin({ left: 8, right: 8 })
    .backgroundColor(this.selectedBg())
    .borderRadius(26)
    .accessibilityText(t('feed_list_edit_a11y', feed.title))
    .onClick(() => this.onEditFeed(feed))
  }

  /** Trailing per-feed fetch indicator: spinner while fetching, "paused"
   *  label for suspended feeds, red "!" when the last fetch failed (the error
   *  is persisted on the feed row, so the mark survives a restart). */
  @Builder
  feedSyncIndicator(feed: Feed): void {
    if (this.feedSyncStateTick >= 0 && feedSyncState(feed.id) === FeedSyncState.Loading) {
      LoadingProgress()
        .width(16)
        .height(16)
        .color(this.secondaryColor())
        .margin({ left: 6 })
    } else if (feed.paused === true) {
      Text(t('feed_paused_badge'))
        .fontFamily(this.appFont())
        .fontSize(this.fs(11))
        .fontColor(this.secondaryColor())
        .margin({ left: 6 })
    } else if (feedSyncState(feed.id) === FeedSyncState.Failed || (feed.lastError ?? '').length > 0) {
      Text('!')
        .fontFamily(this.appFont())
        .fontSize(this.fs(11))
        .fontWeight(FontWeight.Bold)
        .fontColor(DANGER_COLOR)
        .textAlign(TextAlign.Center)
        .width(16)
        .height(16)
        .borderRadius(8)
        .backgroundColor(this.selectedBg())
        .margin({ left: 6 })
    }
  }

  @Builder
  listRowItem(row: FeedListRow): void {
    if (row.feed !== undefined) {
      ListItem() {
        Row() {
          this.feedIcon(row.feed!)
          Text(row.feed!.title).fontFamily(this.appFont())
            .fontSize(this.fs(15))
            .fontColor(this.textColor())
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          this.countBadge(this.badgeCount(row.feed!), 6)
          this.feedSyncIndicator(row.feed!)
        }
        .width('100%')
        .height(44)
        .padding({ left: 28, right: 16 })
        .backgroundColor(this.isSelected(row.feed!.id, '') ? this.selectedBg() : Color.Transparent)
      }
      .onClick(() => this.onSelectFeed(row.feed!.id))
      .swipeAction({
        end: {
          builder: () => { this.editAction(row.feed!); },
        },
      })
    } else {
      ListItem() {
        this.groupHeader(row.groupName ?? '', row.groupId ?? '')
      }
    }
  }

  build() {
    Column() {
      this.header()

      List({ scroller: this.scroller }) {
        // Data-driven so the badge rebuilds when the count changes. A static
        // ListItem is cached by ArkUI and kept the first account's number.
        ForEach([this.displayBannerCount], (count: number): void => {
          ListItem() {
            this.banner(count)
          }
        }, (count: number): string => `banner-${count}`)
        ListItem() {
          Row().width('100%').height(12)
        }
        if (this.feeds.length === 0) {
          ListItem() {
            Text(this.currentFilter === FILTER_ALL ? t('list_empty_no_feeds') : t('feed_list_empty_filter'))
              .fontFamily(this.appFont())
              .fontSize(this.fs(13))
              .fontColor(this.secondaryColor())
              .margin({ left: 16, top: 10 })
          }
        }
        ForEach(this.listRows(), (row: FeedListRow) => {
          this.listRowItem(row)
        }, (row: FeedListRow) => row.key)
        // Generous trailing spacer as a real ListItem. A fixed, sufficient
        // height avoids depending on List layoutWeight/padding math, which can
        // leave the last row flush against the screen bottom.
        ListItem() {
          Row().width('100%').height(72 + this.bottomInset)
        }
      }
      .width('100%')
      .layoutWeight(1)
    }
    .width('100%')
    .height('100%')
    .backgroundColor(this.surfaceColor())
  }
}
