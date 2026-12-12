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

class _VpnPeer {
  final input = StreamController<Uint8List>();
  final requests = <String>[];

  HarmonyVpnStream open() => (
    bytes: input.stream,
    write: (line) => requests.add((jsonDecode(line) as Map)['id'] as String),
    close: () => unawaited(input.close()),
  );

  void send(String line) => input.add(utf8.encode('$line\n'));

  Future<void> join(HarmonyVpn vpn) async {
    final joined = vpn.handshake(open());
    send('ready true');
    expect(await joined, isTrue);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Harmony VPN screen lock', () {
    const call = CoreMethodCall(id: '1', method: CoreMethod.coreInitialized);
    late _VpnPeer first;
    late _VpnPeer next;
    late HarmonyVpn vpn;
    late int stops;
    late int attempts;

    setUp(() {
      first = _VpnPeer();
      next = _VpnPeer();
      attempts = stops = 0;
      vpn = HarmonyVpn(
        (_) {},
        () => stops++,
        reconnect: () {
          attempts++;
          return next.open();
        },
      );
      addTearDown(vpn.detach);
    });

    test(
      'resumes on the original extension after background IPC loss',
      () async {
        await first.join(vpn);
        vpn.setVisible(false);
        final old = expectLater(vpn.invoke(call), throwsStateError);
        await first.input.close();
        await old;
        expect(vpn.active, isTrue);
        expect(attempts, 0);
        final reply = vpn.invoke(call);
        vpn.setVisible(true);
        vpn.setVisible(false);
        vpn.setVisible(true);
        expect(attempts, 1);
        next.send('ready true');
        await Future<void>.delayed(Duration.zero);
        expect(next.requests, ['1']);
        next.send('1 {"result":true}');
        expect(jsonDecode(utf8.decode(await reply)), {'result': true});
        expect(stops, 0);
      },
    );

    test('a healthy connection keeps its event stream after wake', () async {
      await first.join(vpn);
      vpn.setVisible(false);
      vpn.setVisible(true);
      expect(first.requests, ['0']);
      first.send('0 {"result":true}');
      await Future<void>.delayed(Duration.zero);
      expect(attempts, 0);
      expect(stops, 0);
    });

    testWidgets('a silent connection is replaced on wake', (tester) async {
      await first.join(vpn);
      vpn.setVisible(false);
      vpn.setVisible(true);
      await tester.pump(const Duration(seconds: 3));
      expect(attempts, 1);
      next.send('ready true');
      await tester.pump();
      expect(await vpn.attach(), isTrue);
      expect(stops, 0);
    });

    test('stop before wake cancels queued requests and reconnects', () async {
      await first.join(vpn);
      vpn.setVisible(false);
      await first.input.close();
      final queued = expectLater(vpn.invoke(call), throwsStateError);
      vpn.detach();
      vpn.setVisible(true);
      await queued;
      expect(attempts, 0);
      expect(vpn.active, isFalse);
      expect(stops, 0);
    });

    test('stop during recovery ignores a late handshake', () async {
      await first.join(vpn);
      await first.input.close();
      final reply = expectLater(vpn.invoke(call), throwsStateError);
      vpn.detach();
      next.send('ready true');
      await next.input.close();
      await reply;
      expect(vpn.active, isFalse);
      expect(stops, 0);
    });

    test(
      'a revoked extension reports one stop after bounded retries',
      () async {
        vpn = HarmonyVpn(
          (_) {},
          () => stops++,
          reconnect: () {
            attempts++;
            return (
              bytes: const Stream<Uint8List>.empty(),
              write: (_) {},
              close: () {},
            );
          },
        );
        addTearDown(vpn.detach);
        await first.join(vpn);
        vpn.setVisible(false);
        await first.input.close();
        vpn.setVisible(true);
        expect(await vpn.attach(), isFalse);
        expect(attempts, 3);
        expect(stops, 1);
        expect(vpn.active, isFalse);
      },
    );
  });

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
