import 'dart:async';

import 'package:fl_clash/common/boot_guard.dart';
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/plugins/app.dart';
import 'package:fl_clash/plugins/harmony_controls.dart';
import 'package:fl_clash/plugins/service.dart';
import 'package:fl_clash/plugins/tile.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class TileManager extends ConsumerStatefulWidget {
  final Widget child;

  const TileManager({super.key, required this.child});

  @override
  ConsumerState<TileManager> createState() => _TileContainerState();
}

class _TileContainerState extends ConsumerState<TileManager> with TileListener {
  @override
  Widget build(BuildContext context) {
    return widget.child;
  }

  bool get isStart => ref.read(isStartProvider);

  @override
  Future<void> onStart() async {
    if (isStart && ref.read(coreStatusProvider) == CoreStatus.connected) {
      return;
    }
    unawaited(ref.read(setupActionProvider.notifier).setRunning(true));
    unawaited(app?.tip(currentAppLocalizations.startVpn));
    super.onStart();
  }

  @override
  void initState() {
    super.initState();
    tile?.addListener(this);
    if (system.isHarmony) {
      ref.listenManual(initProvider, (_, ready) {
        if (ready &&
            !ref.read(safeModeProvider) &&
            !bootGuard.decision.isDegraded) {
          unawaited(harmonyControls.listen(_control));
        }
      }, fireImmediately: true);
      ref.listenManual(appVisibleProvider, (_, visible) {
        if (visible) unawaited(harmonyControls.refresh());
      }, fireImmediately: true);
      ref.listenManual(isStartProvider, (_, _) => _syncStatus());
      ref.listenManual(suspendProvider, (_, _) => _syncStatus());
      ref.listenManual(runningVpnOptionsProvider, (_, _) => _syncStatus());
      ref.listenManual(
        appSettingProvider.select(
          (s) => (s.showNotificationStopAction, s.onlyStatisticsProxy),
        ),
        (_, _) => _syncStatus(),
      );
      ref.listenManual(loadedLocaleProvider, (_, _) => _syncStatus());
      harmonyControls.enabled.addListener(_syncStatus);
      _syncStatus();
    }
  }

  void _control(List<String> commands) {
    if (!mounted || commands.isEmpty) return;
    final running = isStart;
    if (harmonyTarget(running, commands) != running) {
      ref.read(commonActionProvider.notifier).toggleRunning();
    }
  }

  int _generation = 0;

  Future<void> _syncStatus() async {
    final generation = ++_generation;
    final active =
        harmonyControls.enabled.value &&
        isStart &&
        !ref.read(suspendProvider) &&
        ref.read(runningVpnOptionsProvider)?.enable == true;
    final setting = ref.read(appSettingProvider);
    final stop = active && setting.showNotificationStopAction;
    try {
      final token = await harmonyControls.stopToken(stop);
      if (!mounted || generation != _generation) return;
      final l = currentAppLocalizations;
      service?.setHarmonyStatus(
        active
            ? [
                '${system.appDisplayName} · ${l.running}',
                stop ? l.harmonyStop : '',
                token,
                setting.onlyStatisticsProxy.toString(),
              ]
            : const [],
      );
    } on Exception {
      commonPrint.log(
        'Unable to update VPN notification',
        logLevel: LogLevel.warning,
      );
    }
  }

  @override
  void dispose() {
    if (system.isHarmony) {
      harmonyControls.enabled.removeListener(_syncStatus);
      HarmonyControls.channel.setMethodCallHandler(null);
      _generation++;
      unawaited(harmonyControls.stopToken(false));
    }
    tile?.removeListener(this);
    super.dispose();
  }
}
