import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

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
    'VPN can attach after an absent extension without reporting a stop',
    () async {
      var stops = 0;
      var closes = 0;
      final vpn = HarmonyVpn((_) {}, () => stops++);
      final input = StreamController<Uint8List>();
      addTearDown(input.close);
      addTearDown(vpn.detach);
      expect(
        await vpn.handshake((
          bytes: const Stream<Uint8List>.empty(),
          write: (_) => fail('Unexpected write'),
          close: () => closes++,
        )),
        isFalse,
      );
      expect(closes, 1);
      expect(vpn.active, isFalse);
      final joined = vpn.handshake((
        bytes: input.stream,
        write: (_) => fail('Unexpected write'),
        close: () => closes++,
      ));
      input.add(utf8.encode('ready '));
      input.add(utf8.encode('true\n'));
      expect(await joined, isTrue);
      vpn.detach();
      expect(vpn.active, isFalse);
      expect(stops, 0);
      expect(closes, 2);
    },
  );

  test('a delayed close cannot cancel a replacement VPN connection', () async {
    var stops = 0;
    final vpn = HarmonyVpn((_) {}, () => stops++);
    final first = StreamController<Uint8List>();
    final second = StreamController<Uint8List>();
    addTearDown(first.close);
    addTearDown(second.close);
    addTearDown(vpn.detach);
    Future<bool> attach(StreamController<Uint8List> source) {
      final ready = vpn.handshake((
        bytes: source.stream,
        write: (_) {},
        close: () {},
      ));
      source.add(utf8.encode('ready true\n'));
      return ready;
    }

    expect(await attach(first), isTrue);
    vpn.detach();
    expect(await attach(second), isTrue);
    final reply = vpn.invoke(
      const CoreMethodCall(id: '1', method: CoreMethod.coreInitialized),
    );
    first.add(utf8.encode('1 {"result":false}\n'));
    await first.close();
    expect(stops, 0);
    expect(vpn.active, isTrue);
    second.add(utf8.encode('1 {"result":true}\n'));
    expect(jsonDecode(utf8.decode(await reply)), {'result': true});
    await second.close();
    expect(stops, 1);
    expect(vpn.active, isFalse);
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
      final joined = vpn.handshake((
        bytes: client,
        write: client.write,
        close: client.destroy,
      ));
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
