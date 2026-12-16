import { AbilityStage, appRecovery } from '@kit.AbilityKit';

export default class RecoveryStage extends AbilityStage {
  onCreate(): void {
    appRecovery.enableAppRecovery();
  }
}
