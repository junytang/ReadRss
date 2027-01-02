/**
 * Reader keyboard commands.
 *
 * Pure key→command mapping shared by the reader screen (direct handling) and
 * the split-view host (which forwards keys while the embedded reader is open).
 * Cross-component delivery goes through a serialised AppStorage command plus
 * a monotonic tick, so the host never needs a reference to the reader view.
 */
import { KeyCode } from '@kit.InputKit';
import { bumpTick } from './AppTicks';

export const READER_CMD_PAGE_DOWN: string = 'pageDown';
export const READER_CMD_PAGE_UP: string = 'pageUp';
export const READER_CMD_NEXT: string = 'next';
export const READER_CMD_PREV: string = 'prev';
export const READER_CMD_STAR: string = 'star';
export const READER_CMD_TOGGLE_READ: string = 'toggleRead';
export const READER_CMD_OPEN_ORIGINAL: string = 'openOriginal';
export const READER_CMD_BACK: string = 'back';

const READER_COMMAND_KEY: string = 'readerKeyCommand';

/**
 * Map a key code (and Shift state) to a reader command, or '' when the key is
 * not a reader shortcut. Deliberately modifier-free for letters so typing in
 * other fields never collides; only Space uses Shift (page up vs page down).
 */
export function readerCommandForKey(keyCode: number, shift: boolean): string {
  if (keyCode === KeyCode.KEYCODE_SPACE) {
    return shift ? READER_CMD_PAGE_UP : READER_CMD_PAGE_DOWN;
  }
  if (keyCode === KeyCode.KEYCODE_PAGE_DOWN) {
    return READER_CMD_PAGE_DOWN;
  }
  if (keyCode === KeyCode.KEYCODE_PAGE_UP) {
    return READER_CMD_PAGE_UP;
  }
  if (keyCode === KeyCode.KEYCODE_J) {
    return READER_CMD_NEXT;
  }
  if (keyCode === KeyCode.KEYCODE_K) {
    return READER_CMD_PREV;
  }
  if (keyCode === KeyCode.KEYCODE_S) {
    return READER_CMD_STAR;
  }
  if (keyCode === KeyCode.KEYCODE_M) {
    return READER_CMD_TOGGLE_READ;
  }
  if (keyCode === KeyCode.KEYCODE_O) {
    return READER_CMD_OPEN_ORIGINAL;
  }
  if (keyCode === KeyCode.KEYCODE_ESCAPE || keyCode === KeyCode.KEYCODE_B) {
    return READER_CMD_BACK;
  }
  return '';
}

/** Dispatch a command to whichever ReadingView is mounted (pushed or split). */
export function postReaderCommand(command: string): void {
  if (command.length === 0) {
    return;
  }
  try {
    AppStorage.setOrCreate<string>(READER_COMMAND_KEY, command);
  } catch (error) {
    return;
  }
  bumpTick('readerCommandTick');
}

/** Take and clear the pending reader command ('' when none). */
export function takeReaderCommand(): string {
  try {
    const value: string = AppStorage.get<string>(READER_COMMAND_KEY) ?? '';
    if (value.length > 0) {
      AppStorage.setOrCreate<string>(READER_COMMAND_KEY, '');
    }
    return value;
  } catch (error) {
    return '';
  }
}
