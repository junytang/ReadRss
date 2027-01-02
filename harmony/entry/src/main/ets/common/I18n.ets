import { common } from '@kit.AbilityKit';
import { resourceManager } from '@kit.LocalizationKit';
import { Logger } from './Logger';

/**
 * Resource-string lookup for code that needs a `string` (toasts, dialog
 * messages, error texts, computed labels) rather than a `Resource` accepted by
 * Text/Button. Localised text lives in resources/{base,zh_CN}/element/string.json:
 * base is the English fallback, zh_CN the Chinese localisation.
 *
 * EntryAbility / WorkSchedulerAbility call initI18n() once per process so
 * background-sync notifications are localised too. Until initialised (unit
 * tests, Previewer) `t()` returns the key, and tests can install a resolver to
 * inspect formatting arguments.
 */

let manager: resourceManager.ResourceManager | undefined = undefined;

/** No-arg strings repeat on every rebuild; cache them (cleared on init/locale change). */
let cache: Map<string, string> = new Map<string, string>();

let testResolver: ((key: string, args: (string | number)[]) => string) | undefined = undefined;

/** Bind the process resource manager (EntryAbility / WorkSchedulerAbility). */
export function initI18n(context: common.Context): void {
  try {
    manager = context.resourceManager;
    cache.clear();
  } catch (error) {
    Logger.warn(`I18n init failed: ${(error as Error).message}`);
  }
}

/** Drop cached strings after a system language/configuration update. */
export function refreshI18n(): void {
  cache.clear();
}

/** Test hook: intercept lookups so key selection and format arguments can be
 *  asserted without a resource manager. Pass undefined to restore normal mode. */
export function setStringResolverForTest(
  resolver: ((key: string, args: (string | number)[]) => string) | undefined
): void {
  testResolver = resolver;
}

/** Resolve a resource string by name, formatting up to four positional args. */
export function t(key: string, a0?: string | number, a1?: string | number, a2?: string | number,
  a3?: string | number): string {
  if (testResolver !== undefined) {
    const args: (string | number)[] = [];
    if (a0 !== undefined) args.push(a0);
    if (a1 !== undefined) args.push(a1);
    if (a2 !== undefined) args.push(a2);
    if (a3 !== undefined) args.push(a3);
    return testResolver(key, args);
  }
  const formatted: boolean = a0 !== undefined;
  if (!formatted) {
    const cached: string | undefined = cache.get(key);
    if (cached !== undefined) {
      return cached;
    }
  }
  if (manager === undefined) {
    return key;
  }
  try {
    let result: string = '';
    if (a0 === undefined) {
      result = manager.getStringByNameSync(key);
    } else if (a1 === undefined) {
      result = manager.getStringByNameSync(key, a0);
    } else if (a2 === undefined) {
      result = manager.getStringByNameSync(key, a0, a1);
    } else if (a3 === undefined) {
      result = manager.getStringByNameSync(key, a0, a1, a2);
    } else {
      result = manager.getStringByNameSync(key, a0, a1, a2, a3);
    }
    if (!formatted) {
      cache.set(key, result);
    }
    return result;
  } catch (error) {
    Logger.warn(`String resource unavailable: ${key}`);
    return key;
  }
}
