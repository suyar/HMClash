import { FlutterEngine, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { AbilityConstant, common, Want } from '@kit.AbilityKit';
import { util } from '@kit.ArkTS';
import { deviceInfo } from '@kit.BasicServicesKit';
import { notificationManager } from '@kit.NotificationKit';

export class HarmonyControls implements MethodCallHandler {
  private channel?: MethodChannel;
  private context?: common.UIAbilityContext;
  private ready: boolean = false;
  private pending: string[] = [];
  private token: string = '';
  attach(engine: FlutterEngine, context: common.UIAbilityContext): void {
    this.context = context;
    this.channel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'flclash/harmonyControls');
    this.channel.setMethodCallHandler(this);
    this.token = '';
  }

  detach(): void {
    this.ready = false;
    this.channel?.setMethodCallHandler(null);
    this.channel = undefined;
    this.context = undefined;
    this.token = '';
  }

  route(want: Want, launch: AbilityConstant.LaunchParam): void {
    if (want.uri || want.deviceId) return;
    const desktop = deviceInfo.sdkApiVersion >= 20 &&
      launch.launchReasonMessage === AbilityConstant.REASON_MESSAGE_DESKTOP_SHORTCUT;
    // SceneBoard on API 26 supplies the system-assigned caller but omits the shortcut reason.
    const sceneBoard = want.parameters?.['ohos.aafwk.param.callerBundleName'] === 'com.ohos.sceneboard';
    let command = '';
    if (this.token && want.parameters?.hmStop === this.token) {
      command = 'stop';
      this.token = '';
    } else if (desktop || sceneBoard) {
      const value = want.parameters?.hmControl;
      if (value === 'start' || value === 'stop' || value === 'toggle') command = value as string;
    }
    if (!command) return;
    if (this.ready) this.channel?.invokeMethod('control', command);
    else this.pending.push(command);
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'listen') {
      this.ready = true;
      result.success(this.pending.splice(0));
    } else if (call.method === 'permission' || call.method === 'request' || call.method === 'settings') {
      this.permission(call.method).then((enabled: boolean) => result.success(enabled))
        .catch(() => result.success(false));
    } else if (call.method === 'status') {
      if (call.args !== true) this.token = '';
      else if (!this.token) this.token = util.generateRandomUUID();
      result.success(this.token);
    } else {
      result.notImplemented();
    }
  }

  private async permission(method: string): Promise<boolean> {
    if (this.context && method === 'settings') {
      if (deviceInfo.sdkApiVersion >= 26) {
        await notificationManager.openNotificationSettingsWithResult(this.context);
      } else {
        await notificationManager.openNotificationSettings(this.context);
      }
    } else if (this.context && method === 'request' && !await notificationManager.isNotificationEnabled()) {
      await notificationManager.requestEnableNotification(this.context);
    }
    return notificationManager.isNotificationEnabled();
  }
}
