import 'dart:async';

import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

class HarmonyCatalogSync {
  static const _channel = MethodChannel('flclash/harmonyCatalog');
  Future<void> _pending = Future.value();
  bool _active = false;

  void listen({
    required Future<bool> Function() reload,
    required void Function(HarmonySyncResult?, bool) report,
  }) {
    _active = true;
    Future<void> take() async {
      String? id;
      HarmonySyncResult? result;
      var applied = false;
      try {
        final request = await _channel.invokeListMethod<String>(
          'takeCatalogSync',
        );
        if (request == null || request.length != 2 || !_active) return;
        id = request.first;
        final owner = await HarmonyHost.field<String>('catalogOwner');
        final batch = await compute(parseHarmonySync, (
          request.last,
          owner,
          harmonyCatalogTime,
        ));
        result = await harmonyCatalog.sync(batch);
        applied = await reload();
      } catch (_) {
        if (id == null) return;
      }
      final status = result == null
          ? 'failed'
          : '${applied ? 'ok' : 'reload'}:${result.added}:${result.changed}:${result.removed}:${result.invalid}';
      try {
        await _channel.invokeMethod<void>('catalogSyncResult', '$id:$status');
      } on PlatformException {
        // The ability may detach after the local write completed.
      }
      if (_active) report(result, applied);
    }

    void enqueue() {
      _pending = _pending.then((_) => take()).catchError((Object _) {});
    }

    _channel.setMethodCallHandler((call) async {
      if (call.method == 'available') enqueue();
    });
    enqueue();
  }

  void dispose() {
    _active = false;
    _channel.setMethodCallHandler(null);
  }
}
