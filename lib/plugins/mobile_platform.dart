import 'package:fl_clash/platform/contracts/usage_policy.dart';
import 'package:fl_clash/plugins/harmony_service_state.dart';
import 'package:fl_clash/platform/android/session.dart';
import 'package:fl_clash/common/system.dart';
import 'package:fl_clash/plugins/harmony_service.dart';
import 'package:fl_clash/platform/contracts/mobile_service.dart';
import 'package:fl_clash/plugins/service.dart';

MobileService get mobileService =>
    system.isHarmony ? harmonyService : Service();

Service? androidServiceOf(MobileService? host) => host is Service ? host : null;

Future<void>? synchronizeMobileSession(
  MobileService host,
  void Function(String) elapsed,
) => host is Service ? synchronizeAndroidSession(host, elapsed) : null;

UsagePolicy usagePolicy({required bool separate}) {
  if (!system.isHarmony) {
    return separate ? UsagePolicy.local : UsagePolicy.androidService;
  }
  if (harmonyService.harmonyState.link == HarmonyLink.recovering) {
    return UsagePolicy.recovering;
  }
  return harmonyService.harmonyHosted
      ? UsagePolicy.harmonyExtension
      : UsagePolicy.harmonyLocal;
}

void setSessionListener(void Function()? listener) {
  if (system.isHarmony) harmonyService.onHarmonySession = listener;
}

UsageService? get usageBeforeReset => system.isHarmony ? harmonyService : null;
UsageService? get usageAfterReset => system.isAndroid ? service : null;
