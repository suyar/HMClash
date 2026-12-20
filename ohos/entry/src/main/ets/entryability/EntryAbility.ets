import { FlutterAbility, FlutterEngine, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { AbilityConstant, Want, abilityAccessCtrl, appRecovery, bundleManager } from '@kit.AbilityKit';
import { BusinessError, settings } from '@kit.BasicServicesKit';
import { certificateManagerDialog } from '@kit.DeviceCertificateKit';
import lazy { antifraudPicker } from '@kit.DeviceSecurityKit';
import { util } from '@kit.ArkTS';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { connection, vpnExtension } from '@kit.NetworkKit';
import { wifiManager } from '@kit.ConnectivityKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';
import { HarmonyControls } from '../HarmonyControls';

export default class EntryAbility extends FlutterAbility implements MethodCallHandler {
  private host?: MethodChannel;
  private controls: HarmonyControls = new HarmonyControls();
  private catalog: string = '';
  private catalogExpiry: number = -1;
  private syncChannel?: MethodChannel;
  private syncRequest: string[] = [];
  private syncExpiry: number = -1;
  private pickingApps: boolean = false;
  private links?: MethodChannel;
  private pending: string[] = [];
  private listening: boolean = false;
  private observer?: connection.NetConnection;
  private sequence: number = 0;
  private timer: number = -1;
  private exitReason: number = 0;
  private exitTime: number = 0;
  private recovered: boolean = false;
  private wifiChanged?: (state: number) => void;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    this.exitReason = launchParam.lastExitReason;
    this.recovered = launchParam.launchReason === AbilityConstant.LaunchReason.APP_RECOVERY;
    if (deviceInfo.sdkApiVersion >= 18) {
      this.exitTime = launchParam.lastExitDetailInfo?.timestamp ?? 0;
    }
    try {
      appRecovery.setRestartWant({
        bundleName: bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).name,
        abilityName: 'EntryAbility'
      });
    } catch (_) {
      hilog.warn(0, 'HMClash', 'Application recovery unavailable');
    }
    super.onCreate(want, launchParam);
    this.receiveCatalog(want);
    this.controls.route(want, launchParam);
    this.routeLink(want);
  }

  onSaveState(reason: AbilityConstant.StateType, param: Record<string, Object>): AbilityConstant.OnSaveResult {
    if (reason === AbilityConstant.StateType.APP_RECOVERY) {
      return AbilityConstant.OnSaveResult.RECOVERY_AGREE;
    }
    return super.onSaveState(reason, param);
  }

  onForeground(): void {
    super.onForeground();
    if (this.observer) this.publishNetwork(++this.sequence);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onNewWant(want, launchParam);
    this.receiveCatalog(want);
    this.controls.route(want, launchParam);
    this.routeLink(want);
  }

  private receiveCatalog(want: Want): void {
    const value = want.parameters?.hmCatalog;
    if (want.deviceId || want.uri || typeof value !== 'string' || value.length > 126000 ||
      String(want.parameters?.['ohos.aafwk.param.callerUid']) !== '2000') return;
    const id = want.parameters?.hmSync;
    if (id !== undefined) {
      if (typeof id !== 'string' || !/^[a-f0-9]{16}$/.test(id) || this.syncRequest.length > 0) return;
      this.syncRequest = [id, value];
      this.syncExpiry = setTimeout(() => { this.syncRequest = []; }, 180000);
      this.syncChannel?.invokeMethod('available', null);
      return;
    }
    this.catalog = value;
    clearTimeout(this.catalogExpiry);
    this.catalogExpiry = setTimeout(() => { this.catalog = ''; }, 180000);
  }

  private routeLink(want: Want): void {
    const uri = want.uri;
    if (!uri || !/^(flclash|clash|clashmeta):\/\/install-config\?/i.test(uri)) return;
    if (this.listening && this.links) {
      this.links.invokeMethod('link', uri);
    } else {
      this.pending.push(uri);
    }
  }

  configureFlutterEngine(engine: FlutterEngine): void {
    super.configureFlutterEngine(engine);
    GeneratedPluginRegistrant.registerWith(engine);
    this.controls.attach(engine, this.context);
    this.host = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'flclash/harmony');
    this.host.setMethodCallHandler(this);
    this.syncChannel = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'flclash/harmonyCatalog');
    this.syncChannel.setMethodCallHandler(this);
    this.links = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'com.follow.hmclash/link');
    this.links.setMethodCallHandler(this);
  }

  cleanUpFlutterEngine(engine: FlutterEngine): void {
    this.controls.detach();
    this.host?.setMethodCallHandler(null);
    this.syncChannel?.setMethodCallHandler(null);
    this.syncChannel = undefined;
    this.links?.setMethodCallHandler(null);
    this.listening = false;
    this.unwatchNetwork();
    super.cleanUpFlutterEngine(engine);
  }

  private canPickApps(): boolean {
    if (deviceInfo.sdkApiVersion < 19 || !canIUse('SystemCapability.Security.Antifraud')) return false;
    try {
      return abilityAccessCtrl.createAtManager().checkAccessTokenSync(
        this.context.applicationInfo.accessTokenId, 'ohos.permission.USE_FRAUD_APP_PICKER'
      ) === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED;
    } catch (_) {
      return false;
    }
  }

  private async pickApps(result: MethodResult): Promise<void> {
    if (this.pickingApps || !this.canPickApps()) {
      result.error('apps', 'System app picker unavailable', null);
      return;
    }
    this.pickingApps = true;
    try {
      const selection = await antifraudPicker.selectFraudApp(this.context, { maxSelectNumber: 50 });
      const names = new Map<string, string>();
      for (const item of selection.appInfo ?? []) {
        if (item.bundleName && item.bundleName !== this.context.applicationInfo.name) {
          names.set(item.bundleName, item.label || item.bundleName);
        }
      }
      result.success(names);
    } catch (error) {
      result.error('apps', 'System app picker failed', (error as BusinessError).code ?? -1);
    } finally {
      this.pickingApps = false;
    }
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
    if (call.method === 'canPickApps') {
      result.success(this.canPickApps());
      return;
    }
    if (call.method === 'pickApps') {
      this.pickApps(result);
      return;
    }
    if (call.method === 'httpProxyEnabled') {
      connection.getDefaultHttpProxy().then((proxy: connection.HttpProxy) => {
        result.success(Boolean(proxy.host) && proxy.port > 0);
      }).catch(() => result.success(null));
      return;
    }
    if (call.method === 'openWlanSettings') {
      settings.openNetworkManagerSettings(this.context)
        .then((shown: boolean) => result.success(shown)).catch(() => result.success(false));
      return;
    }
    if (call.method === 'openCaSettings') {
      certificateManagerDialog.openCertificateManagerDialog(this.context,
        certificateManagerDialog.CertificateDialogPageType.PAGE_CA_CERTIFICATE)
        .then(() => result.success(true)).catch(() => result.success(false));
      return;
    }
    if (call.method === 'takeCatalogSync') {
      result.success(this.syncRequest);
      this.syncRequest = [];
      clearTimeout(this.syncExpiry);
      return;
    }
    if (call.method === 'catalogSyncResult') {
      const status = String(call.args);
      if (/^[a-f0-9]{16}:(failed|(?:ok|reload)(?::[0-9]+){4})$/.test(status)) {
        hilog.info(0, 'HMClash', 'CatalogSync %{public}s', status);
      }
      result.success(null);
      return;
    }
    if (call.method === 'takeCatalog') {
      result.success(this.catalog);
      this.catalog = '';
      clearTimeout(this.catalogExpiry);
      return;
    }
    if (call.method === 'lastExit') {
      result.success([this.exitReason, this.exitTime.toString(), this.recovered]);
      return;
    }
    if (call.method === 'wifiPermission') {
      const token = this.context.applicationInfo.accessTokenId;
      abilityAccessCtrl.createAtManager().checkAccessToken(token, 'ohos.permission.GET_WIFI_INFO')
        .then((status: abilityAccessCtrl.GrantStatus) => result.success(status === abilityAccessCtrl.GrantStatus.PERMISSION_GRANTED))
        .catch(() => result.success(false));
      return;
    }
    if (call.method === 'wifiSsid') {
      wifiManager.getLinkedInfo().then((info: wifiManager.WifiLinkedInfo) => {
        const ssid = info.ssid;
        result.success(ssid && ssid !== '<unknown ssid>' ? ssid : null);
      }).catch(() => result.success(null));
      return;
    }
    if (call.method === 'background') {
      this.context.moveAbilityToBackground().then(() => result.success(null))
        .catch((error: BusinessError) => result.error('background', 'Unable to minimize', error.code));
      return;
    }
    if (call.method === 'traffic') {
      hilog.info(0, 'HMClash', 'HTTPS probe %{public}s', String(call.args));
      result.success(null);
      return;
    }
    if (call.method === 'ipcPassed') {
      hilog.info(0, 'HMClash', 'VPN IPC probe passed');
      result.success(null);
      return;
    }
    if (call.method === 'startVpn' || call.method === 'stopVpn') {
      const want: Want = {
        bundleName: bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT).name,
        abilityName: 'HarmonyVpn'
      };
      const operation = call.method === 'startVpn' ?
        vpnExtension.startVpnExtensionAbility(want) : vpnExtension.stopVpnExtensionAbility(want);
      operation.then(() => result.success(null))
        .catch((error: BusinessError) => {
          hilog.error(0, 'HMClash', 'VPN operation failed %{public}d', error.code);
          result.error('vpn', 'VPN operation failed', error.code);
        });
      return;
    }
    if (call.method === 'loopbackPassed') {
      hilog.info(0, 'HMClash', 'HTTP loopback passed, SOCKS5 negotiated');
      result.success(null);
      return;
    }
    if (call.method === 'ready') {
      hilog.info(0, 'HMClash', 'Navigator ready, Core probe passed');
      result.success(null);
      return;
    }
    if (call.method === 'takeLinks') {
      this.listening = true;
      result.success(this.pending.splice(0));
      return;
    }
    if (call.method === 'watchNetwork' || call.method === 'unwatchNetwork') {
      this.unwatchNetwork();
      if (call.method === 'watchNetwork') this.watchNetwork();
      result.success(null);
      return;
    }
    if (call.method === 'scan') {
      scanBarcode.startScanForResult(this.context, {
        scanTypes: [scanCore.ScanType.QR_CODE],
        enableAlbum: true
      }).then((scan: scanBarcode.ScanResult) => result.success(scan.originalValue))
        .catch((error: BusinessError) => {
          if (error.code === 1000500002) result.success(null);
          else result.error('scan', 'Scan Kit failed', error.code);
        });
      return;
    }
    if (call.method === 'pickFile' || call.method === 'pickBundleFile' || call.method === 'saveFile') {
      const operation = call.method === 'saveFile' ? this.saveFile(call.args as string[]) :
        this.pickFile(call.method === 'pickBundleFile');
      operation.then((path: string | null) => result.success(path))
        .catch((error: BusinessError) => {
          hilog.warn(0, 'HMClash', 'Document operation failed %{public}d', error.code ?? -1);
          result.error('document', 'Document operation failed', error.code ?? -1);
        });
      return;
    }
    if (call.method === 'openUrl') {
      const url = String(call.args);
      if (!/^https?:\/\//i.test(url)) {
        result.success(false);
        return;
      }
      this.context.openLink(url, { appLinkingOnly: false })
        .then(() => result.success(true)).catch(() => result.success(false));
      return;
    }
    if (call.method === 'diagnose') {
      hilog.error(0, 'HMClash', '%{public}s', String(call.args));
      result.success(null);
      return;
    }
    if (call.method !== 'environment') {
      result.notImplemented();
      return;
    }
    try {
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_WITH_APPLICATION);
      const values = new Map<string, string | number>();
      values.set('bundle', info.name);
      values.set('catalogOwner', info.appInfo.uid.toString() + '-' + info.installTime.toString());
      values.set('version', info.versionName);
      values.set('build', info.versionCode);
      values.set('api', deviceInfo.sdkApiVersion);
      values.set('files', this.context.filesDir);
      values.set('cache', this.context.cacheDir);
      values.set('temp', this.context.tempDir);
      result.success(values);
    } catch (e) {
      result.error('environment', String(e), null);
    }
  }

  private watchNetwork(): void {
    if (this.observer) this.unwatchNetwork();
    const observer = connection.createNetConnection();
    this.observer = observer;
    const changed = (): void => {
      if (this.observer !== observer) return;
      const generation = ++this.sequence;
      clearTimeout(this.timer);
      this.timer = setTimeout(() => this.publishNetwork(generation), 200);
    };
    observer.on('netAvailable', changed);
    observer.on('netLost', changed);
    observer.on('netCapabilitiesChange', changed);
    observer.on('netConnectionPropertiesChange', changed);
    try {
      this.wifiChanged = changed;
      wifiManager.on('wifiConnectionChange', changed);
    } catch (_) {
      this.wifiChanged = undefined;
    }
    observer.register((error) => {
      if (error) hilog.warn(0, 'HMClash', 'Network observer unavailable');
      changed();
    });
  }

  private unwatchNetwork(): void {
    ++this.sequence;
    clearTimeout(this.timer);
    if (this.wifiChanged) {
      try {
        wifiManager.off('wifiConnectionChange', this.wifiChanged);
      } catch (_) {
        hilog.warn(0, 'HMClash', 'Wi-Fi observer cleanup failed');
      }
      this.wifiChanged = undefined;
    }
    this.observer?.unregister(() => {});
    this.observer = undefined;
  }

  private async publishNetwork(generation: number): Promise<void> {
    let wifi = false;
    let vpn = false;
    let servers: string[] = [];
    try {
      const net = await connection.getDefaultNet();
      const capabilities = await connection.getNetCapabilities(net);
      wifi = capabilities.bearerTypes.includes(connection.NetBearType.BEARER_WIFI);
      vpn = capabilities.bearerTypes.includes(connection.NetBearType.BEARER_VPN);
      const properties = await connection.getConnectionProperties(net);
      const addresses = properties.dnses.map((entry: connection.NetAddress) => entry.address.trim())
        .filter((address: string) => address.length > 0);
      servers = Array.from(new Set<string>(addresses));
    } catch (_) {
      servers = [];
    }
    if (this.sequence !== generation) return;
    if (vpn && !wifi) {
      try {
        wifi = wifiManager.isConnected();
      } catch (_) {
        wifi = false;
      }
    }
    const state = new Map<string, boolean | string[]>();
    state.set('wifi', wifi);
    state.set('vpn', vpn);
    state.set('dns', servers);
    this.host?.invokeMethod('network', state);
  }

  private async pickFile(bundleList: boolean): Promise<string | null> {
    const dialog = new picker.DocumentViewPicker(this.context);
    const chosen = await dialog.select({ maxSelectNumber: 1 });
    if (!chosen.length) return null;
    const input = await fs.open(chosen[0], fs.OpenMode.READ_ONLY);
    try {
      if (bundleList && (await fs.stat(input.fd)).size > 512 * 1024) throw new Error('List too large');
      const name = bundleList ? 'applications.txt' : input.name;
      if (!name || name === '.' || name === '..' || name.includes('/')) {
        throw new Error('Invalid file name');
      }
      const directory = this.context.tempDir + '/import-' + util.generateRandomUUID();
      await fs.mkdir(directory);
      const path = directory + '/' + name;
      try {
        await fs.copyFile(input.fd, path);
        return path;
      } catch (error) {
        await fs.rmdir(directory);
        throw error as Error;
      }
    } finally {
      await fs.close(input);
    }
  }

  private async saveFile(args: string[]): Promise<string | null> {
    const name = args[0];
    const path = args[1];
    if (!path.startsWith(this.context.tempDir + '/export-') ||
      !/^\/export-[A-Za-z0-9_-]+\/data$/.test(path.substring(this.context.tempDir.length))) {
      throw new Error('Invalid export path');
    }
    const dialog = new picker.DocumentViewPicker(this.context);
    const chosen = await dialog.save({ newFileNames: [name] });
    if (!chosen.length) return null;
    const output = await fs.open(chosen[0], fs.OpenMode.READ_WRITE | fs.OpenMode.TRUNC);
    try {
      await fs.copyFile(path, output.fd);
      return chosen[0];
    } finally {
      await fs.close(output);
    }
  }
}
