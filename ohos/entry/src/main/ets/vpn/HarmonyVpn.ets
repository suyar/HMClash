import { Want } from '@kit.AbilityKit';
import { connection, VpnExtensionAbility, vpnExtension } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import nativeVpn from 'libhmvpn.so';

interface AccessControl {
  enable: boolean;
  mode: string;
  acceptList: string[];
  rejectList: string[];
}

interface Options {
  enable: boolean;
  ipv6: boolean;
  dnsHijacking: boolean;
  stack: string;
  mtu: number;
  congestionController: string;
  routeAddress: string[];
  accessControlProps: AccessControl;
}

interface Request {
  trafficTest: boolean;
  nonce: string;
  expires: number;
  setup: Object;
  resolvers: string;
  vpn: Options;
}

interface TunSettings {
  mtu: number;
  'congestion-controller': string;
}

interface CoreStart {
  physicalNet: number;
  trafficTest: boolean;
  home: string;
  version: number;
  stack: string;
  address: string;
  dns: string;
  resolvers: string;
  options: TunSettings;
  setup: Object;
}

function prefix(cidr: string): connection.LinkAddress {
  const parts = cidr.split('/');
  const family = parts[0].includes(':') ? 2 : 1;
  const len = Number(parts[1]);
  if (parts.length !== 2 || !Number.isInteger(len) || len < 0 || len > (family === 2 ? 128 : 32)) {
    throw new Error('Bad VPN prefix');
  }
  return { address: { address: parts[0], family: family }, prefixLength: len };
}

function route(cidr: string): connection.RouteInfo {
  const dst = prefix(cidr);
  return {
    interface: '',
    destination: dst,
    gateway: { address: dst.address.family === 2 ? '::' : '0.0.0.0', family: dst.address.family },
    hasGateway: false,
    isDefaultRoute: dst.prefixLength === 0
  };
}

export default class HarmonyVpn extends VpnExtensionAbility {
  private vpn?: vpnExtension.VpnConnection;
  private vpnId?: string;
  private destroyed: boolean = false;
  private timer: number = -1;
  private nativeStarted: boolean = false;
  private failureFile: string = '';

  onCreate(want: Want): void {
    hilog.info(0, 'HMClash', 'VPN extension created');
    this.connect(want).catch((error: BusinessError) => {
      hilog.error(0, 'HMClash', 'VPN creation failed %{public}d', error.code ?? -1);
      this.failed();
    });
  }

  private failed(): void {
    this.release();
    if (!this.failureFile) return;
    fs.open(this.failureFile, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY)
      .then((file: fs.File) => fs.close(file)).catch(() => {});
  }

  private async connect(want: Want): Promise<void> {
    if (deviceInfo.sdkApiVersion < 22) throw new Error('Process protection unavailable');
    const home = this.context.filesDir;
    const path = home + '/harmony-vpn.json';
    const request = JSON.parse(await fs.readText(path)) as Request;
    const supplied = want.parameters?.nonce;
    if (!request.nonce || (supplied !== undefined && request.nonce !== supplied) ||
      !(request.expires >= Date.now()) || !request.vpn.enable) {
      throw new Error('VPN request expired');
    }
    this.failureFile = home + '/vpn-failed-' + request.nonce;
    await fs.unlink(path);
    if (this.destroyed) return;
    const options = request.vpn;
    const addrs = ['198.18.0.1/30'];
    const servers = ['198.18.0.2'];
    const ranges = options.routeAddress.length ? options.routeAddress : ['0.0.0.0/0', '::/0'];
    if (options.ipv6) {
      addrs.push('fdfe:dcba:9876::1/126');
      servers.push('fdfe:dcba:9876::2');
    }
    const routes = ranges.filter((value: string) => options.ipv6 || !value.includes(':')).map(route);
    if (routes.length === 0) throw new Error('No matching routes');
    const mtu = Math.min(1500, Math.max(options.ipv6 ? 1280 : 576, options.mtu || 1500));
    const config: vpnExtension.VpnConfig = {
      addresses: addrs.map(prefix),
      routes: routes,
      dnsAddresses: servers,
      isIPv4Accepted: true,
      isIPv6Accepted: options.ipv6,
      mtu: mtu
    };
    const acl = options.accessControlProps;
    if (acl.enable) {
      if (acl.mode === 'acceptSelected') {
        if (acl.acceptList.length === 0) throw new Error('No selected applications');
        config.trustedApplications = acl.acceptList;
      } else {
        config.blockedApplications = acl.rejectList;
      }
    }
    const core: CoreStart = {
      physicalNet: (await connection.getDefaultNet()).netId, trafficTest: request.trafficTest,
      home: home, version: deviceInfo.sdkApiVersion, setup: request.setup, stack: options.stack,
      address: addrs.join(','), dns: options.dnsHijacking ? '0.0.0.0' : servers.join(','),
      resolvers: request.resolvers,
      options: { mtu: mtu, 'congestion-controller': options.congestionController }
    };
    const vpn = vpnExtension.createVpnConnection(this.context);
    this.vpn = vpn;
    if (!options.ipv6) {
      this.vpnId = await vpn.generateVpnId();
      config.vpnId = this.vpnId;
    }
    if (this.destroyed) return;
    await vpn.protectProcessNet();
    hilog.info(0, 'HMClash', 'VPN protection ready');
    if (this.destroyed) return;
    const fd = await vpn.create(config);
    hilog.info(0, 'HMClash', 'VPN interface created');
    if (this.destroyed) {
      if (this.vpnId) await vpn.destroy(this.vpnId);
      else await vpn.destroy();
      return;
    }
    this.nativeStarted = nativeVpn.start(fd, JSON.stringify(core));
    if (!this.nativeStarted) throw new Error('Tunnel start refused');
    let ticks = 0;
    this.timer = setInterval(() => {
      const status = nativeVpn.state();
      if (status === 2) {
        clearInterval(this.timer);
        hilog.info(0, 'HMClash', 'VPN Core ready');
      } else if (status !== 1 || ++ticks >= 100) {
        hilog.error(0, 'HMClash', 'VPN Core failed');
        this.failed();
      }
    }, 100);
  }

  onDestroy(): void {
    hilog.info(0, 'HMClash', 'VPN extension destroyed');
    this.release();
  }

  private release(): void {
    if (this.destroyed) return;
    this.destroyed = true;
    clearInterval(this.timer);
    const release = this.vpnId ? this.vpn?.destroy(this.vpnId) : this.vpn?.destroy();
    release?.catch(() => hilog.warn(0, 'HMClash', 'VPN released by system'));
    if (this.nativeStarted) nativeVpn.stop();
  }
}
