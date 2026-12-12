import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fl_clash/common/file.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony.dart';

class HarmonyVpn {
  static const enabled = bool.fromEnvironment('HARMONY_VPN');
  static const maxMtu = 1500;

  static int effectiveMtu(int mtu) =>
      mtu == 0 ? maxMtu : mtu.clamp(minTunMtu, maxMtu);

  static VpnOptions effectiveOptions(VpnOptions options) => options.copyWith(
    mtu: effectiveMtu(options.mtu),
    systemProxy: false,
    allowBypass: false,
    bypassDomain: const [],
  );

  static Future<void> verifyIpc() async {
    final directory = (await HarmonyHost.directory('temp')).path;
    final native = DynamicLibrary.open('libhmcore.so');
    final start = native
        .lookupFunction<
          Int32 Function(Pointer<Utf8>),
          int Function(Pointer<Utf8>)
        >('HMProbe');
    final stop = native.lookupFunction<Void Function(), void Function()>(
      'HMStop',
    );
    if (using((arena) => start(directory.toNativeUtf8(allocator: arena))) !=
        1) {
      throw StateError('VPN IPC server unavailable');
    }
    final probe = HarmonyVpn((_) {}, () {});
    try {
      final address = InternetAddress(
        '$directory/hm-probe.sock',
        type: InternetAddressType.unix,
      );
      final socket = await Socket.connect(
        address,
        0,
        timeout: const Duration(seconds: 2),
      );
      await probe.handshake(socket);
      await Future.wait(
        List.generate(8, (i) async {
          final result = await probe.invoke(
            CoreMethodCall(id: '$i', method: CoreMethod.coreInitialized),
          );
          final response = jsonDecode(utf8.decode(result)) as Map;
          if (response['id'] != '$i' || response['result'] is! bool) {
            throw StateError('VPN IPC response mismatch');
          }
        }),
      ).timeout(const Duration(seconds: 5));
      await HarmonyHost.channel.invokeMethod<void>('ipcPassed');
    } finally {
      probe.detach();
      stop();
    }
  }

  HarmonyVpn(this.onEvent, this.onStopped);

  final void Function(Uint8List) onEvent;
  final void Function() onStopped;
  final _pending = <String, Completer<Uint8List>>{};
  Socket? _socket;
  bool get active => _socket != null;

  Future<bool> attach() async {
    if (active) return true;
    final path = (await HarmonyHost.directory('files')).path;
    final address = InternetAddress(
      '$path/harmony-vpn.sock',
      type: InternetAddressType.unix,
    );
    final Socket socket;
    try {
      socket = await Socket.connect(
        address,
        0,
        timeout: const Duration(seconds: 1),
      );
    } on SocketException {
      return false;
    }
    return handshake(socket);
  }

  Future<bool> handshake(Socket socket) async {
    if (active) {
      socket.destroy();
      throw StateError('VPN already connected');
    }
    final ready = Completer<void>();
    void closed() {
      socket.destroy();
      if (!ready.isCompleted) {
        ready.completeError(StateError('VPN handshake failed'));
      }
      if (_socket != socket) return;
      _socket = null;
      _failPending();
      onStopped();
    }

    utf8.decoder
        .bind(socket)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (line == 'ready true' && !ready.isCompleted) {
              _socket = socket;
              ready.complete();
              return;
            }
            if (_socket != socket) return;
            final index = line.indexOf(' ');
            if (index < 1) return;
            final id = line.substring(0, index);
            final data = utf8.encode(line.substring(index + 1));
            if (id == 'event') {
              onEvent(data);
            } else {
              _pending.remove(id)?.complete(data);
            }
          },
          onError: (Object _) => closed(),
          onDone: closed,
          cancelOnError: true,
        );
    try {
      await ready.future.timeout(const Duration(seconds: 2));
      return active;
    } catch (_) {
      socket.destroy();
      rethrow;
    }
  }

  void _failPending() {
    for (final reply in _pending.values) {
      reply.completeError(StateError('VPN connection lost'));
    }
    _pending.clear();
  }

  Future<Uint8List> invoke(CoreMethodCall call) async {
    final id = call.id!;
    if (_pending.containsKey(id)) throw StateError('Duplicate Core request ID');
    final reply = Completer<Uint8List>();
    _pending[id] = reply;
    try {
      _socket!.add(utf8.encode('${jsonEncode(call)}\n'));
      return await reply.future.timeout(const Duration(minutes: 10));
    } finally {
      _pending.remove(id);
    }
  }

  Future<void> start(SharedState state) async {
    if (active) return;
    if (!enabled || await HarmonyHost.field<int>('api') < 22) {
      throw UnsupportedError('HarmonyOS VPN requires API 22 and a VPN build');
    }
    final home = (await HarmonyHost.directory('files')).path;
    final request = File('$home/harmony-vpn.json');
    final random = Random.secure();
    final nonce = base64Url.encode(
      List.generate(24, (_) => random.nextInt(256)),
    );
    final failure = File('$home/vpn-failed-$nonce');
    await request.writeAsStringAtomically(
      jsonEncode({
        'nonce': nonce,
        'trafficTest': const bool.fromEnvironment('HARMONY_TRAFFIC_TEST'),
        'expires': DateTime.now()
            .add(const Duration(minutes: 3))
            .millisecondsSinceEpoch,
        'vpn': effectiveOptions(state.vpnOptions!),
        'setup': state.setupParams!,
        'resolvers': HarmonyHost.physicalDns,
      }),
    );
    try {
      await HarmonyHost.channel.invokeMethod<void>('startVpn', nonce);
      for (var i = 0; i < 150; i++) {
        if (await failure.exists()) {
          throw StateError('HarmonyOS VPN extension failed to start');
        }
        if (await attach()) return;
        await Future<void>.delayed(const Duration(milliseconds: 150));
      }
      throw TimeoutException('VPN Core did not become ready');
    } catch (_) {
      await HarmonyHost.channel
          .invokeMethod<void>('stopVpn')
          .catchError((Object _) {});
      rethrow;
    } finally {
      await request.safeDelete();
      await failure.safeDelete();
    }
  }

  Future<void> stop() async {
    if (!active) return;
    await HarmonyHost.channel.invokeMethod<void>('stopVpn');
    detach();
  }

  void detach() {
    final socket = _socket;
    _socket = null;
    socket?.destroy();
    _failPending();
  }
}
