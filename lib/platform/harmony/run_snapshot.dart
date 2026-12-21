import 'package:fl_clash/platform/contracts/run_snapshot.dart';
import 'package:fl_clash/plugins/harmony_service_state.dart';

RunSnapshot harmonyRunSnapshot(
  HarmonyServiceState state, {
  required bool wanted,
}) {
  final active = state.runningSince != null;
  return (
    wanted: wanted,
    paused: state.intent == 0 ? null : state.paused,
    running: active || (state.settled && state.intent > 0) ? active : null,
    animation: null,
  );
}
