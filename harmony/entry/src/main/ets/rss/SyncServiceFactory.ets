import { Account, AccountType } from '../account/AccountModels';
import { FeedSyncService } from './SyncService';
import { LocalSyncService } from './LocalSyncService';
import { FeverSyncService } from './FeverSyncService';
import { GoogleReaderSyncService } from './GoogleReaderSyncService';
import { MinifluxSyncService } from './MinifluxSyncService';

const local: LocalSyncService = new LocalSyncService();
const fever: FeverSyncService = new FeverSyncService();
const googleReader: GoogleReaderSyncService = new GoogleReaderSyncService();
const miniflux: MinifluxSyncService = new MinifluxSyncService();

/** Mirrors Android's RssService: type → implementation. */
/** Remove per-account state kept inside the singleton services. Called when an
 *  account is deleted so protocol caches cannot leak into a re-created account. */
export function clearSyncCachesForAccount(accountId: string): void {
  fever.clearAccount(accountId);
}

export function syncServiceFor(account: Account): FeedSyncService {
  switch (account.type) {
    case AccountType.FEVER:
      return fever;
    case AccountType.GOOGLE_READER:
    case AccountType.FRESH_RSS:
      return googleReader;
    case AccountType.MINIFLUX:
      return miniflux;
    case AccountType.FEEDLY:
    case AccountType.INOREADER:
    case AccountType.LOCAL:
    default:
      return local;
  }
}
