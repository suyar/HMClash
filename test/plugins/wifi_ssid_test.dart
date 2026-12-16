import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/wifi_ssid.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('$packageName/wifi_ssid');
  const manager = AndroidWifiSsidHost();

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

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  test('getSsid returns the native value', () async {
    MethodCall? receivedCall;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          receivedCall = call;
          return 'Office Wi-Fi';
        });

    expect(await manager.getSsid(), 'Office Wi-Fi');
    expect(receivedCall?.method, 'getSsid');
  });

  test('the manager asks its host for the SSID', () async {
    wifiSsidManager.resetForTesting(const AndroidWifiSsidHost());
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => 'Office Wi-Fi');

    expect(await wifiSsidManager.getSsid(), 'Office Wi-Fi');
  });

  test('getSsid preserves a null native value', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => null);

    expect(await manager.getSsid(), isNull);
  });

  test('checkPermission maps every native permission state', () async {
    var nativeState = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'checkPermission');
          return nativeState;
        });

    expect(await manager.checkPermission(), WifiSsidPermission.granted);
    nativeState = 1;
    expect(await manager.checkPermission(), WifiSsidPermission.denied);
    nativeState = 2;
    expect(
      await manager.checkPermission(),
      WifiSsidPermission.permanentlyDenied,
    );
  });

  test('requestPermission treats a null native value as denied', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'requestPermission');
          return null;
        });

    expect(await manager.requestPermission(), WifiSsidPermission.denied);
  });

  test('invalid native permission state produces a platform error', () async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (_) async => 99);

    await expectLater(
      manager.checkPermission(),
      throwsA(
        isA<PlatformException>()
            .having((error) => error.code, 'code', 'INVALID_PERMISSION_STATE')
            .having((error) => error.details, 'details', 99),
      ),
    );
  });
}
