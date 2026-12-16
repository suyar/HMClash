import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';
import 'package:fl_clash/common/cidr.dart';
import 'package:fl_clash/common/file.dart';
import 'package:fl_clash/common/exception.dart';
import 'package:fl_clash/common/app_localizations.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony.dart';

typedef _Post =
    Pointer<NativeFunction<Int8 Function(Int64, Pointer<Dart_CObject>)>>;
typedef HarmonyVpnStream = ({
  Stream<Uint8List> bytes,
  void Function(String) write,
  void Function() close,
});

typedef HarmonyApplications = ({List<String> names, int hidden});

class HarmonyVpn {
  static const enabled = bool.fromEnvironment('HARMONY_VPN');
  static const maxMtu = 1500;
  static int applicationLimit(int api) => api >= 23 ? 256 : 64;

  static int routeLimit(int api) => api >= 23 ? 10000 : 1024;

  static bool validRoutes(VpnOptions options, int api) {
    if (options.routeAddress.isEmpty) return true;
    var count = 0;
    for (final route in options.routeAddress) {
      if (!options.ipv6 && route.contains(':')) continue;
      if (++count > routeLimit(api) || !isCidr(route)) return false;
    }
    return count > 0;
  }

  static Future<List<String>> tunnelRoutes(VpnOptions options) async {
    if (options.routeAddress.isEmpty) return const [];
    final routes = options.routeAddress
        .where((route) => options.ipv6 || !route.contains(':'))
        .toList();
    // Private-network exclusions can also remove the tunnel's own DNS server.
    final missing = await subtractCidrsTask([
      '198.18.0.2/32',
      if (options.ipv6) 'fdfe:dcba:9876::2/128',
    ], routes);
    return [...routes, ...missing];
  }

  DateTime? _startedAt;
  DateTime? get startedAt => active ? _startedAt : null;

  static int effectiveMtu(int mtu) =>
      mtu == 0 ? maxMtu : mtu.clamp(minTunMtu, maxMtu);

  static VpnOptions effectiveOptions(VpnOptions options) => options.copyWith(
    mtu: effectiveMtu(options.mtu),
    systemProxy: false,
    allowBypass: false,
    bypassDomain: const [],
  );

  static Future<void> verifyIpc() async {
    final version = DynamicLibrary.open('libconcord_tsnet.so')
        .lookupFunction<Int32 Function(), int Function()>('cts_abi_version');
    if (version() != 12) throw StateError('Concord tsnet ABI mismatch');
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
          final result = await probe.check('$i');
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

  HarmonyVpn(this.onEvent, this.onStopped, {this.reconnect, this.onReconnect});
  final void Function()? onReconnect;

  final void Function(Uint8List) onEvent;
  final void Function() onStopped;
  final HarmonyVpnStream Function()? reconnect;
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
  Completer<bool>? _recovery;
  var _waitingForResume = false;
  var _visible = true;
  String? _status;

  void configureStatus(List<String> values) {
    if (_status == null && values.isEmpty) return;
    _status = 'status ${jsonEncode(values)}\n';
    _sendStatus();
  }

  void _sendStatus() {
    final message = _status;
    if (message == null) return;
    try {
      _socket?.write(message);
    } on StateError {
      // A reconnect replays the latest choice, including an opt-out.
    }
  }

  var _generation = 0;
  bool get active => _socket != null || _recovery != null;

  Future<bool> attach({bool probe = false}) async {
    if (_socket != null) return true;
    return _recovery?.future ?? handshake(open(probe: probe));
  }

  static HarmonyVpnStream open({bool probe = false}) {
    final inbox = ReceivePort();
    final port = inbox.sendPort.nativePort;
    _connect(NativeApi.postCObject, port, probe ? 1 : 0);
    return (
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
    );
  }

  Future<bool> handshake(HarmonyVpnStream socket) async {
    if (_socket != null) {
      socket.close();
      throw StateError('VPN already connected');
    }
    final generation = _generation;
    final ready = Completer<bool>();
    void closed() {
      if (!ready.isCompleted) {
        ready.complete(false);
      }
      _lost(socket);
      socket.close();
    }

    utf8.decoder
        .bind(socket.bytes)
        .transform(const LineSplitter())
        .listen(
          (line) {
            if (generation != _generation) return;
            if (line.startsWith('ready ') && !ready.isCompleted) {
              final stamp = int.tryParse(line.substring(6));
              if (stamp != null &&
                  stamp > 0 &&
                  stamp <= DateTime.now().millisecondsSinceEpoch) {
                _startedAt = DateTime.fromMillisecondsSinceEpoch(stamp);
              } else if (line != 'ready true') {
                closed();
                return;
              }
              _socket = socket;
              _sendStatus();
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
      return await ready.future.timeout(const Duration(seconds: 2)) &&
          _socket?.bytes == socket.bytes;
    } catch (_) {
      if (!ready.isCompleted) ready.complete(false);
      socket.close();
      rethrow;
    }
  }

  void _lost(HarmonyVpnStream socket) {
    if (_socket?.bytes != socket.bytes) return;
    _socket = null;
    final release = _pending.remove('release');
    _failPending();
    if (release != null) {
      release.complete(Uint8List(0));
      return;
    }
    if (reconnect == null) {
      onStopped();
      return;
    }
    if (_recovery != null) return;
    _recovery = Completer<bool>();
    unawaited(_recover(_recovery!));
  }

  Future<void> _recover(Completer<bool> attempt) async {
    for (var i = 0; i < 3; i++) {
      if (i > 0) await Future<void>.delayed(const Duration(milliseconds: 300));
      if (_recovery != attempt) return;
      if (!_visible) {
        _waitingForResume = true;
        return;
      }
      try {
        await handshake(reconnect!());
      } on Exception {
        // The extension can still be waking up when the UI resumes.
      }
      if (_recovery != attempt) return;
      if (_socket != null) {
        _recovery = null;
        onReconnect?.call();
        attempt.complete(true);
        return;
      }
    }
    if (!_visible) {
      _waitingForResume = true;
      return;
    }
    _recovery = null;
    attempt.complete(false);
    onStopped();
  }

  void setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    if (!visible) return;
    final attempt = _recovery;
    if (attempt != null && _waitingForResume) {
      _waitingForResume = false;
      unawaited(_recover(attempt));
    } else if (attempt == null && _socket != null && reconnect != null) {
      unawaited(_checkConnection(_socket!));
    }
  }

  Future<void> _checkConnection(HarmonyVpnStream socket) async {
    const ping = '0';
    if (_pending.containsKey(ping)) return;
    try {
      await check(ping, timeout: const Duration(seconds: 3));
    } catch (_) {
      if (!_visible || _socket?.bytes != socket.bytes) return;
      _lost(socket);
      socket.close();
    }
  }

  void _failPending() {
    for (final reply in _pending.values) {
      reply.completeError(StateError('VPN connection lost'));
    }
    _pending.clear();
  }

  bool sendFrame(Uint8List bytes) {
    final socket = _socket;
    if (socket == null) return false;
    try {
      socket.write('${utf8.decode(bytes)}\n');
      return true;
    } on StateError {
      return false;
    }
  }

  Future<Uint8List> check(
    String id, {
    Duration timeout = const Duration(minutes: 10),
  }) async {
    final recovery = _recovery;
    if (recovery != null && !await recovery.future) {
      throw StateError('VPN connection lost');
    }
    final socket = _socket;
    if (socket == null) throw StateError('VPN connection lost');
    return _request(socket, id, 'ping $id', timeout);
  }

  Future<bool> reloadCatalog() async {
    final socket = _socket;
    if (socket == null) return !active;
    final reply = await _request(
      socket,
      'catalog',
      'catalog',
      const Duration(seconds: 2),
    );
    return utf8.decode(reply) == 'true';
  }

  Future<HarmonyApplications> applications() async {
    final socket = _socket;
    if (socket == null) return (names: const <String>[], hidden: 0);
    final bytes = await _request(
      socket,
      'apps',
      'apps',
      const Duration(seconds: 2),
    );
    final response = jsonDecode(utf8.decode(bytes)) as Map;
    return (
      names: (response['Names'] as List).cast<String>(),
      hidden: response['Hidden'] as int,
    );
  }

  Future<Uint8List> _request(
    HarmonyVpnStream socket,
    String id,
    String message,
    Duration timeout,
  ) async {
    if (_pending.containsKey(id)) throw StateError('Duplicate Core request ID');
    final reply = Completer<Uint8List>();
    _pending[id] = reply;
    try {
      socket.write('$message\n');
      return await reply.future.timeout(timeout);
    } finally {
      _pending.remove(id);
    }
  }

  Future<void> start(SharedState state) async {
    if (active) return;
    final api = await HarmonyHost.field<int>('api');
    if (!enabled || api < 22) {
      throw UnsupportedError('HarmonyOS VPN requires API 22 and a VPN build');
    }
    final options = state.vpnOptions!;
    final routes = validRoutes(options, api)
        ? await tunnelRoutes(options)
        : null;
    if (routes == null || routes.length > routeLimit(api)) {
      throw MessageException(
        currentAppLocalizations.harmonyRouteError(routeLimit(api)),
      );
    }
    final acl = options.accessControlProps;
    if (acl.enable &&
        (acl.currentList.isEmpty ||
            acl.currentList.length > applicationLimit(api))) {
      throw MessageException(
        currentAppLocalizations.harmonyApplicationLimit(applicationLimit(api)),
      );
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
        'vpn': effectiveOptions(options).copyWith(routeAddress: routes),
        'setup': {
          ...state.setupParams.toJson(),
          if (state.setupParams.base case final base?) ...{
            'profile': {'path': base.path},
            'overlay': base.overlay,
          },
        },
      }),
    );
    try {
      await HarmonyHost.channel.invokeMethod<void>('startVpn', nonce);
      for (var i = 0; i < 150; i++) {
        if (await failure.exists()) {
          final detail = await failure.readAsString();
          final reason =
              RegExp(
                r'^(request|applications|network|protection|interface|core) -?\d+$',
              ).hasMatch(detail)
              ? ' ($detail)'
              : '';
          throw MessageException(
            currentAppLocalizations.vpnServiceStartFailed + reason,
          );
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
    final socket = _socket;
    if (socket != null) {
      try {
        await _request(
          socket,
          'release',
          'release',
          const Duration(seconds: 3),
        );
      } catch (_) {
        // The system may have already stopped the extension.
      }
    }
    await HarmonyHost.channel.invokeMethod<void>('stopVpn');
    detach();
  }

  void detach() {
    _status = null;
    _startedAt = null;
    _generation++;
    _waitingForResume = false;
    _recovery?.complete(false);
    _recovery = null;
    final socket = _socket;
    _socket = null;
    socket?.close();
    _failPending();
  }
}
