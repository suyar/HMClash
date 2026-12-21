import 'dart:async';

import 'package:fl_clash/core/api/channels/ffi_channel.dart';
import 'package:fl_clash/core/api/frame_channel.dart';
import 'package:fl_clash/core/api/hosted_setup.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony_library.dart';
import 'package:fl_clash/plugins/harmony_service_state.dart';
import 'package:fl_clash/plugins/harmony_usage.dart';
import 'package:fl_clash/plugins/harmony_vpn.dart';
import 'package:fl_clash/platform/contracts/mobile_service.dart';

final harmonyService = HarmonyService._();

final class HarmonyService
    implements MobileService, ProfileSession<HostedSetup> {
  HarmonyService._();

  @override
  late final SessionFrameChannel frames = FfiFrameChannel(
    library: () => _library,
  );

  late final HarmonyLibrary _library = HarmonyLibrary(_vpn);
  late final HarmonyVpn _vpn = HarmonyVpn(
    (frame) => _library.receive(frame),
    () {
      unawaited(_vpn.forgetHost());
      _switchSession();
      onHarmonyStopped?.call();
    },
    reconnect: HarmonyVpn.open,
    onReconnect: _switchSession,
    claimLocal: HarmonyVpn.claimCore,
    releaseOrphan: () => _vpn.releaseSavedInterface(),
    onReset: () {
      if (!tunnelActive) {
        onHarmonyStopped?.call();
      }
    },
  );
  void Function()? onHarmonyStopped;
  void Function()? onHarmonySession;
  @override
  bool get initialized => harmonyHosted;

  @override
  HostedSetup? appliedSetup;
  HarmonyServiceState get harmonyState => _vpn.state;
  VpnOptions? get runningOptions => _vpn.state.options;
  Future<void> awaitHarmony() => _vpn.waitUntilSettled();
  Future<void> refreshHarmony() => _vpn.refresh();
  bool get harmonyHosted => _vpn.active;
  bool get tunnelActive => harmonyHosted && _vpn.startedAt != null;
  DateTime? get tunnelStarted => _vpn.startedAt;
  Future<HarmonyApplications> harmonyApplications() => _vpn.applications();
  Future<bool> reloadHarmonyCatalog() => _vpn.reloadCatalog();
  void setHarmonyVisible(bool visible) => _vpn.setVisible(visible);
  void setHarmonyStatus(List<String> values) => _vpn.configureStatus(values);

  void _switchSession() {
    if (frames.generation == null) return;
    frames.disconnect(MobileSessionChange.handoff);
    frames.connect();
    onHarmonySession?.call();
  }

  Future<void> hostHarmony() async {
    if (harmonyHosted) return;
    frames.disconnect(MobileSessionChange.handoff);
    HarmonyVpn.yieldCore();
    try {
      await _vpn.startHost();
    } finally {
      frames.connect();
      onHarmonySession?.call();
    }
  }

  Future<void> startHarmony(VpnOptions options) async {
    if (tunnelActive) return;
    await _vpn.mount(options);
  }

  Future<void> stopHarmony() async {
    if (!tunnelActive) return;
    await _vpn.changeTunnel(null);
  }

  @override
  Future<String> init() async {
    if (HarmonyVpn.enabled) await _vpn.restoreHost();
    return '';
  }

  Future<void> _recordingSwitch = Future.value();

  @override
  Future<void> setUsageRecording(bool on) {
    final sent = _recordingSwitch.then<void>((_) async {
      if (_vpn.state.link == HarmonyLink.attached) {
        await _vpn.history(on ? 'on' : 'off');
      }
    });
    _recordingSwitch = sent.catchError((_) {});
    return sent;
  }

  @override
  Future<void> collectUsage() async {
    await _recordingSwitch;
    await _vpn.history('flush');
  }

  @override
  Future<List<String>> listUsage() async => (await HarmonyUsage.open()).list();

  @override
  Future<String> readUsage(String file) async =>
      (await HarmonyUsage.open()).read(file);

  @override
  Future<void> dropUsage(String file) async =>
      (await HarmonyUsage.open()).drop(file);

  @override
  Future<void> clearUsage() async {
    await _recordingSwitch;
    if (_vpn.active) await _vpn.history('clear');
    await (await HarmonyUsage.open()).clear();
  }
}
