import { FontManager } from './FontManager';

/**
 * Tiny shared UI helpers. The per-component `fs()` / `appFont()` wrappers and
 * the dialog `failMessage()` were copied into every view; these pure functions
 * centralise them (colours are already centralised in ThemePalette).
 */

/** Scale a fixed UI font size with the system font-scale setting. */
export function uiFontSize(size: number, scale: number): number {
  return size * scale;
}

/** Resolve the active UI font family; the tick read keeps the binding live so
 *  a font change rebuilds the component (same contract as the old wrappers). */
export function uiFont(tickReady: number, systemFamily: string): string {
  return tickReady >= 0 ? FontManager.familyFor(systemFamily) : 'sans-serif';
}

/** Standard "operation failed" message for the subscribe/edit dialogs. */
export function dialogFailMessage(prefix: string, error: Error): string {
  const detail: string = error.message === 'Unsupported' ? '当前协议不支持' : error.message;
  return `${prefix}${detail}`;
}