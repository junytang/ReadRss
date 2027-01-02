/**
 * Pure log-message scrubber. Logs carry server/article URLs and upstream error
 * bodies; hilog is readable by diagnostic tooling, so query strings, fragments
 * and URL userinfo are stripped and long messages truncated before logging.
 */
export const MAX_LOG_MESSAGE_LENGTH: number = 500;

export function sanitizeLogMessage(message: string): string {
  let text: string = message;
  // URL userinfo (https://user:pass@host/...) -> https://***@host/...
  text = text.replace(/(https?:\/\/)[^\s/@"']+@/gi, '$1***@');
  // Query string and fragment -> `?…`
  text = text.replace(/(https?:\/\/[^\s?#"'<>]+)[?#][^\s"'<>]*/gi, '$1?…');
  // Keep one line: raw newlines break log paging and can spoof entries.
  text = text.replace(/[\r\n\t]+/g, ' ');
  if (text.length > MAX_LOG_MESSAGE_LENGTH) {
    text = text.substring(0, MAX_LOG_MESSAGE_LENGTH) + '…';
  }
  return text;
}
