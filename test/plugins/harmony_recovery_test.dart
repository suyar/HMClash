import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:fl_clash/plugins/harmony_vpn.dart';
import 'package:flutter_test/flutter_test.dart';

class _Host {
  final input = StreamController<Uint8List>();

  HarmonyVpnStream open() => (
    bytes: input.stream,
    write: (_) => fail('Recovery must not issue a tunnel command'),
    close: () => unawaited(input.close()),
  );

  void ready(int host, int tunnel) {
    input.add(utf8.encode('ready {"host":$host,"tunnel":$tunnel}\n'));
  }
}

void main() {
  for (final scenario in [
    'live',
    'stale',
    'released',
    'idle',
    'cancel',
    'denied',
  ]) {
    testWidgets('VPN host recovery: $scenario', (tester) async {
      var requests = 0;
      var stops = 0;
      var resets = 0;
      var reconnects = 0;
      final first = _Host();
      final next = _Host();
      final cleanup = Completer<bool>();
      final vpn = HarmonyVpn(
        (_) {},
        () => stops++,
        reconnect: () {
          if (scenario == 'live' || (scenario == 'stale' && requests == 1)) {
            next.ready(
              scenario == 'live' ? 1 : 2,
              scenario == 'live' ? 100 : 0,
            );
            return next.open();
          }
          final missing = _Host();
          unawaited(missing.input.close());
          return missing.open();
        },
        claimLocal: () => true,
        releaseOrphan: () async {
          requests++;
          if (scenario == 'cancel') return cleanup.future;
          if (scenario == 'denied') throw Exception('revoked');
          return scenario == 'stale';
        },
        onReset: () => resets++,
        onReconnect: () => reconnects++,
      );
      addTearDown(vpn.detach);
      final connected = vpn.handshake(first.open());
      first.ready(1, scenario == 'idle' ? 0 : 100);
      expect(await connected, isTrue);
      vpn.setVisible(false);
      await first.input.close();
      await tester.pump(const Duration(seconds: 1));
      expect(requests, 0);
      vpn.setVisible(true);
      for (var i = 0; i < 3; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
      if (scenario == 'cancel') {
        vpn.detach();
        cleanup.complete(true);
      }
      for (var i = 0; i < 12; i++) {
        await tester.pump(const Duration(milliseconds: 300));
      }
      final live = scenario == 'live';
      final restored = live || scenario == 'stale';
      expect(requests, live || scenario == 'idle' ? 0 : 1);
      expect(stops, restored || scenario == 'cancel' ? 0 : 1);
      expect(resets, scenario == 'stale' ? 1 : 0);
      expect(reconnects, restored ? 1 : 0);
      expect(vpn.active, restored);
      expect(vpn.startedAt?.millisecondsSinceEpoch, live ? 100 : null);
    });
  }
}
