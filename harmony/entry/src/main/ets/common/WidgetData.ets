/**
 * Home-screen service card (Form Kit) data bridge.
 *
 * The card UI (ArkTS widget) cannot touch the database or network. This module
 * builds the small flat snapshot the card binds to, remembers which formIds
 * the launcher created (so the app can push updates with formProvider), and
 * refreshes every remembered card after syncs / backgrounding.
 */
import { common } from '@kit.AbilityKit';
import { preferences } from '@kit.ArkData';
import { formBindingData, formProvider } from '@kit.FormKit';
import { rssRepository } from '../rss/RssRepository';
import { Article } from '../model/Models';
import { FILTER_UNREAD } from './Constants';
import { t } from './I18n';
import { Logger } from './Logger';

/** How many unread rows the card shows (2*4 card height fits two rows). */
const WIDGET_ARTICLE_LIMIT: number = 2;
const PREFS_NAME: string = 'readrss_widget';
const KEY_FORM_IDS: string = 'formIds';

/** Flat binding-data shape exposed to WidgetCard.ets (all primitive values:
 *  card LocalStorage props cannot safely bind nested structures). */
export interface WidgetCardData {
  unread: number;
  countText: string;
  emptyText: string;
  syncText: string;
  id0: string;
  title0: string;
  feed0: string;
  id1: string;
  title1: string;
  feed1: string;
}

/** Serialises preference writes: onAddForm can fire twice for two cards at
 *  once, and a lost read-modify-write would drop a formId forever. */
let formsWriteChain: Promise<void> = Promise.resolve();

function enqueueFormsWrite(task: () => Promise<void>): Promise<void> {
  formsWriteChain = formsWriteChain.then(task, task);
  return formsWriteChain;
}

async function loadFormIds(context: common.Context): Promise<string[]> {
  const ids: string[] = [];
  try {
    const pref: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
    const raw: string = await pref.get(KEY_FORM_IDS, '[]') as string;
    const list: Array<string> = JSON.parse(raw) as Array<string>;
    if (Array.isArray(list)) {
      for (const id of list) {
        if (typeof id === 'string' && id.length > 0) {
          ids.push(id);
        }
      }
    }
  } catch (error) {
    // No stored ids yet / unreadable preferences: treat as empty.
  }
  return ids;
}

async function saveFormIds(context: common.Context, ids: string[]): Promise<void> {
  const pref: preferences.Preferences = await preferences.getPreferences(context, PREFS_NAME);
  await pref.put(KEY_FORM_IDS, JSON.stringify(ids));
  await pref.flush();
}

/** Record a newly added card instance so updates can reach it later. */
export function rememberFormId(context: common.Context, formId: string): Promise<void> {
  if (formId.length === 0) {
    return Promise.resolve();
  }
  return enqueueFormsWrite(async (): Promise<void> => {
    try {
      const ids: string[] = await loadFormIds(context);
      if (ids.indexOf(formId) < 0) {
        ids.push(formId);
        await saveFormIds(context, ids);
      }
    } catch (error) {
      Logger.warn(`[Widget] remember form failed: ${(error as Error).message}`);
    }
  });
}

/** Drop a removed card instance from the update list. */
export function forgetFormId(context: common.Context, formId: string): Promise<void> {
  if (formId.length === 0) {
    return Promise.resolve();
  }
  return enqueueFormsWrite(async (): Promise<void> => {
    try {
      const ids: string[] = await loadFormIds(context);
      const next: string[] = ids.filter((id: string): boolean => id !== formId);
      if (next.length !== ids.length) {
        await saveFormIds(context, next);
      }
    } catch (error) {
      Logger.warn(`[Widget] forget form failed: ${(error as Error).message}`);
    }
  });
}

function baseData(unread: number): WidgetCardData {
  return {
    unread: unread,
    countText: t('widget_unread_count', unread),
    emptyText: t('widget_all_read'),
    syncText: t('widget_sync'),
    id0: '',
    title0: '',
    feed0: '',
    id1: '',
    title1: '',
    feed1: '',
  };
}

/** Empty placeholder returned synchronously by onAddForm before the async
 *  database read delivers the real snapshot via updateForm. */
export function placeholderWidgetData(): formBindingData.FormBindingData {
  let data: WidgetCardData;
  try {
    data = baseData(0);
    data.countText = '';
    data.emptyText = '';
    data.syncText = '';
  } catch (error) {
    data = {
      unread: 0, countText: '', emptyText: '', syncText: '',
      id0: '', title0: '', feed0: '', id1: '', title1: '', feed1: '',
    };
  }
  return formBindingData.createFormBindingData(data);
}

/** Read the active account's unread summary and latest unread titles and wrap
 *  them as Form Kit binding data. Requires the data layer to be initialised. */
export async function buildWidgetFormData(): Promise<formBindingData.FormBindingData> {
  let unread: number = 0;
  let articles: Article[] = [];
  try {
    unread = await rssRepository.unreadCountWithPending();
    articles = await rssRepository.listArticles('', FILTER_UNREAD, WIDGET_ARTICLE_LIMIT, '', false, '', true);
  } catch (error) {
    Logger.warn(`[Widget] snapshot read failed: ${(error as Error).message}`);
  }
  const data: WidgetCardData = baseData(unread);
  if (articles.length > 0) {
    const first: Article = articles[0];
    data.id0 = first.id;
    data.title0 = first.title.length > 0 ? first.title : t('widget_untitled');
    data.feed0 = first.feedTitle;
  }
  if (articles.length > 1) {
    const second: Article = articles[1];
    data.id1 = second.id;
    data.title1 = second.title.length > 0 ? second.title : t('widget_untitled');
    data.feed1 = second.feedTitle;
  }
  return formBindingData.createFormBindingData(data);
}

/** Push a fresh snapshot to every remembered card instance. Never throws:
 *  a removed/invalid formId only logs a warning. */
export async function refreshWidgets(context: common.Context): Promise<void> {
  try {
    const ids: string[] = await loadFormIds(context);
    if (ids.length === 0) {
      return;
    }
    const data: formBindingData.FormBindingData = await buildWidgetFormData();
    for (const id of ids) {
      try {
        await formProvider.updateForm(id, data);
      } catch (error) {
        Logger.warn(`[Widget] update ${id} failed: ${(error as Error).message}`);
      }
    }
  } catch (error) {
    Logger.warn(`[Widget] refresh failed: ${(error as Error).message}`);
  }
}
