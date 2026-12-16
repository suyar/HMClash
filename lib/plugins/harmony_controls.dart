import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

bool harmonyTarget(bool running, Iterable<String> commands) {
  for (final command in commands) {
    running = switch (command) {
      'start' => true,
      'stop' => false,
      'toggle' => !running,
      _ => running,
    };
  }
  return running;
}

class HarmonyControls {
  static const channel = MethodChannel('flclash/harmonyControls');
  static const _key = 'harmonyRunningNotification';
  final enabled = ValueNotifier(false);
  var _revision = 0;

  Future<void> listen(void Function(List<String>) handle) async {
    final buffered = <String>[];
    var ready = false;
    channel.setMethodCallHandler((call) async {
      if (call.method == 'control' && call.arguments is String) {
        final command = call.arguments as String;
        if (ready) {
          handle([command]);
        } else {
          buffered.add(command);
        }
      }
    });
    final initial = await channel.invokeListMethod<String>('listen');
    ready = true;
    handle([...?initial, ...buffered]);
  }

  Future<bool> _permission(String method) async {
    try {
      return await channel.invokeMethod<bool>(method) ?? false;
    } on PlatformException {
      return false;
    }
  }

  Future<void> refresh() async {
    final revision = _revision;
    final prefs = await SharedPreferences.getInstance();
    final allowed =
        prefs.getBool(_key) == true && await _permission('permission');
    if (revision == _revision) enabled.value = allowed;
  }

  Future<bool> setEnabled(bool value, {bool settings = false}) async {
    final revision = ++_revision;
    if (value && !await _permission(settings ? 'settings' : 'request')) {
      return false;
    }
    final prefs = await SharedPreferences.getInstance();
    if (revision != _revision || !await prefs.setBool(_key, value)) {
      return false;
    }
    if (revision == _revision) {
      _revision++;
      enabled.value = value;
    }
    return true;
  }

  Future<String> stopToken(bool enabled) async =>
      await channel.invokeMethod<String>('status', enabled) ?? '';

  void dispose() {
    enabled.dispose();
  }
}

final harmonyControls = HarmonyControls();
