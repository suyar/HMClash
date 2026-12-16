import 'dart:async';

import 'package:fl_clash/plugins/harmony_controls.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const channel = HarmonyControls.channel;
  late HarmonyControls controls;

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    controls = HarmonyControls();
  });

  tearDown(() {
    channel.setMethodCallHandler(null);
    messenger.setMockMethodCallHandler(channel, null);
    controls.dispose();
  });

  test('explicit actions are idempotent and toggles use the latest target', () {
    expect(harmonyTarget(true, ['start', 'start']), isTrue);
    expect(harmonyTarget(false, ['stop', 'stop']), isFalse);
    expect(harmonyTarget(false, ['toggle', 'toggle']), isFalse);
    expect(harmonyTarget(false, ['start', 'toggle', 'unknown']), isFalse);
    expect(harmonyTarget(true, ['stop', 'toggle']), isTrue);
  });

  test('a new intent during cold start follows the queued commands', () async {
    final pending = Completer<List<String>>();
    messenger.setMockMethodCallHandler(channel, (_) => pending.future);
    final received = <List<String>>[];
    final listening = controls.listen(received.add);
    Future<void> dispatch(String action) async {
      await messenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall('control', action)),
        (_) {},
      );
    }

    await dispatch('stop');
    pending.complete(['start']);
    await listening;
    await dispatch('toggle');
    expect(received, [
      ['start', 'stop'],
      ['toggle'],
    ]);
  });

  test('no prompt on boot or resume, including after revocation', () async {
    final calls = <String>[];
    var granted = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.method);
      return granted;
    });
    await controls.refresh();
    expect(calls, isEmpty);
    expect(await controls.setEnabled(true), isFalse);
    expect(controls.enabled.value, isFalse);
    granted = true;
    expect(await controls.setEnabled(true, settings: true), isTrue);
    final reopened = HarmonyControls();
    addTearDown(reopened.dispose);
    await reopened.refresh();
    expect(reopened.enabled.value, isTrue);
    granted = false;
    await reopened.refresh();
    expect(reopened.enabled.value, isFalse);
    expect(await reopened.setEnabled(false), isTrue);
    granted = true;
    await reopened.refresh();
    expect(reopened.enabled.value, isFalse);
    expect(calls, ['request', 'settings', 'permission', 'permission']);
  });

  test('a late permission grant cannot override a newer opt-out', () async {
    final grant = Completer<bool>();
    messenger.setMockMethodCallHandler(channel, (_) => grant.future);
    final first = controls.setEnabled(true);
    await controls.setEnabled(false);
    grant.complete(true);
    await first;
    await controls.refresh();
    expect(controls.enabled.value, isFalse);
  });
}
