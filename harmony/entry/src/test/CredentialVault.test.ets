import { describe, it, expect, MockKit, when } from '@ohos/hypium';
import { CredentialVault, VAULT_KEY_PREFIX } from '../main/ets/account/CredentialVault';
import { CredentialCodec, RemoteCredentials } from '../main/ets/account/AccountModels';

export default function credentialVaultTest(): void {
  describe('CredentialVault markers', () => {
    it('marker round-trips through isVaultKey', 0, () => {
      const marker: string = CredentialVault.markerFor('7');
      expect(marker.startsWith(VAULT_KEY_PREFIX)).assertTrue();
      expect(CredentialVault.isVaultKey(marker)).assertTrue();
      // Legacy DES ciphertext is base64 and never starts with the marker.
      expect(CredentialVault.isVaultKey('CvJ1PKM8EW8=')).assertFalse();
      expect(CredentialVault.isVaultKey('')).assertFalse();
    });
  });

  describe('CredentialVault legacy read path', () => {
    it('decodes a legacy DES row through the legacy codec', 0, () => {
      const mock: MockKit = new MockKit();
      const creds: RemoteCredentials = {
        serverUrl: 'https://legacy.example', username: 'alice',
        password: 'pw', clientCertificateAlias: '',
      };
      const decode = mock.mockFunc(CredentialCodec, CredentialCodec.decodeCredentials);
      when(decode)('LEGACY_DES').afterReturn(creds);
      const got: RemoteCredentials = CredentialVault.get('1', 'LEGACY_DES');
      expect(got.serverUrl).assertEqual('https://legacy.example');
      expect(got.username).assertEqual('alice');
      expect(got.password).assertEqual('pw');
      mock.clear(CredentialCodec);
    });

    it('a vault marker without a readable asset fails loudly', 0, () => {
      let failed: boolean = false;
      try {
        CredentialVault.get('missing-account', CredentialVault.markerFor('missing-account'));
      } catch (error) {
        failed = (error as Error).message.indexOf('error_credential_read_failed') >= 0;
      }
      expect(failed).assertTrue();
    });

    it('remove is a safe no-op when no asset exists', 0, () => {
      CredentialVault.remove('nobody');
      CredentialVault.remove('');
      expect(true).assertTrue();
    });
  });
}
