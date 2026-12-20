import { bundleManager } from '@kit.AbilityKit';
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
  mtu: number;
  congestionController: string;
  routes: string[];
  accessControlProps: AccessControl;
}

interface Request {
  trafficTest: boolean;
  vpn: Options;
}

interface TunSettings {
  mtu: number;
  'congestion-controller': string;
}

interface HostStart {
  physicalNet: number;
  resolvers: string;
  home: string;
  version: number;
}

interface CoreStart {
  physicalNet: number;
  trafficTest: boolean;
  home: string;
  version: number;
  address: string;
  dns: string;
  resolvers: string;
  options: TunSettings;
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
  private changing: boolean = false;
  private mounted: boolean = false;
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
    const servers = properties.dnses.map((entry: connection.NetAddress) => entry.address.trim())
      .filter((address: string) => address.length > 0);
    return Array.from(new Set<string>(servers)).join(',');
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

  onCreate(): void {
    if (deviceInfo.sdkApiVersion < 22) return;
    hilog.info(0, 'HMClash', 'VPN extension created');
    this.sessionFile = this.context.filesDir + '/harmony-vpn-id';
    this.releasePrevious().catch(() => {
      hilog.warn(0, 'HMClash', 'VPN previous interface cleanup unavailable');
    }).then(() => {
      if (!this.destroyed) this.startHost();
    });
  }

  private async releasePrevious(): Promise<void> {
    if (!fs.accessSync(this.sessionFile)) return;
    const previous = fs.readTextSync(this.sessionFile);
    if (!previous) return;
    const vpn = vpnExtension.createVpnConnection(this.context);
    await vpn.destroy(previous);
    this.forgetInterface(previous);
    hilog.info(0, 'HMClash', 'VPN previous interface released');
  }

  private forgetInterface(id: string): void {
    if (fs.accessSync(this.sessionFile) && fs.readTextSync(this.sessionFile) === id) {
      fs.unlinkSync(this.sessionFile);
    }
  }

  private startHost(): void {
    const host: HostStart = {
      home: this.context.filesDir, version: deviceInfo.sdkApiVersion, physicalNet: 0, resolvers: ''
    };
    this.status = new VpnStatus(this.context.applicationInfo.name);
    this.nativeStarted = nativeVpn.host(JSON.stringify(host), (query: string): string => {
      if (this.destroyed) return '';
      if (query.startsWith('change ')) {
        this.change(query);
      } else if (query.startsWith('status ')) {
        this.status?.configure(query.substring(7));
      } else if (query === 'release') {
        this.release();
      } else {
        return ownerOf(query);
      }
      return '';
    });
    let ticks = 0;
    this.timer = setInterval(() => {
      const state = nativeVpn.state();
      if (state === 2) {
        clearInterval(this.timer);
        hilog.info(0, 'HMClash', 'Concord host ready');
        try {
          this.observeNetwork();
        } catch (_) {
          this.refreshNetwork(this.sequence);
        }
      } else if (state !== 1 || ++ticks >= 150) {
        this.release();
      }
    }, 100);
  }

  private async change(query: string): Promise<void> {
    const end = query.indexOf(' ', 7);
    const id = Number(query.substring(7, end));
    const command = query.substring(end + 1);
    if (this.changing) {
      nativeVpn.complete(id, false, this.mounted, 'busy');
      return;
    }
    this.changing = true;
    let ok = false;
    let reason = '';
    try {
      if (command === 'unmount') {
        if (this.mounted) {
          this.stage = 'tun.stop';
          await this.setTunnel(-1, '{}');
          this.mounted = false;
        }
        await this.destroyInterface();
        await this.status?.close();
      } else if (command.startsWith('mount ')) {
        if (!this.mounted) {
          await this.destroyInterface();
          await this.connect(JSON.parse(command.substring(6)) as Request);
        }
      } else {
        throw new Error('Unknown tunnel command');
      }
      ok = true;
    } catch (error) {
      reason = this.stage + ' ' + String((error as BusinessError).code ?? -1);
      hilog.error(0, 'HMClash', 'VPN %{public}s failed %{public}d', this.stage, (error as BusinessError).code ?? -1);
      if (!this.mounted) await this.destroyInterface().catch(() => {});
    } finally {
      if (!nativeVpn.complete(id, ok, this.mounted, reason)) {
        try {
          await this.setTunnel(-1, '{}');
          this.mounted = false;
          await this.destroyInterface();
          await this.status?.close();
        } catch (_) {
          hilog.warn(0, 'HMClash', 'VPN timeout cleanup failed');
        } finally {
          nativeVpn.complete(id, false, this.mounted, 'timeout');
        }
      }
      this.changing = false;
    }
  }

  private async setTunnel(fd: number, options: string): Promise<void> {
    if (!nativeVpn.tunnel(fd, options)) throw new Error('Tunnel busy');
    for (let i = 0; i < 350 && !this.destroyed; i++) {
      const state = nativeVpn.tunState();
      if (state === 2) return;
      if (state !== 1) break;
      await new Promise<void>((resolve) => setTimeout(resolve, 100));
    }
    throw new Error('Tunnel operation failed');
  }

  private async connect(request: Request): Promise<void> {
    const home = this.context.filesDir;
    if (!request.vpn.enable) throw new Error('VPN disabled');
    const options = request.vpn;
    const addrs = ['198.18.0.1/30'];
    const servers = ['198.18.0.2'];
    const ranges = options.routes.length ? options.routes : ['0.0.0.0/0', '::/0'];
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
    if (this.destroyed) throw new Error('Extension stopped');
    const core: CoreStart = {
      physicalNet: underlying.netId, trafficTest: request.trafficTest,
      home: home, version: deviceInfo.sdkApiVersion,
      address: addrs.join(','), dns: options.dnsHijacking ? '0.0.0.0' : servers.join(','),
      resolvers: resolvers,
      options: { mtu: mtu, 'congestion-controller': options.congestionController }
    };
    const vpn = vpnExtension.createVpnConnection(this.context);
    this.vpn = vpn;
    this.vpnId = undefined;
    if (!options.ipv6) {
      this.vpnId = await vpn.generateVpnId();
      config.vpnId = this.vpnId;
    }
    if (this.destroyed) throw new Error('Extension stopped');
    this.stage = 'protection';
    await vpn.protectProcessNet();
    hilog.info(0, 'HMClash', 'VPN protection ready');
    if (this.destroyed) throw new Error('Extension stopped');
    this.stage = 'interface';
    const fd = await vpn.create(config);
    this.created = true;
    hilog.info(0, 'HMClash', 'VPN interface created');
    if (this.destroyed) {
      await this.destroyInterface();
      throw new Error('Extension stopped');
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
    await this.setTunnel(fd, JSON.stringify(core));
    this.mounted = true;
    hilog.info(0, 'HMClash', 'VPN Core ready');
  }

  private async destroyInterface(): Promise<void> {
    if (!this.created || !this.vpn) return;
    if (this.vpnId) {
      await this.vpn.destroy(this.vpnId);
      this.forgetInterface(this.vpnId);
    } else {
      await this.vpn.destroy();
    }
    this.created = false;
    this.vpn = undefined;
    this.vpnId = undefined;
    hilog.info(0, 'HMClash', 'VPN interface released');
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
      await this.destroyInterface();
    } catch (_) {
      hilog.warn(0, 'HMClash', 'VPN interface cleanup unavailable');
    } finally {
      await closing;
      if (this.nativeStarted) nativeVpn.stop();
    }
  }
}
