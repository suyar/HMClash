import 'package:fl_clash/platform/contracts/run_snapshot.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final serviceViewProvider = Provider<RunSnapshot>((ref) {
  final view = ref.watch(androidServiceViewProvider);
  final last = view.last;
  return (
    wanted: last?.wanted,
    paused: last?.paused,
    running: last == null ? null : last.run != null,
    animation: view.animation,
  );
});
