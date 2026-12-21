import 'dart:async';
import 'dart:io';

import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/platform/harmony/bridge/harmony_bridge.dart';
import 'package:fl_clash/plugins/harmony_service.dart';
import 'package:flutter/services.dart';
import 'package:rust_api/rust_api.dart' show NetworkState;

String harmonyDnsServers(Iterable<String> values) {
  final servers = <String>{};
  for (final value in values) {
    var address = InternetAddress.tryParse(value);
    if (address == null || value.contains('%')) continue;
    final bytes = address.rawAddress;
    if (bytes.length == 16 &&
        bytes.take(10).every((octet) => octet == 0) &&
        bytes[10] == 255 &&
        bytes[11] == 255) {
      address = InternetAddress.fromRawAddress(bytes.sublist(12));
    }
    if (address.isMulticast ||
        address.isLoopback ||
        address.isLinkLocal ||
        const {
          '::',
          '0.0.0.0',
          '255.255.255.255',
          '198.18.0.1',
          '198.18.0.2',
          'fdfe:dcba:9876::1',
          'fdfe:dcba:9876::2',
        }.contains(address.address)) {
      continue;
    }
    servers.add(
      address.type == InternetAddressType.IPv6
          ? '[${address.address}]:53'
          : '${address.address}:53',
    );
  }
  return servers.join(',');
}

abstract final class HarmonyNetwork {
  static Stream<NetworkState> networkChanges() {
    late final StreamController<NetworkState> controller;
    controller = StreamController<NetworkState>(
      onListen: () async {
        HarmonyBridge.channel.setMethodCallHandler((call) async {
          if (call.method != 'network') throw MissingPluginException();
          final data = call.arguments as Map;
          final dns = (data['dns'] as List).cast<String>();
          if (data['vpn'] != true && harmonyService.harmonyHosted != true) {
            final servers = harmonyDnsServers(dns);
            await coreController.api
                .updateNetwork(
                  dnsServers: servers.isEmpty ? [] : servers.split(','),
                )
                .catchError((Object _) {});
          }
          if (controller.isClosed) return;
          controller.add(
            NetworkState(wifi: data['wifi'] == true, vpn: data['vpn'] == true),
          );
        });
        await HarmonyBridge.channel.invokeMethod<void>('watchNetwork');
      },
      onCancel: () async {
        HarmonyBridge.channel.setMethodCallHandler(null);
        try {
          await HarmonyBridge.channel.invokeMethod<void>('unwatchNetwork');
        } finally {
          unawaited(controller.close());
        }
      },
    );
    return controller.stream;
  }
}
