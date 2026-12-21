import 'package:fl_clash/platform/contracts/capabilities.dart';
import 'package:fl_clash/platform/contracts/usage_policy.dart';
import 'package:fl_clash/platform/harmony/run_snapshot.dart';
import 'package:fl_clash/plugins/harmony_service_state.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('VPN controls and effective tunnel limits agree on each platform', () {
    const oh = PlatformCapabilities.harmony;
    const android = PlatformCapabilities.android;
    expect(oh.mobileVpn && android.mobileVpn, isTrue);
    expect(
      oh.appCatalog && oh.systemNetworkSettings && oh.wifiExclusions,
      isTrue,
    );
    expect(oh.allowBypass || oh.vpnSystemProxy || oh.hideFromRecents, isFalse);
    expect(
      android.allowBypass && android.vpnSystemProxy && android.hideFromRecents,
      isTrue,
    );
    expect(android.appCatalog || android.notificationPermission, isFalse);
    expect(oh.effectiveMtu(9000, 1280), oh.mtuLimit);
    expect(android.effectiveMtu(9000, 1280), 9000);
    expect(PlatformCapabilities.desktop.mobileVpn, isFalse);
  });

  test('single sampler and no recording commands while reconnecting', () {
    for (final mode in UsagePolicy.values) {
      expect(mode.hosted && mode.canSample, isFalse);
      expect(mode.hosted || mode.canSample, !mode.suspended);
      expect(mode.flushOnExit, mode == UsagePolicy.harmonyExtension);
      expect(mode.syncRecording, mode == UsagePolicy.harmonyExtension);
      expect(mode.hasBacklog, mode == UsagePolicy.harmonyLocal);
    }
  });

  test('actual run survives a reconnect independently of the clock intent', () {
    final state = HarmonyServiceState();
    addTearDown(state.dispose);
    expect(harmonyRunSnapshot(state, wanted: false).running, isNull);
    state.observe(100, handshake: true);
    state.disconnected(recovering: true);
    final pending = harmonyRunSnapshot(state, wanted: false);
    expect(pending.running, isTrue);
    expect(pending.wanted, isFalse);
    state.observe(0, handshake: true);
    state.select(true, suspended: true);
    final paused = harmonyRunSnapshot(state, wanted: true);
    expect(paused.running, isFalse);
    expect(paused.wanted, isTrue);
    expect(paused.paused, isTrue);
    state.select(false);
    expect(harmonyRunSnapshot(state, wanted: false).paused, isFalse);
  });
}
