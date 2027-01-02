import { hilog } from '@kit.PerformanceAnalysisKit';
import { sanitizeLogMessage } from './LogSanitizer';

const DOMAIN: number = 0x5A17;
const TAG: string = 'ReadYou';

/** Thin wrapper around hilog so log calls stay readable in feature code.
 *  Messages use `%{private}s`: release/field logs show `<private>` instead of
 *  subscriber URLs, server addresses or upstream error bodies. */
export class Logger {
  static info(message: string): void {
    hilog.info(DOMAIN, TAG, '%{private}s', sanitizeLogMessage(message));
  }

  static warn(message: string): void {
    hilog.warn(DOMAIN, TAG, '%{private}s', sanitizeLogMessage(message));
  }

  static error(message: string): void {
    hilog.error(DOMAIN, TAG, '%{private}s', sanitizeLogMessage(message));
  }

  static debug(message: string): void {
    hilog.debug(DOMAIN, TAG, '%{private}s', sanitizeLogMessage(message));
  }
}
