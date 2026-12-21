import 'dart:async';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:fl_clash/plugins/harmony_catalog_sync.dart';
import 'package:fl_clash/plugins/harmony_service.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/widgets.dart';
import 'package:prism_ui/banner.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class HarmonyManager extends ConsumerStatefulWidget {
  final Widget child;

  const HarmonyManager({super.key, required this.child});

  @override
  ConsumerState<HarmonyManager> createState() => _HarmonyManagerState();
}

class _HarmonyManagerState extends ConsumerState<HarmonyManager> {
  final _catalogSync = HarmonyCatalogSync();

  @override
  void initState() {
    super.initState();
    unawaited(harmonyCatalog.load());
    ref.listenManual(initProvider, (_, ready) {
      if (!ready || ref.read(isDeveloperBuildProvider)) return;
      _catalogSync.listen(
        reload: harmonyService.reloadHarmonyCatalog,
        report: (result, applied) {
          if (!mounted) return;
          final l = currentAppLocalizations;
          if (result == null || !applied) {
            dialogs.showBanner(
              result == null ? l.harmonySyncFailed : l.vpnConfigChangeDetected,
              level: BannerLevel.warning,
            );
            return;
          }
          dialogs.showBanner(
            l.harmonySyncResult(
              result.added,
              result.changed,
              result.removed,
              result.invalid,
            ),
          );
        },
      );
    }, fireImmediately: true);
    ref.listenManual(
      appVisibleProvider,
      (_, visible) => harmonyService.setHarmonyVisible(visible),
      fireImmediately: true,
    );
    harmonyService.onHarmonyStopped = () {
      if (mounted) unawaited(_recoverHost());
    };
  }

  Future<void> _recoverHost() async {
    await globalState.safeRun(() async {
      final host = harmonyService;
      final state = host.harmonyState;
      final intent = state.intent;
      final generation = host.frames.generation;
      bool current() =>
          mounted &&
          state.intent == intent &&
          host.frames.generation == generation &&
          !host.tunnelActive;
      final setup = ref.read(setupActionProvider.notifier);
      await ref.read(coreActionProvider.notifier).initCore();
      if (!current() || !state.settled) return;
      if (ref.read(isStartProvider) && !state.paused) {
        await setup.setRunning(false);
      }
      if (!mounted ||
          host.frames.generation != generation ||
          host.tunnelActive ||
          !state.settled) {
        return;
      }
      await setup.applyProfile(force: true);
    });
  }

  @override
  void dispose() {
    harmonyService.onHarmonyStopped = null;
    _catalogSync.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}
