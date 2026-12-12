import { FlutterAbility, FlutterEngine, MethodCall, MethodCallHandler, MethodChannel, MethodResult } from '@ohos/flutter_ohos';
import { AbilityConstant, Want, bundleManager } from '@kit.AbilityKit';
import { BusinessError } from '@kit.BasicServicesKit';
import { scanBarcode, scanCore } from '@kit.ScanKit';
import { connection, vpnExtension } from '@kit.NetworkKit';
import { deviceInfo } from '@kit.BasicServicesKit';
import { fileIo as fs, picker } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { GeneratedPluginRegistrant } from '../plugins/GeneratedPluginRegistrant';

export default class EntryAbility extends FlutterAbility implements MethodCallHandler {
  private host?: MethodChannel;
  private links?: MethodChannel;
  private pending: string[] = [];
  private listening: boolean = false;
  private observer?: connection.NetConnection;
  private sequence: number = 0;
  private timer: number = -1;

  onCreate(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onCreate(want, launchParam);
    this.routeLink(want);
  }

  onNewWant(want: Want, launchParam: AbilityConstant.LaunchParam): void {
    super.onNewWant(want, launchParam);
    this.routeLink(want);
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
    this.host = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'flclash/harmony');
    this.host.setMethodCallHandler(this);
    this.links = new MethodChannel(engine.getDartExecutor().getBinaryMessenger(), 'com.follow.hmclash/link');
    this.links.setMethodCallHandler(this);
  }

  cleanUpFlutterEngine(engine: FlutterEngine): void {
    this.host?.setMethodCallHandler(null);
    this.links?.setMethodCallHandler(null);
    this.listening = false;
    this.unwatchNetwork();
    super.cleanUpFlutterEngine(engine);
  }

  onMethodCall(call: MethodCall, result: MethodResult): void {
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
        abilityName: 'HarmonyVpn',
        parameters: { nonce: String(call.args) }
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
    if (call.method === 'pickFile' || call.method === 'saveFile') {
      const operation = call.method === 'pickFile' ? this.pickFile() : this.saveFile(call.args as string[]);
      operation.then((path: string | null) => result.success(path))
        .catch(() => result.error('document', 'Document operation failed', null));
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
      const info = bundleManager.getBundleInfoForSelfSync(bundleManager.BundleFlag.GET_BUNDLE_INFO_DEFAULT);
      const values = new Map<string, string | number>();
      values.set('bundle', info.name);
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
    observer.register((error) => {
      if (error) hilog.warn(0, 'HMClash', 'Network observer unavailable');
      changed();
    });
  }

  private unwatchNetwork(): void {
    ++this.sequence;
    clearTimeout(this.timer);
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
      servers = properties.dnses.map((entry: connection.NetAddress) => entry.address);
    } catch (_) {
      servers = [];
    }
    if (this.sequence !== generation) return;
    const state = new Map<string, boolean | string[]>();
    state.set('wifi', wifi);
    state.set('vpn', vpn);
    state.set('dns', servers);
    this.host?.invokeMethod('network', state);
  }

  private async pickFile(): Promise<string | null> {
    const dialog = new picker.DocumentViewPicker(this.context);
    const chosen = await dialog.select({ maxSelectNumber: 1 });
    if (!chosen.length) return null;
    const input = await fs.open(chosen[0], fs.OpenMode.READ_ONLY);
    try {
      const name = input.name;
      if (!name || name === '.' || name === '..' || name.includes('/')) {
        throw new Error('Invalid file name');
      }
      const directory = await fs.mkdtemp(this.context.tempDir + '/import-');
      const path = directory + '/' + name;
      await fs.copyFile(input.fd, path);
      return path;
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
