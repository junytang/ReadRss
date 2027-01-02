import { Article } from '../model/Models';
import { ArticleImageConverter } from '../common/ArticleImageConverter';
import { FormatDate } from '../common/DateFormatUtil';
import { t } from '../common/I18n';
import { DESC_LONG, DESC_NONE, DESC_SHORT } from '../common/Constants';
import {
  uiFontSize, uiFont, themeReadTextColor, themeSecondaryColor, themeStarColor,
  themeSurfaceColor, themeTextColor, themeSelectedBgColor,
} from '../common/UiKit';

/**
 * Shared article-row layout used by BOTH the real article list
 * (ArticleListView.articleItem) and the Settings > Article List live preview.
 * A single implementation keeps the preview from drifting away from the list.
 *
 * All display settings are read from AppStorage (@StorageProp) so any change
 * applies live in both places without prop-drilling or stale @Builder values.
 */
@Component
export struct ArticleRowView {
  @Prop article: Article;
  // Live-array lookup by id. The row key is the id only (RowIdentity), so a
  // reused node's @Prop copy is frozen at the state of the last node build;
  // read/star display must therefore read the LIVE array element instead.
  // Undefined (id no longer in the live list: slide snapshot, preview) falls
  // back to the @Prop copy.
  liveArticleFor: (id: string) => Article | undefined = (id: string) => undefined;
  // Live feed-icon src; empty falls back to app_icon (matches real list).
  iconSrcFor: (feedId: string) => string = (feedId: string) => '';
  // Preview passes a fixed date label; the real list formats publishedAt.
  @Prop dateTextOverride: string = '';
  // Preview uses a placeholder thumbnail instead of article.imageUrl.
  @Prop preview: boolean = false;
  // Optional; when set, the row reacts to long press (real list only).
  onLongPress: () => void = () => {};
  // 2in1 mouse right-click: opens the same article menu as a long press.
  onSecondaryClick: () => void = () => {};

  // In-place re-render ticks: read/star changes (readStatusTick, bumped by
  // ReadStatusStore.publish), row reloads (rowsTick, bumped by setArticles)
  // and feed-icon resolution (feedIconTick, bumped by FeedIconCache) all
  // re-render the row node in place — no LazyForEach key change, so the node
  // behind the immersive frosted bar is never destroyed and rebuilt.
  @StorageProp('readStatusTick') readStatusTick: number = 0;
  @StorageProp('rowsTick') rowsTick: number = 0;
  @StorageProp('feedIconTick') feedIconTick: number = 0;

  // Read-only in the row; @StorageProp avoids a write-back notification.
  @StorageProp('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontScale') fontScale: number = 1;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('articleTitleFontSize') articleTitleFontSize: number = 17;
  @StorageProp('articleSummaryFontSize') articleSummaryFontSize: number = 15;
  @StorageProp('articleMetaFontSize') articleMetaFontSize: number = 13;
  @StorageProp('articleFontFamily') articleFontFamily: string = 'sans-serif';
  @StorageProp('articleDescLength') articleDescLength: number = DESC_SHORT;
  @StorageProp('showFeedIcon') showFeedIcon: boolean = true;
  @StorageProp('showFeedName') showFeedName: boolean = true;
  @StorageProp('showArticleImage') showArticleImage: boolean = true;
  // Pointer hover highlight (2in1 / tablet with trackpad or mouse). Stays
  // false on touch-only devices, where onHover never fires.
  @State hovered: boolean = false;

  private fs(size: number): number { return uiFontSize(size, this.fontScale); }

  private listFont(): string {
    return uiFont(this.fontDataTick, this.articleFontFamily);
  }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
  }

  private textColor(): string { return themeTextColor(this.themeIndex, this.darkMode); }
  private secondaryColor(): string { return themeSecondaryColor(this.themeIndex, this.darkMode); }
  private readColor(): string { return themeReadTextColor(this.themeIndex, this.darkMode); }
  private surfaceColor(): string { return themeSurfaceColor(this.themeIndex, this.darkMode); }
  private starColor(): string { return themeStarColor(this.themeIndex, this.darkMode); }

  // Cache-miss icons fall back to the raw network URL; syncLoad(true) on a
  // network source makes ArkUI download it synchronously on the main thread
  // during list layout, which freezes the app when the server is slow or
  // unreachable (APP_INPUT_BLOCK). Only local file/data sources may sync-load.
  private isRemoteIconSrc(src: string): boolean {
    return src.startsWith('http://') || src.startsWith('https://');
  }

  private live(): Article | undefined {
    return this.liveArticleFor(this.article.id);
  }

  /** Read state from the live array element; the @Prop copy is only a fallback
   *  (id not in the live list: slide snapshot / preview). */
  private isReadNow(): boolean {
    // Dependency anchor: ArkUI's minimal update only refreshes bindings that
    // READ the changed state variable during the previous render (收集依赖 —
    // arkts-state-management-introduce). Read state is a plain field no
    // observed variable tracks, so the tick reads here register every binding
    // that displays read state for re-evaluation on each mark/reload tick.
    // Without them the tick bumped nothing dirty and the rows never
    // re-rendered (滚动标记已读视觉完全失效). The guard is never true; it
    // keeps the reads inside the binding's evaluation path.
    if (this.readStatusTick + this.rowsTick < 0) {
      return false;
    }
    const current: Article | undefined = this.live();
    return current !== undefined ? current.isRead : this.article.isRead;
  }

  private isStarredNow(): boolean {
    // Same dependency anchor as isReadNow(): star flips bump readStatusTick
    // (store publish) and rowsTick (setLocalStarred), so both must be read
    // during binding evaluation for the star row/visibility to refresh.
    if (this.readStatusTick + this.rowsTick < 0) {
      return false;
    }
    const current: Article | undefined = this.live();
    return current !== undefined ? current.isStarred : this.article.isStarred;
  }

  private iconSrcNow(): string {
    // Same dependency anchor: icon resolution bumps feedIconTick, reloads
    // bump rowsTick.
    if (this.feedIconTick + this.rowsTick < 0) {
      return '';
    }
    return this.iconSrcFor(this.article.feedId);
  }

  // ---- Live content fields (@Prop fallback) ----
  // Content (title/summary/feedTitle/date/image) changes only through a
  // reload (setArticles bumps rowsTick: sync INSERT OR REPLACE, feedTitle
  // backfill), so each accessor anchors on rowsTick: the text bindings
  // re-evaluate on every reload and a reused same-id node never keeps stale
  // text until it scrolls out and recycles. The live element wins when the
  // id is still in the list; otherwise (slide snapshot / preview) the @Prop
  // copy is the source.

  private titleNow(): string {
    if (this.rowsTick < 0) {
      return '';
    }
    const current: Article | undefined = this.live();
    return current !== undefined ? current.title : this.article.title;
  }

  private summaryNow(): string {
    if (this.rowsTick < 0) {
      return '';
    }
    const current: Article | undefined = this.live();
    return current !== undefined ? current.summary : this.article.summary;
  }

  private feedTitleNow(): string {
    if (this.rowsTick < 0) {
      return '';
    }
    const current: Article | undefined = this.live();
    return current !== undefined ? current.feedTitle : this.article.feedTitle;
  }

  private imageUrlNow(): string {
    if (this.rowsTick < 0) {
      return '';
    }
    const current: Article | undefined = this.live();
    return current !== undefined ? current.imageUrl : this.article.imageUrl;
  }

  private publishedAtNow(): number {
    if (this.rowsTick < 0) {
      return 0;
    }
    const current: Article | undefined = this.live();
    return current !== undefined ? current.publishedAt : this.article.publishedAt;
  }

  private formatDate(timestamp: number): string {
    if (timestamp <= 0) {
      return '';
    }
    const date: Date = new Date(timestamp);
    const now: Date = new Date();
    const sameDay: boolean = date.getFullYear() === now.getFullYear() &&
      date.getMonth() === now.getMonth() &&
      date.getDate() === now.getDate();
    if (sameDay) {
      return FormatDate.formatDate(date, 'H:mm');
    }
    return t('date_month_day', date.getMonth() + 1, date.getDate());
  }

  private dateText(): string {
    return this.dateTextOverride.length > 0
      ? this.dateTextOverride : this.formatDate(this.publishedAtNow());
  }

  /** Spoken row summary: read/star state, title, feed and date. */
  private accessibilityLabel(): string {
    const state: string = this.isReadNow()
      ? (this.isStarredNow() ? t('article_read_starred') : t('article_read'))
      : (this.isStarredNow() ? t('article_unread_starred') : t('article_unread'));
    return t('article_row_a11y', state, this.titleNow(), this.feedTitleNow(), this.dateText());
  }

  build() {
    Column() {
      // Content row: text block + optional thumbnail (only this row is squeezed).
      Row() {
        Column() {
          Text(this.titleNow()).fontFamily(this.listFont())
            .fontSize(this.articleTitleFontSize * this.fontScale)
            .fontWeight(this.isReadNow() ? FontWeight.Normal : FontWeight.Medium)
            .fontColor(this.isReadNow() ? this.readColor() : this.textColor())
            .maxLines(2)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          // Summary length follows the "摘要长度" setting.
          if (this.articleDescLength !== DESC_NONE && this.summaryNow().length > 0) {
            Text(this.summaryNow()).fontFamily(this.listFont())
              .fontSize(this.articleSummaryFontSize * this.fontScale)
              .fontColor(this.isReadNow() ? this.readColor() : this.secondaryColor())
              .maxLines(this.articleDescLength === DESC_LONG ? 3 : 2)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .margin({ top: 6 * this.fontScale })
              .width('100%')
          }
        }
        .layoutWeight(1)
        .alignItems(HorizontalAlign.Start)

        // Optional thumbnail on the right.
        if (this.showArticleImage) {
          if (this.preview) {
            Image($r('app.media.app_icon'))
              .width(64).height(64).borderRadius(6)
              .objectFit(ImageFit.Cover).margin({ left: 10 })
              .syncLoad(true)
          } else if (this.imageUrlNow().length > 0) {
            // AVIF thumbnails are routed through the JPEG proxy (see
            // ArticleImageConverter.thumbnailUrl); other formats stay direct.
            Image(ArticleImageConverter.thumbnailUrl(this.imageUrlNow()))
              .width(64).height(64).borderRadius(6)
              .objectFit(ImageFit.Cover).margin({ left: 10 })
              .syncLoad(false)
              // Decode at the 64vp display size instead of the full origin
              // resolution: network thumbnails are often multi-megapixel.
              .autoResize(true)
          }
        }
      }
      .width('100%')

      // Full-width meta row so the date right-aligns with/without a thumbnail.
      Row() {
        if (this.showFeedIcon) {
          if (this.iconSrcNow().length > 0) {
            // 30% larger than the old 14vp so the source is easy to scan.
            Image(this.iconSrcNow())
              .width(18).height(18).borderRadius(4)
              .syncLoad(!this.isRemoteIconSrc(this.iconSrcNow()))
              .margin({ right: 5 })
          } else {
            Image($r('app.media.app_icon'))
              .width(24).height(24).borderRadius(4).syncLoad(true).margin({ right: 5 })
          }
        }
        if (this.showFeedName) {
          Text(this.feedTitleNow()).fontFamily(this.listFont())
            .fontSize(this.articleMetaFontSize * this.fontScale)
            .fontColor(this.isReadNow() ? this.readColor() : this.secondaryColor())
            .layoutWeight(1)
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        } else {
          Blank()
        }
        if (this.isStarredNow()) {
          // 30% larger than the old 12fp star.
          Text('★').fontFamily(this.appFont()).fontSize(this.fs(15.6)).fontColor(this.starColor())
            .margin({ right: 6 })
        }
        Text(this.dateText()).fontFamily(this.listFont())
          .fontSize(this.articleMetaFontSize * this.fontScale)
          .fontColor(this.isReadNow() ? this.readColor() : this.secondaryColor())
      }
      .width('100%')
      .margin({ top: 6 * this.fontScale })
    }
    .width('100%')
    .padding({
      left: 16, right: 16,
      top: 14 * this.fontScale, bottom: 14 * this.fontScale,
    })
    .backgroundColor(this.hovered ? themeSelectedBgColor(this.themeIndex, this.darkMode)
      : this.surfaceColor())
    .accessibilityGroup(true)
    .accessibilityText(this.accessibilityLabel())
    .onHover((isHover: boolean) => {
      if (this.hovered !== isHover) {
        this.hovered = isHover;
      }
    })
    .onMouse((event: MouseEvent) => {
      if (event.action === MouseAction.Press && event.button === MouseButton.Right) {
        this.onSecondaryClick();
      }
    })
    .gesture(LongPressGesture().onAction(() => this.onLongPress()))
  }
}
