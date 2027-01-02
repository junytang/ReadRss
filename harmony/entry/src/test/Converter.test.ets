import { describe, it, expect } from '@ohos/hypium';
import { ArticleImageConverter } from '../main/ets/common/ArticleImageConverter';
import { pendingStatusRegistry } from '../main/ets/rss/PendingStatusRegistry';
import { defaultSettings } from '../main/ets/model/Models';
import { settingsStore } from '../main/ets/data/SettingsStore';

export default function converterTest(): void {
  describe('ArticleImageConverter', () => {
    it('isVirtualUrl detects the AVIF marker', 0, () => {
      expect(ArticleImageConverter.isVirtualUrl('https://x/__ry_avif__/abc.jpg')).assertTrue();
      expect(ArticleImageConverter.isVirtualUrl('https://x/normal.jpg')).assertFalse();
    });

    it('keyFromUrl extracts the key after the marker', 0, () => {
      expect(ArticleImageConverter.keyFromUrl('https://x/__ry_avif__/abc.jpg')).assertEqual('abc.jpg');
    });

    it('getBytes returns undefined for unknown key', 0, () => {
      expect(ArticleImageConverter.getBytes('nonexistent-key-xyz')).assertUndefined();
    });

    it('getBytes rejects keys that are not converter hashes', 0, () => {
      expect(ArticleImageConverter.getBytes('../../secret')).assertUndefined();
      expect(ArticleImageConverter.getBytes('abc.jpg')).assertUndefined();
    });

    it('AVIF proxy is on by default so AVIF images render', 0, () => {
      expect(defaultSettings().avifProxyEnabled).assertTrue();
    });

    it('isAvifUrl matches only AVIF image paths', 0, () => {
      expect(ArticleImageConverter.isAvifUrl('https://x/a.avif')).assertTrue();
      expect(ArticleImageConverter.isAvifUrl('https://x/a.avif?w=1')).assertTrue();
      expect(ArticleImageConverter.isAvifUrl('https://x/a.AVIF')).assertTrue();
      expect(ArticleImageConverter.isAvifUrl('https://x/a.jpg')).assertFalse();
      expect(ArticleImageConverter.isAvifUrl('https://x/a.avif.jpg')).assertFalse();
    });

    it('thumbnailUrl routes AVIF thumbnails through the JPEG proxy', 0, async () => {
      await settingsStore.setAvifProxyEnabled(true);
      expect(ArticleImageConverter.thumbnailUrl('https://x/a.jpg')).assertEqual('https://x/a.jpg');
      const proxied: string = ArticleImageConverter.thumbnailUrl('https://x/a.avif');
      expect(proxied.indexOf('images.weserv.nl') > 0).assertTrue();
      expect(proxied.indexOf('output=jpeg') > 0).assertTrue();
      // Opting out returns the original URL: no proxy request is made.
      await settingsStore.setAvifProxyEnabled(false);
      expect(ArticleImageConverter.thumbnailUrl('https://x/a.avif')).assertEqual('https://x/a.avif');
      await settingsStore.setAvifProxyEnabled(true);
    });
  });

  describe('PendingStatusRegistry', () => {
    it('add / has / remove semantics with unique ids', 0, () => {
      const id: string = 'probe-registry-' + Date.now().toString();
      expect(pendingStatusRegistry.has(id)).assertFalse();
      pendingStatusRegistry.add(id);
      expect(pendingStatusRegistry.has(id)).assertTrue();
      pendingStatusRegistry.remove(id);
      expect(pendingStatusRegistry.has(id)).assertFalse();
    });
  });
}
