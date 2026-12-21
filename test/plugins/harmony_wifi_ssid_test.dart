import 'package:fl_clash/platform/harmony/network/wifi_ssid.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:native/native.dart' show WifiSsidPermission;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('Harmony reads the current network over its own channel', () async {
    const host = HarmonyWifiSsidHost();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    addTearDown(
      () => messenger.setMockMethodCallHandler(HarmonyHost.channel, null),
    );
    String? network = 'Office Wi-Fi';
    var granted = true;
    messenger.setMockMethodCallHandler(HarmonyHost.channel, (call) async {
      if (call.method == 'wifiPermission') return granted;
      expect(call.method, 'wifiSsid');
      return network;
    });
    expect(await host.checkPermission(), WifiSsidPermission.granted);
    expect(await host.getSsid(), network);
    network = null;
    expect(await host.getSsid(), isNull);
    granted = false;
    expect(await host.checkPermission(), WifiSsidPermission.permanentlyDenied);
    expect(
      await host.requestPermission(),
      WifiSsidPermission.permanentlyDenied,
    );
  });
}
