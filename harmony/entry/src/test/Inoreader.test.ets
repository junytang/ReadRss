import { describe, it, expect } from '@ohos/hypium';
import {
  INOREADER_DEFAULT_REDIRECT_URI,
  buildInoreaderAuthUrl,
  inoreaderTokenIdentity,
  isInoreaderCallbackUrl,
  isInoreaderRedirectUri,
  parseInoreaderCallback,
} from '../main/ets/rss/InoreaderOAuth';

export default function inoreaderTest(): void {
  describe('Inoreader OAuth helpers', () => {
    it('builds the authorization URL with every required parameter', 0, () => {
      const url: string = buildInoreaderAuthUrl('1000000604', INOREADER_DEFAULT_REDIRECT_URI, 'state123');
      expect(url.startsWith('https://www.inoreader.com/oauth2/auth?')).assertTrue();
      expect(url.indexOf('client_id=1000000604') >= 0).assertTrue();
      expect(url.indexOf('redirect_uri=https%3A%2F%2Flocalhost%2Foauth2redirect') >= 0).assertTrue();
      expect(url.indexOf('response_type=code') >= 0).assertTrue();
      expect(url.indexOf('scope=read%20write') >= 0).assertTrue();
      expect(url.indexOf('state=state123') >= 0).assertTrue();
    });

    it('accepts https redirects and localhost http only', 0, () => {
      expect(isInoreaderRedirectUri('https://localhost/oauth2redirect')).assertTrue();
      expect(isInoreaderRedirectUri('https://example.com/callback')).assertTrue();
      expect(isInoreaderRedirectUri('http://localhost:14488/cb')).assertTrue();
      expect(isInoreaderRedirectUri('http://127.0.0.1:8080/cb')).assertTrue();
      // Inoreader rejects plain http for non-localhost hosts.
      expect(isInoreaderRedirectUri('http://example.com/callback')).assertFalse();
      expect(isInoreaderRedirectUri('https://')).assertFalse();
      expect(isInoreaderRedirectUri('')).assertFalse();
    });

    it('matches only the configured redirect URL', 0, () => {
      const redirect: string = 'https://localhost/oauth2redirect';
      expect(isInoreaderCallbackUrl('https://localhost/oauth2redirect?code=abc&state=s', redirect)).assertTrue();
      expect(isInoreaderCallbackUrl('https://localhost/oauth2redirect/?code=abc', redirect)).assertTrue();
      expect(isInoreaderCallbackUrl('https://localhost/oauth2redirect', redirect)).assertTrue();
      expect(isInoreaderCallbackUrl('https://localhost/oauth2redirect-evil?code=abc', redirect)).assertFalse();
      expect(isInoreaderCallbackUrl('https://evil.example/?code=abc', redirect)).assertFalse();
      expect(isInoreaderCallbackUrl('', redirect)).assertFalse();
    });

    it('parses code and state from the callback query', 0, () => {
      const redirect: string = 'https://localhost/oauth2redirect';
      const cb = parseInoreaderCallback(
        'https://localhost/oauth2redirect?code=4%2F0Axyz&state=st%2B1', redirect
      );
      expect(cb.code).assertEqual('4/0Axyz');
      expect(cb.state).assertEqual('st+1');
      expect(cb.error).assertEqual('');
    });

    it('parses OAuth errors from the callback query', 0, () => {
      const redirect: string = 'http://localhost:14488/cb';
      const cb = parseInoreaderCallback(
        'http://localhost:14488/cb?error=access_denied&error_description=User+denied+access', redirect
      );
      expect(cb.error).assertEqual('access_denied');
      expect(cb.errorDescription).assertEqual('User denied access');
      expect(cb.code).assertEqual('');
    });

    it('returns an empty result for a non-matching URL', 0, () => {
      const cb = parseInoreaderCallback('https://other.example/?code=x', 'https://localhost/oauth2redirect');
      expect(cb.code).assertEqual('');
      expect(cb.error).assertEqual('');
    });

    it('scopes token cache keys by client id and user', 0, () => {
      expect(inoreaderTokenIdentity('app1', 'a@example.com'))
        .assertEqual('inoreader:app1:a@example.com');
      expect(inoreaderTokenIdentity('app2', 'a@example.com')
        === inoreaderTokenIdentity('app1', 'a@example.com')).assertFalse();
    });
  });
}
