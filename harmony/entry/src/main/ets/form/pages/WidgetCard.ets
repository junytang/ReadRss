let storage = new LocalStorage();

/** Params carried by a router action into EntryAbility (read by AppRouter). */
interface CardRouteParams {
  ry_route: string;
  ry_id?: string;
}

interface CardRouterAction {
  action: string;
  abilityName: string;
  params: CardRouteParams;
}

/**
 * Home-screen service card: unread count + the two newest unread articles.
 * Tapping an article opens the reader; tapping "sync" runs a sync in the app.
 * All text data is pushed as flat LocalStorage props by WidgetData.ets.
 */
@Entry(storage)
@Component
struct WidgetCard {
  @LocalStorageProp('unread') unread: number = 0;
  @LocalStorageProp('countText') countText: string = '';
  @LocalStorageProp('emptyText') emptyText: string = '';
  @LocalStorageProp('syncText') syncText: string = '';
  @LocalStorageProp('id0') id0: string = '';
  @LocalStorageProp('title0') title0: string = '';
  @LocalStorageProp('feed0') feed0: string = '';
  @LocalStorageProp('id1') id1: string = '';
  @LocalStorageProp('title1') title1: string = '';
  @LocalStorageProp('feed1') feed1: string = '';

  build() {
    Column() {
      Row() {
        Text('ReadRss')
          .fontSize(14)
          .fontWeight(FontWeight.Medium)
          .fontColor($r('sys.color.font_primary'))
        Blank()
        Text(this.countText)
          .fontSize(12)
          .fontColor($r('sys.color.brand'))
          .maxLines(1)
          .textOverflow({ overflow: TextOverflow.Ellipsis })
      }
      .width('100%')
      .alignItems(VerticalAlign.Center)

      if (this.id0.length > 0) {
        Column({ space: 8 }) {
          Column() {
            Text(this.title0)
              .fontSize(13)
              .fontColor($r('sys.color.font_primary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
            Text(this.feed0)
              .fontSize(10)
              .fontColor($r('sys.color.font_secondary'))
              .maxLines(1)
              .textOverflow({ overflow: TextOverflow.Ellipsis })
              .width('100%')
              .margin({ top: 2 })
          }
          .width('100%')
          .alignItems(HorizontalAlign.Start)
          .onClick(() => {
            const route: CardRouterAction = {
              action: 'router',
              abilityName: 'EntryAbility',
              params: { ry_route: 'article', ry_id: this.id0 },
            };
            postCardAction(this, route);
          })

          if (this.id1.length > 0) {
            Column() {
              Text(this.title1)
                .fontSize(13)
                .fontColor($r('sys.color.font_primary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
              Text(this.feed1)
                .fontSize(10)
                .fontColor($r('sys.color.font_secondary'))
                .maxLines(1)
                .textOverflow({ overflow: TextOverflow.Ellipsis })
                .width('100%')
                .margin({ top: 2 })
            }
            .width('100%')
            .alignItems(HorizontalAlign.Start)
            .onClick(() => {
              const route: CardRouterAction = {
                action: 'router',
                abilityName: 'EntryAbility',
                params: { ry_route: 'article', ry_id: this.id1 },
              };
              postCardAction(this, route);
            })
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
        .margin({ top: 10 })
        .layoutWeight(1)
      } else {
        Text(this.emptyText)
          .fontSize(13)
          .fontColor($r('sys.color.font_secondary'))
          .margin({ top: 12 })
          .layoutWeight(1)
      }

      Row() {
        Text(this.syncText)
          .fontSize(11)
          .fontColor($r('sys.color.font_secondary'))
          .padding({ top: 4, left: 8 })
          .onClick(() => {
            const route: CardRouterAction = {
              action: 'router',
              abilityName: 'EntryAbility',
              params: { ry_route: 'sync' },
            };
            postCardAction(this, route);
          })
        Blank()
      }
      .width('100%')
    }
    .width('100%')
    .height('100%')
    .alignItems(HorizontalAlign.Start)
    .padding({ left: 14, right: 14, top: 12, bottom: 10 })
    .backgroundColor($r('sys.color.comp_background_primary'))
    .borderRadius(16)
  }
}
