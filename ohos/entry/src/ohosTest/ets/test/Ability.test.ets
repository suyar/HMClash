import { bundleManager } from '@kit.AbilityKit';
import { describe, it, expect } from '@ohos/hypium';

export default function abilityTest(): void {
  describe('IsolatedBundle', () => {
    it('hasTheDevelopmentIdentity', 0, () => {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      expect(info.name).assertEqual('com.follow.hmclash');
      expect(info.versionName).assertEqual('0.9.5');
    });
  });
}
