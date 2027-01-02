import { AccountType } from '../account/AccountModels';

/** Official artwork per protocol. All assets are monochrome paths so the menu
 *  and the account list can tint them with the theme's highlight color.
 *  - Fever / FreshRSS: the brand drawables shipped with the Android ReadYou app.
 *  - Miniflux: the glyph from the official miniflux/v2 icon.svg.
 *  - Local: Material "smartphone".
 *  - Google Reader: glyph from the official logo on Wikipedia
 *    (File:Google_Reader_logo.png). */
export function accountTypeIcon(type: AccountType): Resource {
  switch (type) {
    case AccountType.LOCAL:
      return $r('app.media.ic_account_local');
    case AccountType.FEVER:
      return $r('app.media.ic_account_fever');
    case AccountType.MINIFLUX:
      return $r('app.media.ic_account_miniflux');
    case AccountType.FRESH_RSS:
      return $r('app.media.ic_account_freshrss');
    case AccountType.GOOGLE_READER:
      return $r('app.media.ic_account_greader');
    case AccountType.INOREADER:
      return $r('app.media.ic_account_inoreader');
    default:
      return $r('app.media.ic_account_greader');
  }
}


