import { AccountType } from '../account/AccountModels';
import { accountRepository } from '../account/AccountRepository';
import { Feed, FeedGroup } from '../model/Models';
import { rssRepository } from '../rss/RssRepository';
import { FeedAuthInputs, loadFeedSecrets, MAX_CUSTOM_HEADERS_CHARS } from '../rss/FeedAuth';
import { FormatDate } from '../common/DateFormatUtil';

import { FeedIcon } from '../common/FeedIcon';
import { t } from '../common/I18n';
import { ToastUtil } from '../common/ToastUtil';
import { GroupPickerView, GroupPickerOption } from './GroupPickerView';
import { ConfirmDialogView } from './ConfirmDialogView';
import {
  SCRIM_COLOR, DANGER_COLOR,
} from '../common/ThemePalette';
import { uiFontSize, uiFont, themePrimaryColor, themeSecondaryColor, themeSurfaceColor, themeTextColor, dialogFailMessage } from '../common/UiKit';

/** Local "YYYY-MM-DD HH:mm" timestamp for the sync status line, formatted by
 *  the FormatDate helper reused from HarmonyOS_Samples/sample_in_harmonyos. */
export function formatFeedSyncTime(ms: number): string {
  try {
    return FormatDate.formatDate(new Date(ms), 'YYYY-MM-DD HH:mm');
  } catch (error) {
    return '';
  }
}

/** Centered "edit subscription" dialog: feed identity header, rename input,
 *  single-choice group list (GroupPickerView), advanced per-feed settings
 *  (pause / quiet / retention / HTTP auth / custom headers), unsubscribe and
 *  save actions. Mirrors CenterMenuView's scrim/centering/transition pattern.
 *  The host mounts it conditionally inside animateTo(); onClose/onSaved/
 *  onDeleted must clear the mounting state (wrapped in animateTo too) so the
 *  exit transition runs. */
@Component
export struct FeedEditDialog {
  feed: Feed = {
    id: '', title: '', url: '', groupId: '', iconUrl: '',
    sortOrder: 0, unreadCount: 0, starredCount: 0,
  };
  groups: FeedGroup[] = [];
  onSaved: () => void = () => {};
  onDeleted: () => void = () => {};
  onClose: () => void = () => {};
  @State title: string = '';
  @State selectedGroupId: string = '';
  @State saving: boolean = false;
  @State deleting: boolean = false;
  @State confirmingUnsubscribe: boolean = false;
  // Advanced per-feed settings.
  @State paused: boolean = false;
  @State quiet: boolean = false;
  @State keepLimitText: string = '';
  @State httpUser: string = '';
  @State httpPassword: string = '';
  @State headersText: string = '';
  @State isLocalAccount: boolean = true;
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('fontScale') uiFontScale: number = 1;

  aboutToAppear(): void {
    this.title = this.feed.title;
    this.selectedGroupId = this.feed.groupId;
    this.paused = this.feed.paused === true;
    this.quiet = this.feed.quiet === true;
    const limit: number = this.feed.keepLimit ?? 0;
    this.keepLimitText = limit > 0 ? `${limit}` : '';
    this.httpUser = this.feed.httpUser ?? '';
    const secrets: FeedAuthInputs = loadFeedSecrets(this.feed.id, this.feed);
    this.httpPassword = secrets.password;
    this.headersText = secrets.headersText;
    accountRepository.active().then((account) => {
      this.isLocalAccount = account === undefined || account.type === AccountType.LOCAL;
    }).catch(() => {
      // Keep the local default; the dialog is hosted under the active account.
    });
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

  private primaryColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  private syncTimeLabel(): string {
    const syncedAt: number = this.feed.lastSyncedAt ?? 0;
    if (syncedAt <= 0) {
      return t('feed_sync_never');
    }
    return t('feed_sync_info', formatFeedSyncTime(syncedAt));
  }

  private parsedKeepLimit(): number {
    const raw: string = this.keepLimitText.trim();
    if (raw.length === 0) {
      return 0;
    }
    const parsed: number = Number.parseInt(raw, 10);
    if (Number.isNaN(parsed) || parsed < 0) {
      return 0;
    }
    return Math.min(10000, parsed);
  }

  /** "未分组" entry for a feed that currently sits outside every group — its
   *  groupId keeps the feed's own value so selecting it is a no-op move.
   *  Feeds already in a group only get real groups as targets: moving to an
   *  empty groupId would build broken GReader/Miniflux move requests. */
  private ungroupedOption(): GroupPickerOption | undefined {
    const inGroup: boolean = this.groups.some((group: FeedGroup): boolean => group.id === this.feed.groupId);
    return inGroup ? undefined : { key: 'g:ungrouped', name: t('feed_ungrouped'), groupId: this.feed.groupId };
  }

  private async save(): Promise<void> {
    if (this.saving || this.deleting) {
      return;
    }
    const name: string = this.title.trim();
    if (name.length === 0) {
      ToastUtil.show(this.getUIContext(), t('feed_name_required'));
      return;
    }
    if (this.headersText.length > MAX_CUSTOM_HEADERS_CHARS) {
      ToastUtil.show(this.getUIContext(), t('error_credential_too_long'));
      return;
    }
    this.saving = true;
    try {
      await rssRepository.updateFeed(this.feed.id, name, this.selectedGroupId);
      await rssRepository.updateFeedSettings(
        this.feed.id,
        this.isLocalAccount && this.paused,
        this.quiet,
        this.parsedKeepLimit(),
        this.httpUser,
        this.httpPassword,
        this.headersText
      );
      ToastUtil.show(this.getUIContext(), t('feed_edit_saved'));
      this.onSaved();
    } catch (error) {
      ToastUtil.show(this.getUIContext(), dialogFailMessage(t('feed_edit_save_failed_prefix'), error as Error));
    } finally {
      this.saving = false;
    }
  }

  private async unsubscribe(): Promise<void> {
    if (this.saving || this.deleting) {
      return;
    }
    this.deleting = true;
    try {
      await rssRepository.removeFeed(this.feed.id);
      ToastUtil.show(this.getUIContext(), t('feed_edit_unsubscribed'));
      this.onDeleted();
    } catch (error) {
      ToastUtil.show(this.getUIContext(), dialogFailMessage(t('feed_edit_unsubscribe_failed_prefix'), error as Error));
    } finally {
      this.deleting = false;
    }
  }

  /** Second confirmation for the destructive unsubscribe. Mount/unmount the
   *  confirm layer inside animateTo so its .transition() runs for BOTH enter
   *  and exit — same mounting contract the host applies to this dialog. */
  private setConfirmingUnsubscribe(visible: boolean): void {
    this.getUIContext().animateTo({ duration: 220, curve: Curve.EaseInOut }, () => {
      this.confirmingUnsubscribe = visible;
    });
  }

  @Builder
  sectionLabel(text: string): void {
    Text(text).fontFamily(this.appFont())
      .fontSize(this.fs(14))
      .fontColor(this.secondaryColor())
      .margin({ top: 14, bottom: 4 })
      .alignSelf(ItemAlign.Start)
  }

  @Builder
  dialogCard(): void {
    Column() {
      Row({ space: 12 }) {
        if (FeedIcon.src(this.feed.iconUrl).length > 0) {
          Image(FeedIcon.src(this.feed.iconUrl))
            .width(28).height(28).borderRadius(6)
        } else {
          Image($r('app.media.app_icon'))
            .width(28).height(28).borderRadius(6)
        }
        Column({ space: 2 }) {
          Text(this.feed.title).fontFamily(this.appFont())
            .fontSize(this.fs(15))
            .fontWeight(FontWeight.Medium)
            .fontColor(this.textColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
          Text(this.feed.url).fontFamily(this.appFont())
            .fontSize(this.fs(13))
            .fontColor(this.secondaryColor())
            .maxLines(1)
            .textOverflow({ overflow: TextOverflow.Ellipsis })
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
      Text('✕').fontFamily(this.appFont())
        .fontSize(this.fs(18))
        .fontColor(this.secondaryColor())
        .padding({ left: 4, right: 4 })
        .onClick(() => { this.onClose(); })
      }
      .width('100%')

      Scroll() {
        Column() {
          Text(t('feed_edit_rename')).fontFamily(this.appFont())
            .fontSize(this.fs(14))
            .fontColor(this.secondaryColor())
            .margin({ top: 12, bottom: 4 })
            .alignSelf(ItemAlign.Start)

          TextInput({ text: this.title, placeholder: t('feed_edit_name_placeholder') })
            .width('100%')
            .height(46)
            .margin({ top: 0 })
            .fontSize(this.fs(15))
            .fontFamily(this.appFont())
            .backgroundColor(this.surfaceColor())
            .fontColor(this.textColor())
            .placeholderColor(this.secondaryColor())
            .placeholderFont({ size: this.fs(15) })
            .caretColor(this.primaryColor())
            .onChange((value: string) => {
              this.title = value;
            })

          this.sectionLabel(t('feed_group'))

          GroupPickerView({
            groups: this.groups,
            destFeed: this.feed,
            extraOption: this.ungroupedOption(),
            selectedGroupId: this.selectedGroupId,
          })

          // Persisted sync status: survives restarts (last_error / last_synced_at).
          Row() {
            Text(this.syncTimeLabel()).fontFamily(this.appFont())
              .fontSize(this.fs(12))
              .fontColor(this.secondaryColor())
              .layoutWeight(1)
          }
          .width('100%')
          .margin({ top: 12 })
          if ((this.feed.lastError ?? '').length > 0) {
            Text(t('feed_last_error', this.feed.lastError ?? '')).fontFamily(this.appFont())
              .fontSize(this.fs(12))
              .fontColor(DANGER_COLOR)
              .margin({ top: 4 })
              .alignSelf(ItemAlign.Start)
          }

          this.sectionLabel(t('feed_edit_advanced'))

          if (this.isLocalAccount) {
            Row() {
              Column({ space: 2 }) {
                Text(t('feed_paused')).fontFamily(this.appFont())
                  .fontSize(this.fs(14))
                  .fontColor(this.textColor())
                Text(t('feed_paused_desc')).fontFamily(this.appFont())
                  .fontSize(this.fs(11))
                  .fontColor(this.secondaryColor())
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Toggle({ isOn: this.paused, type: ToggleType.Switch })
                .selectedColor(this.primaryColor())
                .switchPointColor('#FFFFFF')
                .onChange((checked: boolean) => {
                  this.paused = checked;
                })
            }
            .width('100%')
            .padding({ top: 10, bottom: 4 })
          }
          if (this.isLocalAccount) {
            Row() {
              Column({ space: 2 }) {
                Text(t('feed_quiet')).fontFamily(this.appFont())
                  .fontSize(this.fs(14))
                  .fontColor(this.textColor())
                Text(t('feed_quiet_desc')).fontFamily(this.appFont())
                  .fontSize(this.fs(11))
                  .fontColor(this.secondaryColor())
              }
              .alignItems(HorizontalAlign.Start)
              .layoutWeight(1)
              Toggle({ isOn: this.quiet, type: ToggleType.Switch })
                .selectedColor(this.primaryColor())
                .switchPointColor('#FFFFFF')
                .onChange((checked: boolean) => {
                  this.quiet = checked;
                })
            }
            .width('100%')
            .padding({ top: 10, bottom: 4 })
          }

          Text(t('feed_keep_limit')).fontFamily(this.appFont())
            .fontSize(this.fs(14))
            .fontColor(this.textColor())
            .margin({ top: 8 })
            .alignSelf(ItemAlign.Start)
          TextInput({ text: this.keepLimitText, placeholder: t('feed_keep_limit_placeholder') })
            .width('100%')
            .height(42)
            .type(InputType.Number)
            .fontSize(this.fs(14))
            .fontFamily(this.appFont())
            .backgroundColor(this.surfaceColor())
            .fontColor(this.textColor())
            .placeholderColor(this.secondaryColor())
            .placeholderFont({ size: this.fs(14) })
            .caretColor(this.primaryColor())
            .onChange((value: string) => {
              this.keepLimitText = value;
            })
          Text(t('feed_keep_limit_desc')).fontFamily(this.appFont())
            .fontSize(this.fs(11))
            .fontColor(this.secondaryColor())
            .margin({ top: 3 })
            .alignSelf(ItemAlign.Start)

          if (this.isLocalAccount) {
            this.sectionLabel(t('feed_auth_section'))
            TextInput({ text: this.httpUser, placeholder: t('feed_http_user') })
              .width('100%')
              .height(42)
              .fontSize(this.fs(14))
              .fontFamily(this.appFont())
              .backgroundColor(this.surfaceColor())
              .fontColor(this.textColor())
              .placeholderColor(this.secondaryColor())
              .placeholderFont({ size: this.fs(14) })
              .caretColor(this.primaryColor())
              .onChange((value: string) => {
                this.httpUser = value;
              })
            TextInput({ text: this.httpPassword, placeholder: t('feed_http_password') })
              .width('100%')
              .height(42)
              .margin({ top: 8 })
              .type(InputType.Password)
              .fontSize(this.fs(14))
              .fontFamily(this.appFont())
              .backgroundColor(this.surfaceColor())
              .fontColor(this.textColor())
              .placeholderColor(this.secondaryColor())
              .placeholderFont({ size: this.fs(14) })
              .caretColor(this.primaryColor())
              .onChange((value: string) => {
                this.httpPassword = value;
              })
            Text(t('feed_headers')).fontFamily(this.appFont())
              .fontSize(this.fs(14))
              .fontColor(this.textColor())
              .margin({ top: 10, bottom: 4 })
              .alignSelf(ItemAlign.Start)
            TextArea({ text: this.headersText, placeholder: t('feed_headers_placeholder') })
              .width('100%')
              .height(76)
              .fontSize(this.fs(13))
              .fontFamily(this.appFont())
              .backgroundColor(this.surfaceColor())
              .fontColor(this.textColor())
              .placeholderColor(this.secondaryColor())
              .caretColor(this.primaryColor())
              .onChange((value: string) => {
                this.headersText = value;
              })
            Text(t('feed_edit_local_advanced_note')).fontFamily(this.appFont())
              .fontSize(this.fs(11))
              .fontColor(this.secondaryColor())
              .margin({ top: 4 })
              .alignSelf(ItemAlign.Start)
          }
        }
        .width('100%')
        .alignItems(HorizontalAlign.Start)
      }
      .width('100%')
      .scrollBar(BarState.Auto)
      .constraintSize({ maxHeight: 360 })

      Row({ space: 12 }) {
        Button(t('feed_edit_unsubscribe'), { type: ButtonType.Normal })
          .fontFamily(this.appFont())
          .fontSize(this.fs(15))
          .fontColor(DANGER_COLOR)
          .backgroundColor(Color.Transparent)
          .borderRadius(12)
          .height(42)
          .layoutWeight(1)
          .enabled(!this.saving && !this.deleting)
          .onClick(() => {
            // Destructive: ask for a second confirmation before removing.
            this.setConfirmingUnsubscribe(true);
          })
        Button(t('common_save'), { type: ButtonType.Normal })
          .fontFamily(this.appFont())
          .fontSize(this.fs(15))
          .fontColor(Color.White)
          .backgroundColor(this.primaryColor())
          .borderRadius(12)
          .height(42)
          .layoutWeight(1)
          .enabled(!this.saving && !this.deleting)
          .onClick(() => {
            this.save();
          })
      }
      .width('100%')
      .margin({ top: 12 })
    }
    .width('82%')
    .padding(16)
    .backgroundColor(this.surfaceColor())
    .borderRadius(16)
    // Host stacks fill the physical screen (immersive), so no inset offset.
    // Only .transition() (no .animation()): the host mounts/unmounts this card
    // inside animateTo(), which supplies the animation for BOTH enter and
    // exit. Adding .animation() here would double the enter animation.
    .transition(TransitionEffect.OPACITY.combine(TransitionEffect.scale({ x: 0.92, y: 0.92 })))
  }

  build() {
    Stack() {
      Column()
        .width('100%')
        .height('100%')
        .backgroundColor(SCRIM_COLOR)
        .transition(TransitionEffect.OPACITY)
        .animation({ duration: 220, curve: Curve.EaseInOut })
        .onClick(() => { this.onClose(); })

      this.dialogCard()

      if (this.confirmingUnsubscribe) {
        ConfirmDialogView({
          title: t('feed_edit_unsubscribe'),
          description: t('feed_edit_unsubscribe_confirm', this.feed.title),
          confirmLabel: t('common_confirm'),
          onCancel: () => { this.setConfirmingUnsubscribe(false); },
          onConfirm: () => {
            this.setConfirmingUnsubscribe(false);
            this.unsubscribe();
          },
          onScrimClick: () => { this.setConfirmingUnsubscribe(false); },
        })
      }
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
  }
}
