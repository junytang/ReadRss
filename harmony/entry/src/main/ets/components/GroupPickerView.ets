import { Feed, FeedGroup } from '../model/Models';
import { rssRepository } from '../rss/RssRepository';

import { ToastUtil } from '../common/ToastUtil';
import { t } from '../common/I18n';
import {
  uiFontSize, uiFont, dialogFailMessage, themePrimaryColor, themeSecondaryColor,
  themeSelectedBgColor, themeSurfaceColor, themeTextColor,
} from '../common/UiKit';

/** One selectable row of the group list. `groupId` is the value handed back
 *  to the host through the selectedGroupId link. */
export interface GroupPickerOption {
  key: string;
  name: string;
  groupId: string;
}

/** Scrollable single-choice group list shared by the feed edit and subscribe
 *  dialogs: a "新建分类" entry that flips into an inline name input on tap,
 *  then one row per group with a selection dot. Creating a group selects it
 *  immediately (Android addGroup → selectedGroup parity). */
@Component
export struct GroupPickerView {
  groups: FeedGroup[] = [];
  /** Feed being edited — GReader builds its create-category request from it.
   *  undefined when subscribing (no feed exists yet); the label then
   *  materializes server-side on first assignment. */
  destFeed: Feed | undefined = undefined;
  /** Optional trailing entry (the edit dialog's 未分组 placeholder whose
   *  groupId keeps the feed's own value so selecting it is a no-op move). */
  extraOption: GroupPickerOption | undefined = undefined;
  @Link selectedGroupId: string;
  @State groupList: FeedGroup[] = [];
  @State creatingGroup: boolean = false;
  @State newGroupName: string = '';
  @State creating: boolean = false;
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('fontScale') uiFontScale: number = 1;

  aboutToAppear(): void {
    // Own copy so a group created inside this picker can be appended without
    // mutating the host's array (ArkTS V1 prop mutation won't re-render).
    this.groupList = this.groups.slice();
  }

  private fs(size: number): number { return uiFontSize(size, this.uiFontScale); }

  private appFont(): string {
    return uiFont(this.fontDataTick, this.systemFontFamily);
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

  private selectedBg(): string {
    return themeSelectedBgColor(this.themeIndex, this.darkMode);
  }

  private primaryColor(): string {
    return themePrimaryColor(this.themeIndex, this.darkMode);
  }

  private groupOptions(): GroupPickerOption[] {
    const options: GroupPickerOption[] = this.groupList.map((group: FeedGroup): GroupPickerOption => {
      return { key: `g:${group.id}`, name: group.name, groupId: group.id };
    });
    if (this.extraOption !== undefined) {
      options.push(this.extraOption);
    }
    return options;
  }

  /** Create the group on the server, append it to the local list and select
   *  it — mirroring Android's addNewGroup → selectedGroup sequence. The feed
   *  is actually moved into it by the host's save/subscribe action. */
  private async confirmNewGroup(): Promise<void> {
    if (this.creating) {
      return;
    }
    const name: string = this.newGroupName.trim();
    if (name.length === 0) {
      ToastUtil.show(this.getUIContext(), t('feed_name_required'));
      return;
    }
    this.creating = true;
    try {
      const group: FeedGroup = await rssRepository.addGroup(name, this.destFeed);
      this.groupList = this.groupList.concat([group]);
      this.selectedGroupId = group.id;
      this.creatingGroup = false;
      this.newGroupName = '';
    } catch (error) {
      ToastUtil.show(this.getUIContext(), dialogFailMessage(t('group_create_failed_prefix'), error as Error));
    } finally {
      this.creating = false;
    }
  }

  /** First row of the list: a "create group" entry that flips into an inline
   *  TextInput on tap (Android uses a separate TextFieldDialog with the same
   *  create-then-select behavior). */
  @Builder
  addNewGroupRow(): void {
    Row({ space: 8 }) {
      Text('+').fontFamily(this.appFont())
        .fontSize(this.fs(16))
        .fontWeight(FontWeight.Medium)
        .fontColor(this.primaryColor())
      Text(t('group_new')).fontFamily(this.appFont())
        .fontSize(this.fs(15))
        .fontColor(this.primaryColor())
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 11, bottom: 11 })
    .borderRadius(12)
    .backgroundColor(Color.Transparent)
    .onClick(() => {
      this.newGroupName = '';
      this.creatingGroup = true;
    })
  }

  /** Inline replacement of the "create group" row: name input + confirm. */
  @Builder
  newGroupInputRow(): void {
    Row({ space: 8 }) {
      TextInput({ text: this.newGroupName, placeholder: t('group_name_placeholder') })
        .layoutWeight(1)
        .height(40)
        .fontSize(this.fs(15))
        .fontFamily(this.appFont())
        .backgroundColor(this.surfaceColor())
        .fontColor(this.textColor())
        .placeholderColor(this.secondaryColor())
        .placeholderFont({ size: this.fs(14) })
        .caretColor(this.primaryColor())
        .enterKeyType(EnterKeyType.Done)
        .onChange((value: string) => {
          this.newGroupName = value;
        })
        .onSubmit(() => {
          this.confirmNewGroup();
        })
      Button(t('group_confirm'), { type: ButtonType.Normal })
        .fontFamily(this.appFont())
        .fontSize(this.fs(14))
        .fontColor(Color.White)
        .backgroundColor(this.primaryColor())
        .borderRadius(8)
        .height(30)
        .enabled(!this.creating)
        .onClick(() => {
          this.confirmNewGroup();
        })
    }
    .width('100%')
  }

  @Builder
  groupOptionRow(option: GroupPickerOption): void {
    Row() {
      Text(option.name).fontFamily(this.appFont())
        .fontSize(this.fs(15))
        .fontColor(this.textColor())
        .layoutWeight(1)
        .maxLines(1)
        .textOverflow({ overflow: TextOverflow.Ellipsis })
      if (this.selectedGroupId === option.groupId) {
        Row()
          .width(18)
          .height(18)
          .borderRadius(9)
          .backgroundColor(this.primaryColor())
      }
    }
    .width('100%')
    .padding({ left: 12, right: 12, top: 11, bottom: 11 })
    .borderRadius(12)
    .backgroundColor(this.selectedGroupId === option.groupId ? this.selectedBg() : Color.Transparent)
    .onClick(() => {
      this.selectedGroupId = option.groupId;
    })
  }

  build() {
    Scroll() {
      Column() {
        if (this.creatingGroup) {
          this.newGroupInputRow()
        } else {
          this.addNewGroupRow()
        }
        ForEach(this.groupOptions(), (option: GroupPickerOption) => {
          this.groupOptionRow(option)
        }, (option: GroupPickerOption): string => {
          return `${option.key}-${option.name}-${this.selectedGroupId === option.groupId}`;
        })
      }
      .width('100%')
    }
    .width('100%')
    .constraintSize({ maxHeight: 220 })
    .scrollBar(BarState.Off)
  }
}
