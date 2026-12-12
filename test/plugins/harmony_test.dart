import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_vpn.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Harmony VPN applies device limits without rewriting preferences', () {
    const original = VpnOptions(
      enable: true,
      port: 7890,
      ipv6: false,
      dnsHijacking: true,
      accessControlProps: AccessControlProps(),
      allowBypass: true,
      systemProxy: true,
      bypassDomain: ['example.test'],
      stack: 'mips',
      mtu: 9000,
    );
    final applied = HarmonyVpn.effectiveOptions(original);
    expect(applied.mtu, 1500);
    expect(HarmonyVpn.effectiveMtu(0), 1500);
    expect(HarmonyVpn.effectiveMtu(1380), 1380);
    expect(HarmonyVpn.effectiveMtu(500), minTunMtu);
    expect(applied.systemProxy || applied.allowBypass, isFalse);
    expect(applied.bypassDomain, isEmpty);
    expect(applied.dnsHijacking, isTrue);
    expect(original.mtu, 9000);
    expect(original.systemProxy, isTrue);
  });

  test(
    'VPN IPC matches split, reversed replies, events and service loss',
    () async {
      final server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(server.close);
      final peer = server.first;
      final client = await Socket.connect(server.address, server.port);
      final remote = await peer;
      addTearDown(remote.destroy);
      final events = <String>[];
      final stopped = Completer<void>();
      final vpn = HarmonyVpn(
        (data) => events.add(utf8.decode(data)),
        stopped.complete,
      );
      addTearDown(vpn.detach);
      final joined = vpn.handshake(client);
      remote.write('ready true\n');
      expect(await joined, isTrue);
      Future<String> send(String id) async {
        final bytes = await vpn.invoke(
          CoreMethodCall(id: id, method: CoreMethod.coreInitialized),
        );
        return utf8.decode(bytes);
      }

      final first = send('1');
      final second = send('2');
      remote.write('2 {"id":"2"}\nevent {"method":');
      await remote.flush();
      remote.write('"event"}\n1 {"id":"1"}\n');
      expect(await first, '{"id":"1"}');
      expect(await second, '{"id":"2"}');
      expect(events, ['{"method":"event"}']);
      final waiting = expectLater(send('3'), throwsStateError);
      await remote.close();
      await waiting;
      await stopped.future;
      expect(vpn.active, isFalse);
    },
  );

  test('Harmony uses the mobile dashboard without desktop takeover', () {
    const platform = SupportPlatform.HarmonyOS;
    expect(DashboardWidget.vpnButton.platforms, contains(platform));
    expect(
      DashboardWidget.networkTakeover.platforms,
      isNot(contains(platform)),
    );
  });

  test('system resolvers use distinct mobile Core socket addresses', () {
    expect(
      harmonyDnsServers([
        '192.0.2.1',
        '2001:db8::53',
        '192.0.2.1',
        'not-an-address',
        '127.0.0.1',
        '::1',
      ]),
      '192.0.2.1:53,[2001:db8::53]:53',
    );
    expect(harmonyDnsServers([]), isEmpty);
  });

  test('browser handoff excludes file and custom schemes', () async {
    expect(await HarmonyHost.openUrl(Uri.parse('file:///example')), isFalse);
    expect(await HarmonyHost.openUrl(Uri.parse('clash://example')), isFalse);
  });
}
