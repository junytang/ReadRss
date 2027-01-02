import { Want } from '@kit.AbilityKit';
import { formBindingData, FormExtensionAbility, formProvider } from '@kit.FormKit';
import { initI18n } from '../common/I18n';
import { initBackgroundAppData } from '../common/BackgroundBootstrap';
import { Logger } from '../common/Logger';
import {
  buildWidgetFormData, forgetFormId, placeholderWidgetData, rememberFormId,
} from '../common/WidgetData';

/** Want parameter key carrying the launcher-assigned form instance id. */
const KEY_FORM_ID: string = 'ohos.extra.param.key.form_identity';

/**
 * Home-screen service card extension (Form Kit).
 *
 * Runs in its own extension process, so the data layer is bootstrapped the
 * same way as the background sync (initBackgroundAppData). onAddForm must
 * return synchronously: it returns a blank placeholder and immediately pushes
 * the real database snapshot with formProvider.updateForm. The formId is
 * remembered in preferences so the app process can push later updates after
 * syncs or when it goes to the background.
 */
export default class EntryFormAbility extends FormExtensionAbility {
  private ready: Promise<void> | undefined = undefined;

  private ensureReady(): Promise<void> {
    if (this.ready === undefined) {
      try {
        initI18n(this.context);
      } catch (error) {
        // Resource manager unavailable: strings stay at their keys.
      }
      this.ready = initBackgroundAppData(this.context).catch((error: Error) => {
        this.ready = undefined;
        Logger.warn(`[Widget] data layer init failed: ${error.message}`);
        throw error;
      });
    }
    return this.ready;
  }

  private static formIdOf(want: Want): string {
    try {
      const params: Record<string, Object> | undefined = want.parameters;
      if (params === undefined) {
        return '';
      }
      const raw: Object | undefined = params[KEY_FORM_ID];
      return typeof raw === 'string' ? raw as string : '';
    } catch (error) {
      return '';
    }
  }

  private async pushForm(formId: string): Promise<void> {
    if (formId.length === 0) {
      return;
    }
    try {
      const data: formBindingData.FormBindingData = await buildWidgetFormData();
      await formProvider.updateForm(formId, data);
    } catch (error) {
      Logger.warn(`[Widget] push ${formId} failed: ${(error as Error).message}`);
    }
  }

  onAddForm(want: Want): formBindingData.FormBindingData {
    const formId: string = EntryFormAbility.formIdOf(want);
    // Localise the placeholder labels before the async bootstrap.
    try {
      initI18n(this.context);
    } catch (error) {
      // Ignore: placeholder stays neutral.
    }
    const placeholder: formBindingData.FormBindingData = placeholderWidgetData();
    this.ensureReady().then(async () => {
      await rememberFormId(this.context, formId);
      await this.pushForm(formId);
    }).catch((error: Error) => {
      Logger.warn(`[Widget] add form refresh failed: ${error.message}`);
    });
    return placeholder;
  }

  onUpdateForm(formId: string, wantParams?: Record<string, Object>): void {
    this.ensureReady().then(async () => {
      await rememberFormId(this.context, formId);
      await this.pushForm(formId);
    }).catch((error: Error) => {
      Logger.warn(`[Widget] periodic update failed: ${error.message}`);
    });
  }

  onRemoveForm(formId: string): void {
    forgetFormId(this.context, formId).catch((error: Error) => {
      Logger.warn(`[Widget] forget form failed: ${error.message}`);
    });
  }

  onFormEvent(formId: string, message: string): void {
    // No interactive message actions are wired right now (card buttons use
    // router actions); refresh on any message so a stale card heals itself.
    this.ensureReady().then(async () => {
      await this.pushForm(formId);
    }).catch((error: Error) => {
      Logger.warn(`[Widget] form event refresh failed: ${error.message}`);
    });
  }
}
