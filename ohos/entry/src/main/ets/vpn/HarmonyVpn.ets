import { Want, bundleManager } from '@kit.AbilityKit';
import { connection, VpnExtensionAbility, vpnExtension } from '@kit.NetworkKit';
import { fileIo as fs } from '@kit.CoreFileKit';
import { hilog } from '@kit.PerformanceAnalysisKit';
import { BusinessError, deviceInfo } from '@kit.BasicServicesKit';
import nativeVpn from 'libhmvpn.so';
import { VpnStatus } from './VpnStatus';

let lookupDenied = false;

function ownerOf(query: string): string {
  const parts = query.split('|');
  const local: connection.NetAddress = {
    address: parts[1], family: parts[1].includes(':') ? 2 : 1, port: Number(parts[2])
  };
  const remote: connection.NetAddress = {
    address: parts[3], family: parts[3].includes(':') ? 2 : 1, port: Number(parts[4])
  };
  let uid = -1;
  try {
    const protocol = parts[0] === '6' ? connection.ProtocolType.PROTO_TYPE_TCP : connection.ProtocolType.PROTO_TYPE_UDP;
    uid = connection.getConnectOwnerUidSync(protocol, local, remote);
    if (uid < 0) return '';
    if (lookupDenied) return uid.toString() + '|';
    return uid.toString() + '|' + bundleManager.getBundleNameByUidSync(uid);
  } catch (error) {
    if (uid >= 0 && (error as BusinessError).code === 201) lookupDenied = true;
    return uid < 0 ? '' : uid.toString() + '|';
  }
}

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
  if (parts.length !== 2 || !/^\d+$/.test(parts[1]) || !Number.isInteger(len) || len < 0 || len > (family === 2 ? 128 : 32)) {
    throw new Error('Bad VPN prefix');
  }
  return { address: { address: parts[0], family: family }, prefixLength: len };
}

function route(cidr: string): connection.RouteInfo {
  const dst = prefix(cidr);
  return {
    interface: '',
    destination: dst,
    // HarmonyOS drops IPv6 traffic with an explicit :: gateway on a directly connected route.
    gateway: { address: dst.address.family === 2 ? '' : '0.0.0.0', family: dst.address.family },
    hasGateway: false,
    isDefaultRoute: dst.prefixLength === 0
  };
}

export default class HarmonyVpn extends VpnExtensionAbility {
  private vpn?: vpnExtension.VpnConnection;
  private status?: VpnStatus;
  private vpnId?: string;
  private destroyed: boolean = false;
  private timer: number = -1;
  private nativeStarted: boolean = false;
  private failureFile: string = '';
  private stage: string = 'request';
  private sessionFile: string = '';
  private created: boolean = false;
  private observer?: connection.NetConnection;
  private networkTimer: number = -1;
  private sequence: number = 0;
  private lastNet: number = -1;
  private lastDns: string = '';

  private observeNetwork(): void {
    const observer = connection.createNetConnection();
    this.observer = observer;
    const changed = (): void => {
      if (this.destroyed) return;
      const sequence = ++this.sequence;
      clearTimeout(this.networkTimer);
      this.networkTimer = setTimeout(() => this.refreshNetwork(sequence), 200);
    };
    observer.on('netAvailable', changed);
    observer.on('netLost', changed);
    observer.on('netCapabilitiesChange', changed);
    observer.on('netConnectionPropertiesChange', changed);
    observer.register((error) => {
      if (error) hilog.warn(0, 'HMClash', 'VPN network observer unavailable');
      changed();
    });
  }

  private async readResolvers(net: connection.NetHandle): Promise<string> {
    if (net.netId <= 0) return '';
    const properties = await connection.getConnectionProperties(net);
    return properties.dnses.map((entry: connection.NetAddress) => entry.address).join(',');
  }

  private async refreshNetwork(sequence: number, retry: number = 0): Promise<void> {
    try {
      const net = await connection.getDefaultNet();
      const dns = await this.readResolvers(net);
      if (this.destroyed || sequence !== this.sequence) return;
      if (net.netId === this.lastNet && dns === this.lastDns) return;
      nativeVpn.network(net.netId, dns);
      this.lastNet = net.netId;
      this.lastDns = dns;
      hilog.info(0, 'HMClash', 'VPN network refreshed, DNS count %{public}d', dns ? dns.split(',').length : 0);
    } catch (_) {
      if (this.destroyed || sequence !== this.sequence) return;
      if (retry < 3) {
        this.networkTimer = setTimeout(() => this.refreshNetwork(sequence, retry + 1), 500);
      } else {
        hilog.warn(0, 'HMClash', 'VPN network refresh failed');
      }
    }
  }

  onCreate(want: Want): void {
    hilog.info(0, 'HMClash', 'VPN extension created');
    this.connect(want).catch((error: BusinessError) => {
      hilog.error(0, 'HMClash', 'VPN creation failed %{public}d', error.code ?? -1);
      this.failed(error.code ?? -1);
    });
  }

  private async failed(code: number = -1): Promise<void> {
    await this.release();
    if (!this.failureFile) return;
    try {
      const file = fs.openSync(this.failureFile, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY);
      try {
        fs.writeSync(file.fd, this.stage + ' ' + code.toString());
      } finally {
        fs.closeSync(file);
      }
    } catch (_) {
      hilog.warn(0, 'HMClash', 'VPN diagnostic unavailable');
    }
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
    this.stage = 'applications';
    const acl = options.accessControlProps;
    if (acl.enable) {
      const list = acl.mode === 'acceptSelected' ? acl.acceptList : acl.rejectList;
      if (list.length > (deviceInfo.sdkApiVersion >= 23 ? 256 : 64)) throw new Error('Too many applications');
      if (acl.mode === 'acceptSelected') {
        if (acl.acceptList.length === 0) throw new Error('No selected applications');
        config.trustedApplications = acl.acceptList;
      } else {
        config.blockedApplications = acl.rejectList;
      }
    }
    this.stage = 'network';
    const underlying = await connection.getDefaultNet();
    const resolvers = await this.readResolvers(underlying).catch(() => '');
    if (this.destroyed) return;
    const core: CoreStart = {
      physicalNet: underlying.netId, trafficTest: request.trafficTest,
      home: home, version: deviceInfo.sdkApiVersion, setup: request.setup, stack: options.stack,
      address: addrs.join(','), dns: options.dnsHijacking ? '0.0.0.0' : servers.join(','),
      resolvers: resolvers,
      options: { mtu: mtu, 'congestion-controller': options.congestionController }
    };
    const vpn = vpnExtension.createVpnConnection(this.context);
    this.vpn = vpn;
    this.sessionFile = home + '/harmony-vpn-id';
    if (fs.accessSync(this.sessionFile)) {
      const previous = fs.readTextSync(this.sessionFile);
      if (previous) {
        try {
          await vpn.destroy(previous);
        } catch (_) {
          hilog.warn(0, 'HMClash', 'VPN previous interface already unavailable');
        }
      }
      fs.unlinkSync(this.sessionFile);
    }
    if (!options.ipv6) {
      this.vpnId = await vpn.generateVpnId();
      config.vpnId = this.vpnId;
    }
    if (this.destroyed) return;
    this.stage = 'protection';
    await vpn.protectProcessNet();
    hilog.info(0, 'HMClash', 'VPN protection ready');
    if (this.destroyed) return;
    this.stage = 'interface';
    const fd = await vpn.create(config);
    this.created = true;
    hilog.info(0, 'HMClash', 'VPN interface created');
    if (this.destroyed) {
      if (this.vpnId) await vpn.destroy(this.vpnId);
      else await vpn.destroy();
      return;
    }
    this.stage = 'core';
    if (this.vpnId) {
      const session = fs.openSync(this.sessionFile, fs.OpenMode.CREATE | fs.OpenMode.WRITE_ONLY | fs.OpenMode.TRUNC);
      try {
        fs.writeSync(session.fd, this.vpnId);
      } finally {
        fs.closeSync(session);
      }
    }
    this.status = new VpnStatus(this.context.applicationInfo.name);
    this.nativeStarted = nativeVpn.start(fd, JSON.stringify(core), (query: string): string => {
      if (query.startsWith('status ')) {
        if (!this.destroyed) this.status?.configure(query.substring(7));
        return '';
      }
      if (query === 'release') {
        this.release();
        return '';
      }
      return this.destroyed ? '' : ownerOf(query);
    });
    if (!this.nativeStarted) throw new Error('Tunnel start refused');
    let ticks = 0;
    this.timer = setInterval(() => {
      const status = nativeVpn.state();
      if (status === 2) {
        clearInterval(this.timer);
        hilog.info(0, 'HMClash', 'VPN Core ready');
        try {
          this.observeNetwork();
        } catch (_) {
          hilog.warn(0, 'HMClash', 'VPN network observer unavailable');
          this.refreshNetwork(this.sequence);
        }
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

  private async release(): Promise<void> {
    if (this.destroyed) return;
    this.destroyed = true;
    const closing = this.status?.close();
    clearInterval(this.timer);
    clearTimeout(this.networkTimer);
    try {
      this.observer?.unregister(() => {});
    } catch (_) {
      hilog.warn(0, 'HMClash', 'VPN network observer cleanup failed');
    }
    this.observer = undefined;
    try {
      if (this.created && this.vpn) {
        if (this.vpnId) {
          await this.vpn.destroy(this.vpnId);
          if (fs.accessSync(this.sessionFile) && fs.readTextSync(this.sessionFile) === this.vpnId) {
            fs.unlinkSync(this.sessionFile);
          }
        } else {
          await this.vpn.destroy();
        }
        hilog.info(0, 'HMClash', 'VPN interface released');
      }
    } catch (_) {
      hilog.warn(0, 'HMClash', 'VPN interface cleanup unavailable');
    } finally {
      await closing;
      if (this.nativeStarted) nativeVpn.stop();
    }
  }
}
