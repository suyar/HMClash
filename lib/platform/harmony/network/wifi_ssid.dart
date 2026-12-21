import 'package:fl_clash/platform/harmony/bridge/harmony_bridge.dart';
import 'package:fl_clash/plugins/wifi_ssid_host.dart';
import 'package:native/native.dart' as rust;

class HarmonyWifiSsidHost implements WifiSsidHost {
  const HarmonyWifiSsidHost();

  @override
  Future<String?> getSsid() =>
      HarmonyBridge.channel.invokeMethod<String>('wifiSsid');

  @override
  Future<rust.WifiSsidPermission> checkPermission() async {
    final allowed = await HarmonyBridge.channel.invokeMethod<bool>(
      'wifiPermission',
    );
    return allowed == true
        ? rust.WifiSsidPermission.granted
        : rust.WifiSsidPermission.permanentlyDenied;
  }

  @override
  Future<rust.WifiSsidPermission> requestPermission() => checkPermission();
}
