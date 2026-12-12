import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fl_clash/common/file.dart';
import 'package:fl_clash/core/method.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony.dart';

typedef _Post =
    Pointer<NativeFunction<Int8 Function(Int64, Pointer<Dart_CObject>)>>;
typedef HarmonyVpnStream = ({
  Stream<Uint8List> bytes,
  void Function(String) write,
  void Function() close,
});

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
    final start = _native.lookupFunction<Int32 Function(), int Function()>(
      'HMProbe',
    );
    final stop = _native.lookupFunction<Void Function(), void Function()>(
      'HMStop',
    );
    if (start() != 1) {
      throw StateError('VPN IPC server unavailable');
    }
    final probe = HarmonyVpn((_) {}, () {});
    try {
      if (!await probe.attach(probe: true)) {
        throw StateError('VPN IPC handshake failed');
      }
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
  static final _native = DynamicLibrary.open('libhmcore.so');
  static final _connect = _native
      .lookupFunction<
        Void Function(_Post, Int64, Int32),
        void Function(_Post, int, int)
      >('HMConnect');
  static final _write = _native
      .lookupFunction<
        Int32 Function(Int64, Pointer<Utf8>),
        int Function(int, Pointer<Utf8>)
      >('HMWrite');
  static final _disconnect = _native
      .lookupFunction<Void Function(Int64), void Function(int)>('HMDisconnect');

  HarmonyVpnStream? _socket;
  bool get active => _socket != null;

  Future<bool> attach({bool probe = false}) async {
    if (active) return true;
    final inbox = ReceivePort();
    final port = inbox.sendPort.nativePort;
    _connect(NativeApi.postCObject, port, probe ? 1 : 0);
    return handshake((
      bytes: inbox.cast<Uint8List>().takeWhile((data) => data.isNotEmpty),
      write: (line) {
        final ok = using(
          (arena) => _write(port, line.toNativeUtf8(allocator: arena)),
        );
        if (ok != 1) throw StateError('VPN request unavailable');
      },
      close: () {
        _disconnect(port);
        inbox.close();
      },
    ));
  }

  Future<bool> handshake(HarmonyVpnStream socket) async {
    if (active) {
      socket.close();
      throw StateError('VPN already connected');
    }
    final ready = Completer<bool>();
    void closed() {
      socket.close();
      if (!ready.isCompleted) {
        ready.complete(false);
      }
      if (_socket?.bytes != socket.bytes) return;
      _socket = null;
      _failPending();
      onStopped();
    }

    utf8.decoder
        .bind(socket.bytes)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (line == 'ready true' && !ready.isCompleted) {
              _socket = socket;
              ready.complete(true);
              return;
            }
            if (_socket?.bytes != socket.bytes) return;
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
      return await ready.future.timeout(const Duration(seconds: 2)) && active;
    } catch (_) {
      socket.close();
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
      _socket!.write('${jsonEncode(call)}\n');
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
    socket?.close();
    _failPending();
  }
}
