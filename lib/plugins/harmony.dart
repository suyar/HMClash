import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';

import 'package:ffi/ffi.dart';
import 'package:fl_clash/common/boot_record.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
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

AppExitInfo? harmonyExitInfo(List<Object?>? values) {
  if (values case [final int code, final raw, ...]) {
    final stamp = int.tryParse('$raw');
    if (stamp == null || stamp <= 0) return null;
    final reason = switch (code) {
      1 || 5 => AppExitReason.anr,
      2 => AppExitReason.exitSelf,
      3 => AppExitReason.crashNative,
      4 => AppExitReason.crash,
      6 || 7 => AppExitReason.excessiveResourceUsage,
      8 => AppExitReason.packageUpdated,
      9 => AppExitReason.userRequested,
      10 => AppExitReason.signaled,
      _ => AppExitReason.unknown,
    };
    final ms = switch (stamp) {
      < 100000000000 => stamp * 1000,
      >= 100000000000000000 => stamp ~/ 1000000,
      >= 100000000000000 => stamp ~/ 1000,
      _ => stamp,
    };
    return AppExitInfo(
      reason: reason,
      timestamp: ms,
      recovered: values.length == 3 && values.last == true,
    );
  }
  return null;
}

class HarmonyHost {
  static const appName = 'HMClash';
  static const bundle = 'com.follow.hmclash';
  static const loopbackTest = bool.fromEnvironment('HARMONY_LOOPBACK_TEST');

  static Future<void> verifyTraffic(int port) async {
    const limit = Duration(seconds: 6);
    Future<void> check(String name, String proxy) async {
      final client = HttpClient()
        ..connectionTimeout = limit
        ..findProxy = (_) => proxy;
      String status;
      try {
        final request = await client
            .getUrl(Uri.https('developer.huawei.com', '/'))
            .timeout(limit);
        request.followRedirects = false;
        final response = await request.close().timeout(limit);
        status = 'HTTP ${response.statusCode}';
        await response.drain<void>().timeout(limit);
      } on HandshakeException catch (error) {
        status = error.toString().contains('CERTIFICATE_VERIFY_FAILED')
            ? 'certificate error'
            : 'TLS interrupted';
      } on SocketException catch (error) {
        status = 'socket ${error.osError?.errorCode}';
      } catch (error) {
        status = error.runtimeType.toString();
      } finally {
        client.close(force: true);
      }
      await channel.invokeMethod<void>('traffic', '$name $status');
    }

    await Future.wait([
      check('system', 'DIRECT'),
      check('mixed', 'PROXY 127.0.0.1:$port'),
    ]);
  }

  static Future<void> checkListener(int port) async {
    const timeout = Duration(seconds: 5);
    final host = InternetAddress.loopbackIPv4;
    final server = await HttpServer.bind(host, 0);
    final client = HttpClient()
      ..connectionTimeout = timeout
      ..findProxy = (_) => 'PROXY 127.0.0.1:$port';
    final nonce = DateTime.now().microsecondsSinceEpoch.toString();
    server.listen((request) {
      request.response.write(nonce);
      unawaited(request.response.close());
    });
    try {
      final request = await client
          .get(host.address, server.port, '/')
          .timeout(timeout);
      final response = await request.close().timeout(timeout);
      final proxyPort = response.connectionInfo?.remotePort;
      final body = await utf8.decoder.bind(response).join().timeout(timeout);
      if (body != nonce || proxyPort != port) {
        throw StateError('HTTP proxy round trip failed');
      }
      final socket = await Socket.connect(host, port, timeout: timeout);
      try {
        socket.add([5, 1, 0]);
        final answer = await socket
            .expand((b) => b)
            .take(2)
            .toList()
            .timeout(timeout);
        if (answer.length != 2 || answer[0] != 5 || answer[1] != 0) {
          throw StateError('SOCKS negotiation failed');
        }
      } finally {
        socket.destroy();
      }
      await channel.invokeMethod<void>('loopbackPassed');
    } finally {
      client.close(force: true);
      await server.close(force: true);
    }
  }

  static Future<void> verifyStartup() async {
    final core = HarmonyCore();
    final responses = await Future.wait(
      List.generate(4, (i) async {
        final id = 'probe-$i';
        final bytes = await core.invoke(
          jsonEncode({'id': id, 'method': 'core.initialized'}),
        );
        final result = jsonDecode(utf8.decode(bytes)) as Map;
        return result['id'] == id && result['result'] is bool;
      }),
    ).timeout(const Duration(seconds: 10));
    if (responses.contains(false)) throw StateError('Invalid Core response');
    await channel.invokeMethod<void>('ready');
  }

  static void diagnose(String stage, Object error, StackTrace? stack) {
    final frames = stack.toString().split('\n').take(6).join('\n');
    unawaited(
      channel
          .invokeMethod<void>(
            'diagnose',
            '$stage ${error.runtimeType}\n$frames',
          )
          .catchError((Object _) {}),
    );
  }

  static const channel = MethodChannel('flclash/harmony');

  static Future<bool?> httpProxyEnabled() async {
    try {
      return await channel
          .invokeMethod<bool>('httpProxyEnabled')
          .timeout(const Duration(seconds: 3));
    } catch (_) {
      return null;
    }
  }

  static Future<bool> openNetworkSettings({required bool certificates}) async {
    try {
      return await channel.invokeMethod<bool>(
            certificates ? 'openCaSettings' : 'openWlanSettings',
          ) ??
          false;
    } catch (_) {
      return false;
    }
  }

  static Future<AppExitInfo?> lastExit() async {
    try {
      return harmonyExitInfo(
        await channel.invokeListMethod<Object?>('lastExit'),
      );
    } on PlatformException {
      return null;
    }
  }

  static Stream<NetworkState> networkChanges() {
    late final StreamController<NetworkState> controller;
    final core = HarmonyCore();
    controller = StreamController<NetworkState>(
      onListen: () async {
        channel.setMethodCallHandler((call) async {
          if (call.method != 'network') throw MissingPluginException();
          final data = call.arguments as Map;
          final dns = (data['dns'] as List).cast<String>();
          if (data['vpn'] != true) {
            core.updateDns(harmonyDnsServers(dns));
          }
          controller.add(
            NetworkState(wifi: data['wifi'] == true, vpn: data['vpn'] == true),
          );
        });
        await channel.invokeMethod<void>('watchNetwork');
      },
      onCancel: () async {
        channel.setMethodCallHandler(null);
        try {
          await channel.invokeMethod<void>('unwatchNetwork');
        } finally {
          unawaited(controller.close());
        }
      },
    );
    return controller.stream;
  }

  static Future<bool> openUrl(Uri uri) async {
    if (!{'http', 'https'}.contains(uri.scheme) || uri.host.isEmpty) {
      return false;
    }
    return await channel.invokeMethod<bool>('openUrl', uri.toString()) ?? false;
  }

  static final _info = channel.invokeMapMethod<String, Object>('environment');

  static Future<T> field<T>(String key) async {
    final value = (await _info)?[key];
    if (value is T) return value;
    throw StateError('Invalid HarmonyOS environment field $key');
  }

  static Future<Directory> directory(String name) async =>
      Directory(await field<String>(name));

  static Future<PackageInfo> package() async => PackageInfo(
    appName: appName,
    packageName: await field<String>('bundle'),
    version: await field<String>('version'),
    buildNumber: (await field<int>('build')).toString(),
  );
}

typedef _Post =
    Pointer<NativeFunction<Int8 Function(Int64, Pointer<Dart_CObject>)>>;
typedef _Invoke = Void Function(_Post, Int64, Pointer<Utf8>);
typedef _Listen = Void Function(_Post, Int64);

class HarmonyCore {
  final _library = DynamicLibrary.open('libhmcore.so');
  late final _dns = _library
      .lookupFunction<
        Void Function(Pointer<Utf8>),
        void Function(Pointer<Utf8>)
      >('HMDns');

  void updateDns(String servers) {
    using((arena) => _dns(servers.toNativeUtf8(allocator: arena)));
  }

  late final _invoke = _library
      .lookupFunction<_Invoke, void Function(_Post, int, Pointer<Utf8>)>(
        'HMInvoke',
      );
  late final _events = _library
      .lookupFunction<_Listen, void Function(_Post, int)>('HMEvents');
  ReceivePort? _port;

  void listen(void Function(Uint8List bytes) onEvent) {
    if (_port != null) return;
    final port = ReceivePort();
    port.cast<Uint8List>().listen(onEvent);
    _events(NativeApi.postCObject, port.sendPort.nativePort);
    _port = port;
  }

  Future<Uint8List> invoke(String json) async {
    final port = ReceivePort();
    try {
      using((arena) {
        _invoke(
          NativeApi.postCObject,
          port.sendPort.nativePort,
          json.toNativeUtf8(allocator: arena),
        );
      });
      return await port.cast<Uint8List>().first.timeout(
        const Duration(minutes: 10),
      );
    } finally {
      port.close();
    }
  }

  void detach() {
    if (_port == null) return;
    _events(NativeApi.postCObject, 0);
    _port?.close();
    _port = null;
  }
}
