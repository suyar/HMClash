import 'package:fl_clash/common/boot_guard.dart';
import 'package:fl_clash/common/system.dart';
import 'package:fl_clash/platform/harmony/bridge/harmony_bridge.dart';
import 'package:fl_clash/plugins/app.dart';

final bootGuard = BootGuard(
  readExitInfo: () async => system.isHarmony
      ? await HarmonyBridge.lastExit()
      : await app?.getLastExitInfo(),
);
