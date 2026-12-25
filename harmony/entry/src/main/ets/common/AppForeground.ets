import { appManager, common } from '@kit.AbilityKit';
import { process } from '@kit.ArkTS';
import { Logger } from './Logger';

/**
 * True when this app has a UI process in the foreground (visible) or active
 * (a window holds focus). Used by the background sync extension so it never
 * opens the shared database while the user is using the app (L1 of the
 * background-sync design — no periodic heartbeat file, only a system query).
 *
 * WorkScheduler runs in its own extension process, which has no window, so the
 * states below only match the real UI process.
 */
export async function isAppForeground(context: common.Context): Promise<boolean> {
  try {
    const processes: appManager.ProcessInformation[] =
      await context.getApplicationContext().getRunningProcessInformation();
    const selfPid: number = process.pid;
    for (const info of processes) {
      // Ignore this extension's own process: during onWorkStart the system may
      // report it as foreground, which would make every background run skip.
      if (info.pid === selfPid) {
        continue;
      }
      if (info.state === appManager.ProcessState.STATE_FOREGROUND
        || info.state === appManager.ProcessState.STATE_ACTIVE) {
        return true;
      }
    }
    return false;
  } catch (error) {
    // On query failure prefer to let the sync run: blocking it forever would
    // silently disable background updates after a transient error.
    Logger.warn(`[BgSync] Foreground probe failed: ${(error as Error).message}`);
    return false;
  }
}
