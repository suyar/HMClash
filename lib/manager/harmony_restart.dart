import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony_service.dart';
import 'package:fl_clash/plugins/harmony_vpn.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

VpnRestartTarget? harmonyRestartTarget(Ref ref) {
  final requested = ref.watch(vpnOptionsProvider).value;
  final host = harmonyService;
  final state = host.harmonyState;
  void changed() => ref.invalidateSelf();
  state.addListener(changed);
  ref.onDispose(() => state.removeListener(changed));
  final running = host.runningOptions;
  final generation = host.frames.generation;
  final serial = state.runningSince?.millisecondsSinceEpoch;
  if (!state.settled ||
      state.paused ||
      ref.watch(coreStatusProvider) != CoreStatus.connected ||
      !ref.watch(isStartProvider) ||
      requested == null ||
      running == null ||
      generation == null ||
      serial == null ||
      HarmonyVpn.effectiveOptions(requested).effective ==
          HarmonyVpn.effectiveOptions(running).effective) {
    return null;
  }
  return (options: requested, id: (generation: generation, serial: serial));
}
