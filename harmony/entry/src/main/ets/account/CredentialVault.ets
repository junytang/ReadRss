import { asset } from '@kit.AssetStoreKit';
import { util } from '@kit.ArkTS';
import { BusinessError } from '@kit.BasicServicesKit';
import { CredentialCodec, RemoteCredentials } from './AccountModels';
import { database } from '../data/Database';
import { Logger } from '../common/Logger';
import { t } from '../common/I18n';

/**
 * Credential storage backed by Asset Store Kit.
 *
 * Account passwords and API tokens used to live in the `account.security_key`
 * column as DES-ECB ciphertext under a key hardcoded in the app binary — anyone
 * with the HAP or a device backup could decrypt every credential. New writes
 * now go through the OS key-asset service (asset.addSync/querySync), which
 * keeps the secret encrypted by the system and tied to this app/device. The DB
 * column only stores a non-secret marker (`asset:v1:<accountId>`).
 *
 * Rows written by older builds still carry a DES `securityKey`. get() decodes
 * them with the legacy codec and migrates the secret into Asset on first use.
 * CredentialCodec stays as that read-only migration path (and still runs in
 * environments without the Asset syscap, e.g. the Previewer/test VM, where
 * encoding falls back to it so the app remains usable).
 */

export const VAULT_KEY_PREFIX: string = 'asset:v1:';
const ACCOUNT_ALIAS_PREFIX: string = 'readyou_account_';
/** Non-vault fallback marker used only where the Asset syscap is missing
 *  (Previewer / test VM): base64 obfuscation, never written on a real device. */
const NAMED_FALLBACK_PREFIX: string = 'b64:';
/** Asset caps one secret at 1024 bytes; keep headroom for wrapper metadata. */
const MAX_SECRET_BYTES: number = 1000;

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

function accountAlias(accountId: string): string {
  return `${ACCOUNT_ALIAS_PREFIX}${accountId}`;
}

function base64EncodeText(text: string): string {
  try {
    return new util.Base64Helper().encodeToStringSync(encodeUtf8(text));
  } catch (error) {
    return '';
  }
}

function base64DecodeText(text: string): string {
  try {
    const bytes: Uint8Array = new util.Base64Helper().decodeSync(text);
    return decodeUtf8(bytes);
  } catch (error) {
    return '';
  }
}

function isAlreadyExists(error: BusinessError): boolean {
  return error.code === 24000003;
}

function isNotFound(error: BusinessError): boolean {
  return error.code === 24000002;
}

function normalizeCredentials(parsed: RemoteCredentials): RemoteCredentials {
  return {
    serverUrl: parsed.serverUrl ?? '',
    username: parsed.username ?? '',
    password: parsed.password ?? '',
    clientCertificateAlias: parsed.clientCertificateAlias ?? '',
    oauthClientId: parsed.oauthClientId ?? '',
    oauthClientSecret: parsed.oauthClientSecret ?? '',
    oauthRefreshToken: parsed.oauthRefreshToken ?? '',
    oauthRedirectUri: parsed.oauthRedirectUri ?? '',
  };
}

export class CredentialVault {
  /** True when the DB value is a vault marker rather than legacy ciphertext. */
  static isVaultKey(securityKey: string): boolean {
    return securityKey.startsWith(VAULT_KEY_PREFIX);
  }

  /** Marker stored in `account.security_key` for a vault-backed account. */
  static markerFor(accountId: string): string {
    return `${VAULT_KEY_PREFIX}${accountId}`;
  }

  /** Store (or replace) the account's credentials; returns the DB marker. */
  static put(accountId: string, credentials: RemoteCredentials): string {
    if (!assetSupported()) {
      // Previewer / test VM: no Asset syscap, keep the legacy format so the
      // surrounding flows still function there.
      return CredentialCodec.encodeCredentials(credentials);
    }
    const secret: Uint8Array = encodeUtf8(JSON.stringify(credentials));
    if (secret.length > MAX_SECRET_BYTES) {
      throw new Error(t('error_credential_too_long'));
    }
    const aliasBytes: Uint8Array = encodeUtf8(accountAlias(accountId));
    const addAttr: asset.AssetMap = new Map();
    addAttr.set(asset.Tag.ALIAS, aliasBytes);
    addAttr.set(asset.Tag.SECRET, secret);
    addAttr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    try {
      asset.addSync(addAttr);
    } catch (error) {
      if (!isAlreadyExists(error as BusinessError)) {
        Logger.error(`Credential vault write failed: ${(error as Error).message}`);
        throw error as Error;
      }
      // Same account id/alias updated (edit credentials): replace the secret.
      const update: asset.AssetMap = new Map();
      update.set(asset.Tag.SECRET, secret);
      asset.updateSync(CredentialVault.query(accountId), update);
    }
    return CredentialVault.markerFor(accountId);
  }

  /** Read credentials for an account, migrating legacy DES rows on the way. */
  static get(accountId: string, securityKey: string): RemoteCredentials {
    if (CredentialVault.isVaultKey(securityKey)) {
      const stored: RemoteCredentials | undefined = CredentialVault.read(accountId);
      if (stored === undefined) {
        throw new Error(t('error_credential_read_failed'));
      }
      return stored;
    }
    // Legacy DES row: decode once, then migrate into the OS vault.
    const legacy: RemoteCredentials = CredentialCodec.decodeCredentials(securityKey);
    if (assetSupported()) {
      try {
        const marker: string = CredentialVault.put(accountId, legacy);
        database.updateAccountSecurityKey(accountId, marker).catch((error: Error) => {
          Logger.warn(`Credential migration marker persist failed: ${error.message}`);
        });
      } catch (error) {
        Logger.warn(`Credential migration skipped: ${(error as Error).message}`);
      }
    }
    return legacy;
  }

  private static read(accountId: string): RemoteCredentials | undefined {
    if (!assetSupported()) {
      return undefined;
    }
    try {
      const query: asset.AssetMap = new Map();
      query.set(asset.Tag.ALIAS, encodeUtf8(accountAlias(accountId)));
      query.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const results: Array<asset.AssetMap> = asset.querySync(query);
      if (results.length === 0) {
        return undefined;
      }
      const secret: Uint8Array | undefined = results[0].get(asset.Tag.SECRET) as Uint8Array | undefined;
      if (secret === undefined || secret.length === 0) {
        return undefined;
      }
      return normalizeCredentials(JSON.parse(decodeUtf8(secret)) as RemoteCredentials);
    } catch (error) {
      const code: number = (error as BusinessError).code;
      if (code !== 24000002) {
        Logger.warn(`Credential vault read failed: ${(error as Error).message}`);
      }
      return undefined;
    }
  }

  /** Delete the stored secret when an account is removed (best effort). */
  static remove(accountId: string): void {
    if (accountId.length === 0 || !assetSupported()) {
      return;
    }
    try {
      asset.removeSync(CredentialVault.query(accountId));
    } catch (error) {
      if (!isNotFound(error as BusinessError)) {
        Logger.warn(`Credential vault delete failed: ${(error as Error).message}`);
      }
    }
  }

  /** Store an arbitrary named secret (per-feed HTTP password or custom request
   *  headers) under its own vault alias. Returns the marker persisted in the
   *  feed row; '' when `secretText` is empty. */
  static putNamedSecret(aliasName: string, secretText: string): string {
    if (secretText.length === 0) {
      CredentialVault.removeNamedSecret(aliasName);
      return '';
    }
    if (!assetSupported()) {
      return `${NAMED_FALLBACK_PREFIX}${base64EncodeText(secretText)}`;
    }
    const secret: Uint8Array = encodeUtf8(secretText);
    if (secret.length > MAX_SECRET_BYTES) {
      throw new Error(t('error_credential_too_long'));
    }
    const addAttr: asset.AssetMap = new Map();
    addAttr.set(asset.Tag.ALIAS, encodeUtf8(aliasName));
    addAttr.set(asset.Tag.SECRET, secret);
    addAttr.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    try {
      asset.addSync(addAttr);
    } catch (error) {
      if (!isAlreadyExists(error as BusinessError)) {
        Logger.error(`Credential vault write failed: ${(error as Error).message}`);
        throw error as Error;
      }
      const update: asset.AssetMap = new Map();
      update.set(asset.Tag.SECRET, secret);
      asset.updateSync(CredentialVault.queryAlias(aliasName), update);
    }
    return `${VAULT_KEY_PREFIX}${aliasName}`;
  }

  /** Read back a named secret written by putNamedSecret(). '' when missing. */
  static getNamedSecret(aliasName: string, marker: string): string {
    if (marker.length === 0) {
      return '';
    }
    if (marker.startsWith(NAMED_FALLBACK_PREFIX)) {
      return base64DecodeText(marker.substring(NAMED_FALLBACK_PREFIX.length));
    }
    if (!marker.startsWith(VAULT_KEY_PREFIX) || !assetSupported()) {
      return '';
    }
    try {
      const query: asset.AssetMap = CredentialVault.queryAlias(aliasName);
      query.set(asset.Tag.RETURN_TYPE, asset.ReturnType.ALL);
      const results: Array<asset.AssetMap> = asset.querySync(query);
      if (results.length === 0) {
        return '';
      }
      const secret: Uint8Array | undefined = results[0].get(asset.Tag.SECRET) as Uint8Array | undefined;
      if (secret === undefined || secret.length === 0) {
        return '';
      }
      return decodeUtf8(secret);
    } catch (error) {
      const code: number = (error as BusinessError).code;
      if (code !== 24000002) {
        Logger.warn(`Credential vault read failed: ${(error as Error).message}`);
      }
      return '';
    }
  }

  static removeNamedSecret(aliasName: string): void {
    if (aliasName.length === 0 || !assetSupported()) {
      return;
    }
    try {
      asset.removeSync(CredentialVault.queryAlias(aliasName));
    } catch (error) {
      if (!isNotFound(error as BusinessError)) {
        Logger.warn(`Credential vault delete failed: ${(error as Error).message}`);
      }
    }
  }

  private static queryAlias(aliasName: string): asset.AssetMap {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, encodeUtf8(aliasName));
    query.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    return query;
  }

  private static query(accountId: string): asset.AssetMap {
    const query: asset.AssetMap = new Map();
    query.set(asset.Tag.ALIAS, encodeUtf8(accountAlias(accountId)));
    query.set(asset.Tag.ACCESSIBILITY, asset.Accessibility.DEVICE_FIRST_UNLOCKED);
    return query;
  }
}
