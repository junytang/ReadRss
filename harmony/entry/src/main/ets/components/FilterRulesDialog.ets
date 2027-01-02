import { FilterRule } from '../model/Models';
import {
  FILTER_ACTION_HIDE, FILTER_ACTION_READ, FILTER_ACTION_STAR,
  FILTER_FIELD_ANY, FILTER_FIELD_AUTHOR, FILTER_FIELD_CONTENT, FILTER_FIELD_LINK, FILTER_FIELD_TITLE,
  FILTER_MATCH_CONTAINS, FILTER_MATCH_REGEX,
} from '../model/Models';
import { rssRepository } from '../rss/RssRepository';
import { isValidRegex } from '../rss/FilterRules';
import {
  uiFontSize, uiFont, themePrimaryColor, themeSecondaryColor, themeSurfaceColor, themeTextColor,
  themeSelectedBgColor, themeDividerColor,
} from '../common/UiKit';
import { DANGER_COLOR, SCRIM_COLOR } from '../common/ThemePalette';
import { t } from '../common/I18n';
import { ToastUtil } from '../common/ToastUtil';

interface RuleChoice {
  value: number;
  labelKey: string;
}

const FIELD_CHOICES: RuleChoice[] = [
  { value: FILTER_FIELD_ANY, labelKey: 'filter_field_any' },
  { value: FILTER_FIELD_TITLE, labelKey: 'filter_field_title' },
  { value: FILTER_FIELD_CONTENT, labelKey: 'filter_field_content' },
  { value: FILTER_FIELD_AUTHOR, labelKey: 'filter_field_author' },
  { value: FILTER_FIELD_LINK, labelKey: 'filter_field_link' },
];

const MATCH_CHOICES: RuleChoice[] = [
  { value: FILTER_MATCH_CONTAINS, labelKey: 'filter_match_contains' },
  { value: FILTER_MATCH_REGEX, labelKey: 'filter_match_regex' },
];

const ACTION_CHOICES: RuleChoice[] = [
  { value: FILTER_ACTION_READ, labelKey: 'filter_action_read' },
  { value: FILTER_ACTION_STAR, labelKey: 'filter_action_star' },
  { value: FILTER_ACTION_HIDE, labelKey: 'filter_action_hide' },
];

function choiceLabel(choices: RuleChoice[], value: number): string {
  for (const choice of choices) {
    if (choice.value === value) {
      return t(choice.labelKey);
    }
  }
  return '';
}

/** Modal editor for lightweight article filter rules (opened from Settings).
 *  Rules are stored per account and applied to newly inserted articles by the
 *  DB layer; saving/toggling/deleting immediately re-applies them to stored
 *  articles through rssRepository.reapplyFilterRules(). */
@Component
export struct FilterRulesDialog {
  onClose: () => void = () => {};
  @StorageLink('darkMode') darkMode: boolean = false;
  @StorageProp('themeIndex') themeIndex: number = 0;
  @StorageProp('fontDataTick') fontDataTick: number = 0;
  @StorageProp('systemFontFamily') systemFontFamily: string = 'sans-serif';
  @StorageProp('fontScale') uiFontScale: number = 1;

  @State rules: FilterRule[] = [];
  @State editing: boolean = false;
  @State editId: string = '';
  @State field: number = FILTER_FIELD_ANY;
  @State matchMode: number = FILTER_MATCH_CONTAINS;
  @State action: number = FILTER_ACTION_READ;
  @State pattern: string = '';
  @State ruleEnabled: boolean = true;
  @State busy: boolean = false;

  aboutToAppear(): void {
    this.reload();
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

  private async reload(): Promise<void> {
    try {
      this.rules = await rssRepository.listFilterRules();
    } catch (error) {
      this.rules = [];
    }
  }

  private resetForm(): void {
    this.editing = false;
    this.editId = '';
    this.field = FILTER_FIELD_ANY;
    this.matchMode = FILTER_MATCH_CONTAINS;
    this.action = FILTER_ACTION_READ;
    this.pattern = '';
    this.ruleEnabled = true;
  }

  private startCreate(): void {
    this.resetForm();
    this.editing = true;
  }

  private startEdit(rule: FilterRule): void {
    this.editId = rule.id;
    this.field = rule.field;
    this.matchMode = rule.matchMode;
    this.action = rule.action;
    this.pattern = rule.pattern;
    this.ruleEnabled = rule.enabled;
    this.editing = true;
  }

  private async save(): Promise<void> {
    if (this.busy) {
      return;
    }
    const pattern: string = this.pattern.trim();
    if (pattern.length === 0) {
      ToastUtil.show(this.getUIContext(), t('filter_rule_pattern_required'));
      return;
    }
    if (this.matchMode === FILTER_MATCH_REGEX && !isValidRegex(pattern)) {
      ToastUtil.show(this.getUIContext(), t('filter_rule_invalid_pattern'));
      return;
    }
    this.busy = true;
    try {
      const rule: FilterRule = {
        id: this.editId,
        feedId: '',
        field: this.field,
        matchMode: this.matchMode,
        pattern: pattern,
        action: this.action,
        enabled: this.ruleEnabled,
      };
      await rssRepository.saveFilterRule(rule);
      await rssRepository.reapplyFilterRules();
      await this.reload();
      this.resetForm();
      ToastUtil.show(this.getUIContext(), t('filter_rule_saved'));
    } catch (error) {
      ToastUtil.show(this.getUIContext(), (error as Error).message);
    } finally {
      this.busy = false;
    }
  }

  private async toggleRule(rule: FilterRule, enabled: boolean): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      const updated: FilterRule = {
        id: rule.id,
        feedId: rule.feedId,
        field: rule.field,
        matchMode: rule.matchMode,
        pattern: rule.pattern,
        action: rule.action,
        enabled: enabled,
      };
      await rssRepository.saveFilterRule(updated);
      await rssRepository.reapplyFilterRules();
      await this.reload();
    } catch (error) {
      ToastUtil.show(this.getUIContext(), (error as Error).message);
    } finally {
      this.busy = false;
    }
  }

  private async removeRule(id: string): Promise<void> {
    if (this.busy) {
      return;
    }
    this.busy = true;
    try {
      await rssRepository.deleteFilterRule(id);
      await this.reload();
      ToastUtil.show(this.getUIContext(), t('filter_rule_deleted'));
    } catch (error) {
      ToastUtil.show(this.getUIContext(), (error as Error).message);
    } finally {
      this.busy = false;
    }
  }

  @Builder
  ruleSummary(rule: FilterRule): void {
    Text(rule.pattern).fontFamily(this.appFont())
      .fontSize(this.fs(14))
      .fontColor(this.textColor())
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
    Text(`${choiceLabel(FIELD_CHOICES, rule.field)} · ${choiceLabel(MATCH_CHOICES, rule.matchMode)} → ` +
      `${choiceLabel(ACTION_CHOICES, rule.action)}`)
      .fontFamily(this.appFont())
      .fontSize(this.fs(11))
      .fontColor(this.secondaryColor())
      .margin({ top: 2 })
      .maxLines(1)
      .textOverflow({ overflow: TextOverflow.Ellipsis })
  }

  @Builder
  formView(): void {
    Column() {
      Text(t('filter_rule_field')).fontFamily(this.appFont())
        .fontSize(this.fs(13))
        .fontColor(this.secondaryColor())
        .margin({ bottom: 6 })
        .alignSelf(ItemAlign.Start)
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(FIELD_CHOICES, (choice: RuleChoice) => {
          Text(t(choice.labelKey)).fontFamily(this.appFont())
            .fontSize(this.fs(13))
            .fontColor(this.field === choice.value ? Color.White : this.textColor())
            .backgroundColor(this.field === choice.value ? this.primaryColor()
              : themeSelectedBgColor(this.themeIndex, this.darkMode))
            .borderRadius(14)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .margin({ right: 8, bottom: 8 })
            .onClick(() => { this.field = choice.value; })
        }, (choice: RuleChoice) => `field-${choice.value}-${this.field === choice.value}`)
      }
      .width('100%')

      Text(t('filter_rule_match')).fontFamily(this.appFont())
        .fontSize(this.fs(13))
        .fontColor(this.secondaryColor())
        .margin({ top: 4, bottom: 6 })
        .alignSelf(ItemAlign.Start)
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(MATCH_CHOICES, (choice: RuleChoice) => {
          Text(t(choice.labelKey)).fontFamily(this.appFont())
            .fontSize(this.fs(13))
            .fontColor(this.matchMode === choice.value ? Color.White : this.textColor())
            .backgroundColor(this.matchMode === choice.value ? this.primaryColor()
              : themeSelectedBgColor(this.themeIndex, this.darkMode))
            .borderRadius(14)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .margin({ right: 8, bottom: 8 })
            .onClick(() => { this.matchMode = choice.value; })
        }, (choice: RuleChoice) => `match-${choice.value}-${this.matchMode === choice.value}`)
      }
      .width('100%')

      Text(t('filter_rule_action')).fontFamily(this.appFont())
        .fontSize(this.fs(13))
        .fontColor(this.secondaryColor())
        .margin({ top: 4, bottom: 6 })
        .alignSelf(ItemAlign.Start)
      Flex({ wrap: FlexWrap.Wrap }) {
        ForEach(ACTION_CHOICES, (choice: RuleChoice) => {
          Text(t(choice.labelKey)).fontFamily(this.appFont())
            .fontSize(this.fs(13))
            .fontColor(this.action === choice.value ? Color.White : this.textColor())
            .backgroundColor(this.action === choice.value ? this.primaryColor()
              : themeSelectedBgColor(this.themeIndex, this.darkMode))
            .borderRadius(14)
            .padding({ left: 12, right: 12, top: 6, bottom: 6 })
            .margin({ right: 8, bottom: 8 })
            .onClick(() => { this.action = choice.value; })
        }, (choice: RuleChoice) => `action-${choice.value}-${this.action === choice.value}`)
      }
      .width('100%')

      Text(t('filter_rule_pattern')).fontFamily(this.appFont())
        .fontSize(this.fs(13))
        .fontColor(this.secondaryColor())
        .margin({ top: 4, bottom: 6 })
        .alignSelf(ItemAlign.Start)
      TextInput({ text: this.pattern, placeholder: t('filter_rule_pattern_placeholder') })
        .width('100%')
        .height(44)
        .fontSize(this.fs(14))
        .fontFamily(this.appFont())
        .backgroundColor(this.surfaceColor())
        .fontColor(this.textColor())
        .placeholderColor(this.secondaryColor())
        .placeholderFont({ size: this.fs(14) })
        .caretColor(this.primaryColor())
        .onChange((value: string) => {
          this.pattern = value;
        })

      Row() {
        Column({ space: 2 }) {
          Text(t('filter_rule_enabled')).fontFamily(this.appFont())
            .fontSize(this.fs(14))
            .fontColor(this.textColor())
        }
        .alignItems(HorizontalAlign.Start)
        .layoutWeight(1)
        Toggle({ isOn: this.ruleEnabled, type: ToggleType.Switch })
          .selectedColor(this.primaryColor())
          .switchPointColor('#FFFFFF')
          .onChange((checked: boolean) => {
            this.ruleEnabled = checked;
          })
      }
      .width('100%')
      .margin({ top: 10 })

      Row({ space: 12 }) {
        Button(t('common_cancel'), { type: ButtonType.Normal })
          .fontFamily(this.appFont())
          .fontSize(this.fs(15))
          .fontColor(this.secondaryColor())
          .backgroundColor(Color.Transparent)
          .borderRadius(12)
          .height(42)
          .layoutWeight(1)
          .enabled(!this.busy)
          .onClick(() => { this.resetForm(); })
        Button(t('filter_rule_save'), { type: ButtonType.Normal })
          .fontFamily(this.appFont())
          .fontSize(this.fs(15))
          .fontColor(Color.White)
          .backgroundColor(this.primaryColor())
          .borderRadius(12)
          .height(42)
          .layoutWeight(1)
          .enabled(!this.busy)
          .onClick(() => { this.save(); })
      }
      .width('100%')
      .margin({ top: 16 })
    }
    .width('100%')
    .alignItems(HorizontalAlign.Start)
  }

  @Builder
  listView(): void {
    Column() {
      if (this.rules.length === 0) {
        Text(t('filter_rules_empty')).fontFamily(this.appFont())
          .fontSize(this.fs(13))
          .fontColor(this.secondaryColor())
          .margin({ top: 12, bottom: 12 })
          .alignSelf(ItemAlign.Start)
      }
      ForEach(this.rules, (rule: FilterRule) => {
        Row() {
          Column() {
            this.ruleSummary(rule)
          }
          .alignItems(HorizontalAlign.Start)
          .layoutWeight(1)
          .onClick(() => { this.startEdit(rule); })

          Toggle({ isOn: rule.enabled, type: ToggleType.Switch })
            .selectedColor(this.primaryColor())
            .switchPointColor('#FFFFFF')
            .enabled(!this.busy)
            .onChange((checked: boolean) => {
              this.toggleRule(rule, checked);
            })
          Text(t('filter_rule_delete')).fontFamily(this.appFont())
            .fontSize(this.fs(13))
            .fontColor(DANGER_COLOR)
            .padding({ left: 10, right: 2, top: 8, bottom: 8 })
            .enabled(!this.busy)
            .onClick(() => { this.removeRule(rule.id); })
        }
        .width('100%')
        .padding({ top: 8, bottom: 8 })
        .border({ width: { bottom: 1 }, color: themeDividerColor(this.themeIndex, this.darkMode) })
      }, (rule: FilterRule) => `${rule.id}:${rule.enabled ? 1 : 0}:${rule.field}:${rule.matchMode}:`
        + `${rule.action}:${rule.pattern}`)

      Button(t('filter_rule_add'), { type: ButtonType.Normal })
        .fontFamily(this.appFont())
        .fontSize(this.fs(15))
        .fontColor(Color.White)
        .backgroundColor(this.primaryColor())
        .borderRadius(12)
        .height(42)
        .width('100%')
        .margin({ top: 14 })
        .enabled(!this.busy)
        .onClick(() => { this.startCreate(); })
    }
    .width('100%')
  }

  @Builder
  dialogCard(): void {
    Column() {
      Row() {
        Text(t('filter_rules_title')).fontFamily(this.appFont())
          .fontSize(this.fs(17))
          .fontWeight(FontWeight.Medium)
          .fontColor(this.textColor())
          .layoutWeight(1)
        Text('✕').fontFamily(this.appFont())
          .fontSize(this.fs(18))
          .fontColor(this.secondaryColor())
          .padding({ left: 8, right: 4 })
          .onClick(() => { this.onClose(); })
      }
      .width('100%')

      if (!this.editing) {
        Text(t('filter_rules_desc')).fontFamily(this.appFont())
          .fontSize(this.fs(12))
          .fontColor(this.secondaryColor())
          .margin({ top: 6, bottom: 4 })
          .alignSelf(ItemAlign.Start)
      }

      Scroll() {
        Column() {
          if (this.editing) {
            this.formView()
          } else {
            this.listView()
          }
        }
        .width('100%')
      }
      .width('100%')
      .scrollBar(BarState.Auto)
      .constraintSize({ maxHeight: 380 })
    }
    .width('88%')
    .padding(16)
    .backgroundColor(this.surfaceColor())
    .borderRadius(16)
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
    }
    .width('100%')
    .height('100%')
    .alignContent(Alignment.Center)
  }
}
