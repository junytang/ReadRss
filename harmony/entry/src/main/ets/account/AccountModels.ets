import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { buffer } from '@kit.ArkTS';
import { Logger } from '../common/Logger';
import { md5Hex } from '../common/Md5';
import { t } from '../common/I18n';

/** Account types. 1..6 mirror Android; Miniflux (7) is a HarmonyOS extension
 *  because Android only supports Miniflux through its GReader-compatible API. */
export enum AccountType {
  LOCAL = 1,
  FEVER = 2,
  GOOGLE_READER = 3,
  FRESH_RSS = 4,
  FEEDLY = 5,
  INOREADER = 6,
  MINIFLUX = 7,
}

export interface Account {
  id: string;
  name: string;
  type: AccountType;
  securityKey: string;
  updateAt: number | null;
  lastArticleId: string | null;
  syncInterval: number;
  syncOnStart: boolean;
  syncOnlyOnWiFi: boolean;
  syncOnlyWhenCharging: boolean;
  keepArchived: number;
  syncBlockList: string;
}

export interface AccountSyncFields {
  syncInterval: number;
  syncOnStart: boolean;
  syncOnlyOnWiFi: boolean;
  syncOnlyWhenCharging: boolean;
  keepArchived: number;
  syncBlockList: string;
}

export function defaultAccountFields(): AccountSyncFields {
  const result: AccountSyncFields = {
    syncInterval: 30,
    syncOnStart: false,
    syncOnlyOnWiFi: false,
    syncOnlyWhenCharging: false,
    keepArchived: 2592000000,
    syncBlockList: '',
  };
  return result;
}

/** JSON shape shared by all remote account types. The optional OAuth fields
 *  are only populated for AccountType.INOREADER: Inoreader has no password
 *  login, so it stores the user's own OAuth application id/secret, the
 *  redirect URI registered with Inoreader, and the long-lived refresh token.
 *  They are optional to keep older credential JSON (and tests/fixtures that
 *  build the four base fields) valid. */
export interface RemoteCredentials {
  serverUrl: string;
  username: string;
  password: string;
  clientCertificateAlias: string;
  oauthClientId?: string;
  oauthClientSecret?: string;
  oauthRefreshToken?: string;
  oauthRedirectUri?: string;
}

export function emptyCredentials(): RemoteCredentials {
  return { serverUrl: '', username: '', password: '', clientCertificateAlias: '' };
}

export function accountTypeName(type: AccountType): string {
  switch (type) {
    case AccountType.LOCAL: return 'Read You';
    case AccountType.FEVER: return 'Fever';
    case AccountType.GOOGLE_READER: return 'Google Reader';
    case AccountType.FRESH_RSS: return 'FreshRSS';
    case AccountType.FEEDLY: return 'Feedly';
    case AccountType.INOREADER: return 'Inoreader';
    case AccountType.MINIFLUX: return 'Miniflux';
    default: return t('account_type_unknown');
  }
}

/** Short label used in page headers: "本地" instead of the product name. */
export function accountTypeShortName(type: AccountType): string {
  return type === AccountType.LOCAL ? t('account_type_local') : accountTypeName(type);
}

export function isValidAccountType(type: number): boolean {
  return type >= 1 && type <= AccountType.MINIFLUX;
}

export function usesLocalService(type: AccountType): boolean {
  return type === AccountType.LOCAL || type === AccountType.FEEDLY;
}

// ----------------------------- ID conventions -----------------------------

export function dbId(accountId: string, remoteIdValue: string): string {
  return `${accountId}$${remoteIdValue}`;
}

/** Next account id. Mirrors Android's AUTOINCREMENT row id: an id is NEVER
 *  reused. max(existing)+1 alone recycled the highest id as soon as that
 *  account was deleted, so a sync still in flight for the deleted account
 *  could write rows that a later account created with the same id inherited
 *  (feed ids are `${accountId}$hash(url)`, so a re-import collided exactly).
 *  `seq` is a persisted high-water mark that keeps the id above every id ever
 *  handed out, not just the ones still present. */
export function allocateAccountId(existingIds: string[], seq: number): number {
  let next: number = seq > 1 ? seq : 1;
  for (const id of existingIds) {
    const value: number = Number.parseInt(id, 10);
    if (!Number.isNaN(value) && value + 1 > next) {
      next = value + 1;
    }
  }
  return next;
}

/** Account prefix of a db id ("${accountId}$…"). Malformed ids (no `$`, or an
 *  empty prefix) return '' so callers' account match simply skips them. */
export function accountPrefixOf(id: string): string {
  const index: number = id.indexOf('$');
  return index <= 0 ? '' : id.substring(0, index);
}

/** Android: String.dollarLast() = split("$").last() */
export function remoteId(id: string): string {
  const index: number = id.lastIndexOf('$');
  return index < 0 ? id : id.substring(index + 1);
}

// --------------------------- credential codec -----------------------------

const SECRET: string = "mJn':4Nbk};AMVFGEWiY!(8&gp1xOv@/";
export const EMPTY_SECURITY_KEY: string = 'CvJ1PKM8EW8=';

function desKeyBytes(): Uint8Array {
  const bytes: Uint8Array = new Uint8Array(8);
  for (let i = 0; i < 8; i++) {
    bytes[i] = SECRET.charCodeAt(i);
  }
  return bytes;
}

function toBytes(text: string): Uint8Array {
  // Pass the Buffer itself (not its underlying ArrayBuffer): ArkWeb's Buffer can
  // be a view with an offset, and new Uint8Array(buffer) then includes bytes
  // outside the string, corrupting the plaintext passed to the cipher.
  const buf = buffer.from(text, 'utf-8');
  return new Uint8Array(buf.buffer, 0, buf.length);
}

function fromBytes(bytes: Uint8Array): string {
  try {
    // Same reason: build the Buffer from the view, not from its backing store.
    return buffer.from(bytes).toString('utf-8');
  } catch (error) {
    Logger.warn(`Decode buffer failed: ${(error as Error).message}`);
    return '';
  }
}

/** Legacy credential codec (DES-ECB, key derived from the Android-compatible
 *  constant). Kept ONLY to decode rows written by older builds and migrate
 *  them into CredentialVault (Asset Store Kit); new credentials are never
 *  written with it on devices that provide the Asset syscap. */
export class CredentialCodec {
  private static key(): cryptoFramework.SymKey {
    try {
      const generator: cryptoFramework.SymKeyGenerator =
        cryptoFramework.createSymKeyGenerator('DES64');
      return generator.convertKeySync({ data: desKeyBytes() });
    } catch (error) {
      Logger.error(`Create symmetric key failed: ${(error as Error).message}`);
      throw error as Error;
    }
  }

  static encodeCredentials(credentials: RemoteCredentials): string {
    try {
      const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher('DES64|ECB|PKCS7');
      cipher.initSync(cryptoFramework.CryptoMode.ENCRYPT_MODE, CredentialCodec.key(), null);
      const encrypted: cryptoFramework.DataBlob =
        cipher.doFinalSync({ data: toBytes(JSON.stringify(credentials)) });
      return buffer.from(encrypted.data).toString('base64');
    } catch (error) {
      Logger.error(`Encode credentials failed: ${(error as Error).message}`);
      throw error as Error;
    }
  }

  static decodeCredentials(value: string): RemoteCredentials {
    const source: string = value.length > 0 ? value : EMPTY_SECURITY_KEY;
    try {
      const cipher: cryptoFramework.Cipher = cryptoFramework.createCipher('DES64|ECB|PKCS7');
      cipher.initSync(cryptoFramework.CryptoMode.DECRYPT_MODE, CredentialCodec.key(), null);
      const decoded = buffer.from(source, 'base64');
      const raw: Uint8Array = new Uint8Array(decoded.buffer, 0, decoded.length);
      const decrypted: cryptoFramework.DataBlob = cipher.doFinalSync({ data: raw });
      const parsed: RemoteCredentials = JSON.parse(fromBytes(decrypted.data)) as RemoteCredentials;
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
    } catch (error) {
      Logger.error(`Decode credentials failed: ${(error as Error).message}`);
      throw error as Error;
    }
  }

  /** Pure implementation: the Fever api_key must be correct on every device. */
  static md5Hex(text: string): string {
    return md5Hex(text);
  }
}

// ------------------------ GReader ID / stream helpers ----------------------

export const GR_PREFIX: string = 'tag:google.com,2005:reader/item/';

export function isLongItemId(id: string): boolean {
  return id.startsWith(GR_PREFIX) && id.substring(GR_PREFIX.length).length === 16;
}

function compareDecimalMagnitude(a: string, b: string): number {
  const left: string = a.replace(/^[+-]/, '').replace(/^0+/, '') || '0';
  const right: string = b.replace(/^[+-]/, '').replace(/^0+/, '') || '0';
  if (left.length !== right.length) return left.length < right.length ? -1 : 1;
  return left < right ? -1 : (left > right ? 1 : 0);
}

/** Mirrors Kotlin String.toLongOrNull(): accepts optional +/- and 64-bit range. */
export function isShortItemId(id: string): boolean {
  if (!/^[+-]?\d+$/.test(id)) return false;
  const positive: string = id.replace(/^[+-]/, '');
  return compareDecimalMagnitude(positive, '9223372036854775807') <= 0;
}

export function isValidItemId(id: string): boolean {
  return isLongItemId(id) || isShortItemId(id);
}

function decimalMultiplyAdd(value: string, multiplier: number, addend: number): string {
  let carry: number = addend;
  let result: string = '';
  for (let i = value.length - 1; i >= 0; i--) {
    const current: number = (value.charCodeAt(i) - 48) * multiplier + carry;
    result = String.fromCharCode(48 + (current % 10)) + result;
    carry = Math.floor(current / 10);
  }
  while (carry > 0) {
    result = String.fromCharCode(48 + (carry % 10)) + result;
    carry = Math.floor(carry / 10);
  }
  return result;
}

function decimalSubtract(a: string, b: string): string {
  let i: number = a.length - 1;
  let j: number = b.length - 1;
  let borrow: number = 0;
  let result: string = '';
  while (i >= 0) {
    let digit: number = a.charCodeAt(i) - 48 - borrow - (j >= 0 ? b.charCodeAt(j) - 48 : 0);
    if (digit < 0) {
      digit += 10;
      borrow = 1;
    } else {
      borrow = 0;
    }
    result = String.fromCharCode(48 + digit) + result;
    i--;
    j--;
  }
  const trimmed: string = result.replace(/^0+/, '');
  return trimmed.length === 0 ? '0' : trimmed;
}

/** Signed 64-bit hex → decimal, matching Kotlin hexToLong().toString() without BigInt. */
export function hexToSignedDecimal(hex: string): string {
  let unsigned: string = '0';
  for (let i = 0; i < hex.length; i++) {
    unsigned = decimalMultiplyAdd(unsigned, 16, parseInt(hex.charAt(i), 16));
  }
  if (hex.length === 16 && parseInt(hex.charAt(0), 16) >= 8) {
    let power: string = '1';
    for (let i = 0; i < 64; i++) {
      power = decimalMultiplyAdd(power, 2, 0);
    }
    return `-${decimalSubtract(power, unsigned)}`;
  }
  return unsigned;
}

export function shortItemId(id: string): string {
  if (!isLongItemId(id)) {
    return id;
  }
  return hexToSignedDecimal(id.substring(GR_PREFIX.length));
}

export function feedStreamId(feedId: string): string {
  return `feed/${feedId}`;
}

export function feedIdFromStreamId(streamId: string): string {
  return streamId.replace('feed/', '');
}

export function categoryStreamId(categoryId: string): string {
  return `user/-/label/${categoryId}`;
}

/** Android regex is unanchored: "user/[^/]+/label/".toRegex() */
export function categoryIdFromStreamId(streamId: string): string {
  return streamId.replace(/user\/[^/]+\/label\//, '');
}
