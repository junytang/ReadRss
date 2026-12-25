import { common } from '@kit.AbilityKit';
import { database } from '../data/Database';
import { settingsStore } from '../data/SettingsStore';
import { accountRepository } from '../account/AccountRepository';
import { readStatusStore } from '../rss/ReadStatusStore';
import { gReaderTokenStore } from '../rss/GReaderTokenStore';
import { Logger } from './Logger';

/** Minimal data-layer bootstrap for the WorkScheduler extension process.
 *
 *  The extension gets its own ExtensionContext and its own copies of the
 *  singletons, so the UI process' init in EntryAbility cannot be reused.
 *  Only what a sync needs is initialised (no UI stores, no window). */
export async function initBackgroundAppData(context: common.Context): Promise<void> {
  await database.init(context);
  await settingsStore.init(context);
  readStatusStore.init(context);
  await gReaderTokenStore.init(context);
  await accountRepository.ensureDefault();
  Logger.info('[BgSync] Background data layer ready');
}
