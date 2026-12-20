import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony_service_state.dart';
import 'package:fl_clash/plugins/harmony_usage.dart';
import 'package:fl_clash/plugins/harmony_vpn.dart';
import 'package:flutter_test/flutter_test.dart';

const _options = VpnOptions(
  enable: true,
  port: 0,
  ipv6: true,
  dnsHijacking: true,
  accessControlProps: AccessControlProps(),
  allowBypass: false,
  systemProxy: false,
  bypassDomain: [],
  routeAddress: ['0.0.0.0/0'],
);

Map<String, dynamic> _snapshot(
  int revision, {
  int host = 5,
  int tunnel = 0,
  int operation = 0,
}) => {
  'host': host,
  'tunnel': tunnel,
  'revision': revision,
  'operation': operation,
  'ok': true,
  if (tunnel != 0) 'options': jsonDecode(jsonEncode(_options)),
};

void main() {
  test('A reconnect retains effective options until a fresh observation', () {
    final state = HarmonyServiceState();
    expect(state.observe(_snapshot(2, tunnel: 100), handshake: true), isTrue);
    expect(state.options, _options);
    state.disconnected(recovering: true);
    expect(state.settled, isFalse);
    expect(state.startedAt?.millisecondsSinceEpoch, 100);
    expect(state.observe(_snapshot(1)), isFalse);
    expect(state.observe(_snapshot(3, host: 6)), isFalse);
    expect(state.options, _options);
    expect(state.observe(_snapshot(0, host: 6), handshake: true), isTrue);
    expect(state.options, isNull);
    expect(state.settled, isTrue);
    expect(
      () => state.observe(_snapshot(1, host: 6)..['tunnel'] = 50),
      throwsFormatException,
    );
    expect(state.startedAt, isNull);
  });

  test('An ordinary proxy has a restart target but no tunnel', () {
    final state = HarmonyServiceState();
    state.proxy(_options.copyWith(enable: false));
    final since = state.runningSince;
    expect(since, isNotNull);
    expect(state.startedAt, isNull);
    expect(state.options!.enable, isFalse);
    state.proxy(_options.copyWith(enable: false));
    expect(state.runningSince, since);
    expect(() => state.proxy(_options), throwsArgumentError);
    state.observe(_snapshot(2, tunnel: 100), handshake: true);
    expect(state.options, _options);
    expect(state.runningSince, state.startedAt);
    state.observe(_snapshot(4));
    expect(state.runningSince, isNull);
    expect(state.options, isNull);
  });

  test('Stop supersedes both a pending start and an on-demand pause', () {
    final state = HarmonyServiceState();
    final start = state.request(true);
    state.select(true, suspended: true);
    expect(state.paused, isTrue);
    final stop = state.request(false);
    state.finish(start, running: true);
    expect(state.settled, isFalse);
    expect(state.wanted, isFalse);
    state.finish(stop, running: false);
    expect(state.paused, isFalse);
    expect(state.settled, isTrue);
  });

  test('Numbered commands correlate history and tunnel responses', () async {
    final input = StreamController<Uint8List>();
    final writes = <String>[];
    final vpn = HarmonyVpn((_) {}, () {});
    void reply(String key, Object result) =>
        input.add(utf8.encode('$key ${jsonEncode(result)}\n'));
    final ready = vpn.handshake((
      bytes: input.stream,
      write: (line) {
        writes.add(line.trim());
        final key = line.split(' ').first.trim();
        if (key.startsWith('history:')) {
          reply(key, true);
        } else if (key.startsWith('mount:')) {
          reply(key, _snapshot(2, tunnel: 100));
        } else {
          reply(key, _snapshot(4));
        }
      },
      close: () => unawaited(input.close()),
    ));
    reply('ready', _snapshot(0));
    expect(await ready, isTrue);
    await vpn.changeTunnel('{}');
    expect(vpn.state.options, _options);
    await vpn.history('on');
    await vpn.refresh();
    expect(vpn.startedAt, isNull);
    expect(writes, ['mount:1 {}', 'history:2 on', 'snapshot:3']);
    await input.close();
  });

  test('Only complete private usage batches are read and removed', () async {
    final root = await Directory.systemTemp.createTemp('usage-');
    addTearDown(() async {
      if (await root.exists()) await root.delete(recursive: true);
    });
    final queue = HarmonyUsage(root);
    const name = '1700000000000000000-44.json';
    await File('${root.path}/.writing').writeAsString('partial');
    await File('${root.path}/$name').writeAsString('{}');
    expect(await queue.list(), [name]);
    expect(await queue.read(name), '{}');
    expect(() => queue.read('../$name'), throwsFormatException);
    await queue.drop(name);
    expect(await queue.list(), isEmpty);
    await queue.clear();
    expect(await root.exists(), isFalse);
  });
}
