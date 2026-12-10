import { window } from '@kit.ArkUI';
import { themeText } from './ThemePalette';
import { Logger } from './Logger';

/**
 * Full-screen transparent system bars. The window uses the full-screen
 * layout (`setWindowLayoutFullScreen`), so the status bar and navigation bar
 * paint no color of their own — the page background shows straight through
 * them. Only the bar *content* (clock/icons/gestures) is themed: it follows
 * the active palette's text color so light and dark themes stay legible
 * over whatever page content is behind the transparent bars.
 *
 * The main window is attached by EntryAbility once created; `apply()` is a
 * no-op before that, so callers never need to guard on startup order.
 */
class SystemBarTheme {
  /** Fully transparent bar background: the page shows through. */
  private static readonly BAR_COLOR: string = '#00000000';
  private mainWindow?: window.Window;

  /** Remember the main window so later theme changes can re-apply. */
  attach(win: window.Window): void {
    this.mainWindow = win;
  }

  /** Re-apply the transparent bars for the given theme; safe to call any
   *  time (before the window exists this is a no-op). */
  apply(themeIndex: number, dark: boolean): void {
    const win: window.Window | undefined = this.mainWindow;
    if (win === undefined) {
      return;
    }
    const barColor: string = SystemBarTheme.BAR_COLOR;
    const contentColor: string = themeText(themeIndex, dark);
    const props: window.SystemBarProperties = {
      statusBarColor: barColor,
      navigationBarColor: barColor,
      statusBarContentColor: contentColor,
      navigationBarContentColor: contentColor,
    };
    win.setWindowSystemBarProperties(props).catch((error: Error) => {
      Logger.warn(`setWindowSystemBarProperties skipped: ${error.message}`);
    });
  }
}

export const systemBarTheme: SystemBarTheme = new SystemBarTheme();
