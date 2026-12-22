import { preferences } from '@kit.ArkData';
import { common } from '@kit.AbilityKit';

export const PRIVACY_POLICY_VERSION: number = 1;

export class PrivacyConsent {
  private prefs: preferences.Preferences;

  constructor(context: common.Context) {
    this.prefs = preferences.getPreferencesSync(context, { name: 'fpvmonitor_privacy' });
  }

  acceptedVersion(): number {
    try {
      return this.prefs.getSync('accepted_version', 0) as number;
    } catch (error) {
      return 0;
    }
  }

  accept(version: number): void {
    try {
      this.prefs.putSync('accepted_version', version);
      this.prefs.flushSync();
    } catch (error) {
    }
  }
}
