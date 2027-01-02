import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';
import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { md5Hex } from '../common/Md5';
import { Logger } from '../common/Logger';

/**
 * Persists GReader/FreshRSS ClientLogin tokens so a restart does not force a
 * fresh login (which costs a couple of network round-trips). Tokens live for
 * 30 days and are keyed by server+username. A 401 clears them so the client
 * re-authenticates.
 *
 * Storage is Asset Store Kit (OS-encrypted, device-bound) on devices that
 * expose the Asset syscap. Older builds kept the tokens as plain JSON in
 * Preferences; those entries are read once, migrated into Asset and deleted.
 * Preferences remains only as a fallback where Asset is unavailable
 * (Previewer / test VM).
 */
export interface CachedAuth {
  loginToken: string;
  actionToken: string;
  expiresAt: number;
}

const PREFS_NAME: string = 'readyou_greader_tokens';
const TOKEN_TTL_MS: number = 30 * 24 * 3600 * 1000;
const TOKEN_ALIAS_PREFIX: string = 'readyou_greader_';

function assetSupported(): boolean {
  try {
    return canIUse('SystemCapability.Security.Asset');
  } catch (error) {
    return false;
  }
}

function encodeUtf8(text: string): Uint8Array {
  return new util.TextEncoder().encodeInto(text);
}

function decodeUtf8(bytes: Uint8Array): string {
  return util.TextDecoder.create('utf-8', { ignoreBOM: true }).decodeToString(bytes);
}

class GReaderTokenStoreImpl {
  private pref?: preferences.Preferences;

  async init(context: common.Context): Promise<void> {
    if (this.pref) {
      return;
    }
    try {
      this.pref = await preferences.getPreferences(context, PREFS_NAME);
    } catch (error) {
      // Token cache is an optimisation only; ignore storage failures.
    }
  }

  private key(serverUrl: string, username: string): string {
    return `${serverUrl}|${username}`.replace(/[^\w-]/g, '_');
  }

  /** Short deterministic Asset alias; hashing keeps it under the 256-byte
   *  alias ceiling for long server URLs and never exposes the URL itself. */
  private alias(serverUrl: string, username: string): string {
    return `${TOKEN_ALIAS_PREFIX}${md5Hex(this.key(serverUrl, username))}`;
  }

  private assetQuery(serverUrl: string, username: string, withSecret: boolean): asset.AssetMap {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, encodeUtf8(this.alias(serverUrl, username)));
    query.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    if (withSecret) {
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
    }
    return query;
  }

  private readAsset(serverUrl: string, username: string): CachedAuth | undefined {
    if (!assetSupported()) {
      return undefined;
    }
    try {
      const results: Array<asset.AssetMap> =
        asset.querySync(this.assetQuery(serverUrl, username, true));
      if (results.length === 0) {
        return undefined;
      }
      const secret: Uint8Array | undefined =
        results[0].get(asset.Tag.SECRET) as Uint8Array | undefined;
      if (secret === undefined || secret.length === 0) {
        return undefined;
      }
      return JSON.parse(decodeUtf8(secret)) as CachedAuth;
    } catch (error) {
      const code: number = (error as BusinessError).code;
      if (code !== 24000002) {
        Logger.warn(`GReader token asset read failed: ${(error as Error).message}`);
      }
      return undefined;
    }
  }

  /** Returns true when the asset store accepted the write. */
  private writeAsset(serverUrl: string, username: string, auth: CachedAuth): boolean {
    if (!assetSupported()) {
      return false;
    }
    try {
      const aliasBytes: Uint8Array = encodeUtf8(this.alias(serverUrl, username));
      const secretBytes: Uint8Array = encodeUtf8(JSON.stringify(auth));
      const attr: asset.AssetMap = new Map();
      attr.set(asset.Tag.ALIAS, aliasBytes);
      attr.set(asset.Tag.SECRET, secretBytes);
      attr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      try {
        asset.addSync(attr);
      } catch (error) {
        if ((error as BusinessError).code !== 24000003) {
          throw error as Error;
        }
        const update: asset.AssetMap = new Map();
        update.set(asset.Tag.SECRET, secretBytes);
        asset.updateSync(this.assetQuery(serverUrl, username, false), update);
      }
      return true;
    } catch (error) {
      Logger.warn(`GReader token asset write failed: ${(error as Error).message}`);
      return false;
    }
  }

  private removeAsset(serverUrl: string, username: string): void {
    if (!assetSupported()) {
      return;
    }
    try {
      asset.removeSync(this.assetQuery(serverUrl, username, false));
    } catch (error) {
      const code: number = (error as BusinessError).code;
      if (code !== 24000002) {
        Logger.warn(`GReader token asset delete failed: ${(error as Error).message}`);
      }
    }
  }

  /** Legacy Preferences read/write/delete (fallback + migration source). */
  private async readPref(key: string): Promise<string | undefined> {
    if (!this.pref) {
      return undefined;
    }
    try {
      const raw: string = await this.pref.get(key, '') as string;
      return raw.length > 0 ? raw : undefined;
    } catch (error) {
      return undefined;
    }
  }

  private async writePref(key: string, raw: string): Promise<void> {
    if (!this.pref) {
      return;
    }
    try {
      await this.pref.put(key, raw);
      await this.pref.flush();
    } catch (error) {
      // Ignore storage failures.
    }
  }

  private async deletePref(key: string): Promise<void> {
    if (!this.pref) {
      return;
    }
    try {
      await this.pref.delete(key);
      await this.pref.flush();
    } catch (error) {
      // Ignore storage failures.
    }
  }

  async load(serverUrl: string, username: string): Promise<CachedAuth | undefined> {
    const key: string = this.key(serverUrl, username);
    const now: number = Date.now();
    // 1. OS vault first (current format).
    const stored: CachedAuth | undefined = this.readAsset(serverUrl, username);
    if (stored !== undefined) {
      if (!stored.expiresAt || stored.expiresAt <= now) {
        this.removeAsset(serverUrl, username);
        await this.deletePref(key);
        return undefined;
      }
      return stored;
    }
    // 2. Legacy plaintext Preferences entry: migrate into Asset, then delete.
    const raw: string | undefined = await this.readPref(key);
    if (raw === undefined) {
      return undefined;
    }
    let auth: CachedAuth;
    try {
      auth = JSON.parse(raw) as CachedAuth;
    } catch (error) {
      await this.deletePref(key);
      return undefined;
    }
    if (!auth.expiresAt || auth.expiresAt <= now) {
      await this.deletePref(key);
      return undefined;
    }
    if (this.writeAsset(serverUrl, username, auth)) {
      await this.deletePref(key);
    }
    return auth;
  }

  /** `ttlMs` defaults to the 30-day ClientLogin window; OAuth callers pass the
   *  access token's real lifetime so an expired token is refreshed instead of
   *  being served until the 30-day cap. */
  async save(
    serverUrl: string, username: string, loginToken: string, actionToken: string, ttlMs?: number
  ): Promise<void> {
    const lifetime: number = ttlMs !== undefined && ttlMs > 0 ? ttlMs : TOKEN_TTL_MS;
    const auth: CachedAuth = {
      loginToken: loginToken,
      actionToken: actionToken,
      expiresAt: Date.now() + lifetime,
    };
    const key: string = this.key(serverUrl, username);
    if (this.writeAsset(serverUrl, username, auth)) {
      // Drop any legacy plaintext copy left by an older build.
      await this.deletePref(key);
      return;
    }
    // Fallback only when Asset is unavailable (Previewer / test VM).
    await this.writePref(key, JSON.stringify(auth));
  }

  async clear(serverUrl: string, username: string): Promise<void> {
    this.removeAsset(serverUrl, username);
    await this.deletePref(this.key(serverUrl, username));
  }
}

export const gReaderTokenStore: GReaderTokenStoreImpl = new GReaderTokenStoreImpl();
