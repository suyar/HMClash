import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/platform/harmony/bridge/harmony_bridge.dart';

Future<void> verifyHarmonyStartup() async {
  await Future.wait(
    List.generate(4, (_) => coreController.api.capabilities()),
  ).timeout(const Duration(seconds: 15));
  await HarmonyBridge.channel.invokeMethod<void>('ready');
}
