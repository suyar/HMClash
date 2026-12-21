import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/platform/harmony/bridge/harmony_bridge.dart';
import 'package:fl_clash/platform/harmony/run_snapshot.dart';
import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:fl_clash/plugins/harmony_service.dart';
import 'package:fl_clash/plugins/harmony_service_state.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/usage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart' show Override;

List<Override> harmonyOverrides({HarmonyServiceState? session}) => [
  packageIconSourceProvider.overrideWithValue(null),
  appLabelProvider.overrideWith((ref, name) async {
    if (name.isEmpty) return null;
    final labels = await ref.watch(harmonyUsageLabelsProvider.future);
    return _label(labels[name]);
  }),
  vpnOptionsProvider.overrideWith(_vpnOptions),
  serviceViewProvider.overrideWith((ref) {
    final state = session ?? harmonyService.harmonyState;
    void changed() => ref.invalidateSelf();
    state.addListener(changed);
    ref.onDispose(() => state.removeListener(changed));
    return harmonyRunSnapshot(state, wanted: ref.watch(isStartProvider));
  }),
  isStartProvider.overrideWith(
    (ref) => ref.watch(runTimeProvider.select((time) => time != null)),
  ),
  servicePausedProvider.overrideWith(
    (ref) =>
        ref.watch(serviceViewProvider.select((s) => s.paused)) ??
        ref.watch(suspendProvider),
  ),
];

String? _label(String? value) {
  final text = value?.trim();
  return text == null || text.isEmpty ? null : text;
}

final harmonyUsageLabelsProvider =
    FutureProvider.autoDispose<Map<String, String>>((ref) async {
      void changed() => ref.invalidateSelf();
      harmonyCatalog.addListener(changed);
      ref.onDispose(() => harmonyCatalog.removeListener(changed));
      return {
        ...await harmonyAppLabels.load(),
        for (final entry in harmonyCatalog.value.entries)
          entry.key: ?_label(entry.value.label),
        HarmonyBridge.bundle: HarmonyBridge.appName,
      };
    });

Future<VpnOptions> _vpnOptions(Ref ref) async {
  final config = ref.watch(
    patchClashConfigProvider.select(
      (state) => (tun: state.tun, mixedPort: state.mixedPort),
    ),
  );
  final vpn = ref.watch(vpnSettingProvider);
  final developer = ref.watch(isDeveloperBuildProvider);
  final routes = await ref.watch(vpnRouteAddressProvider.future);
  return VpnOptions(
    enable: vpn.enable && !developer,
    port: config.mixedPort,
    ipv6: vpn.ipv6,
    dnsHijacking: vpn.dnsHijacking,
    accessControlProps: vpn.accessControlProps,
    systemProxy: false,
    allowBypass: false,
    bypassDomain: const [],
    routeAddress: routes,
    mtu: config.tun.mtu,
    congestionController: config.tun.congestionController,
  );
}
