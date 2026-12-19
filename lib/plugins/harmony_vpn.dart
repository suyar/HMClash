import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';
import 'dart:isolate';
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

  int? _host;
  int? get hostGeneration => active ? _host : null;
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
    final version = DynamicLibrary.open(
      'libconcord_tsnet.so',
    ).lookupFunction<Int32 Function(), int Function()>('cts_abi_version');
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

  HarmonyVpn(
    this.onEvent,
    this.onStopped, {
    this.reconnect,
    this.onReconnect,
    this.claimLocal,
    this.onReset,
    this.releaseOrphan,
  });
  final Future<bool> Function()? releaseOrphan;
  final void Function()? onReconnect;
  final void Function()? onReset;
  final bool Function()? claimLocal;

  static final _lease = _native
      .lookupFunction<Int32 Function(Int32), int Function(int)>('HMCoreLease');
  static bool claimCore() => _lease(1) == 1;
  static void yieldCore() => _lease(0);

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
  var _cleanupRequested = false;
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
              try {
                final value = jsonDecode(line.substring(6));
                final host = value is Map ? value['host'] : null;
                final stamp = value is Map
                    ? value['tunnel']
                    : value == true
                    ? 0
                    : value;
                if (value is Map && (host is! int || host <= 0)) {
                  throw const FormatException();
                }
                if (stamp is! int ||
                    stamp < 0 ||
                    stamp > DateTime.now().millisecondsSinceEpoch) {
                  throw const FormatException();
                }
                _host = host as int?;
                _startedAt = stamp == 0
                    ? null
                    : DateTime.fromMillisecondsSinceEpoch(stamp);
              } on FormatException {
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
    _cleanupRequested = false;
    _recovery = Completer<bool>();
    unawaited(_recover(_recovery!));
  }

  Future<void> _recover(Completer<bool> attempt) async {
    final previous = _host;
    final hadTunnel = _startedAt != null;
    final retries = _cleanupRequested ? 10 : 3;
    for (var i = 0; i < retries; i++) {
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
        attempt.complete(true);
        onReconnect?.call();
        if (_host != previous || (hadTunnel && _startedAt == null)) {
          onReset?.call();
        }
        return;
      }
    }
    if (!_visible) {
      _waitingForResume = true;
      return;
    }
    if (claimLocal?.call() == false) {
      await Future<void>.delayed(const Duration(seconds: 1));
      if (_recovery == attempt) unawaited(_recover(attempt));
      return;
    }
    if (hadTunnel && !_cleanupRequested && releaseOrphan != null) {
      try {
        final requested = await releaseOrphan!();
        if (_recovery != attempt) return;
        _cleanupRequested = requested;
      } on Exception {
        if (_recovery != attempt) return;
        _cleanupRequested = true;
      }
      if (_cleanupRequested || !_visible) {
        unawaited(_recover(attempt));
        return;
      }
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
    // The host serializes these operations with ping. Each has its own timeout.
    if (_pending.containsKey('mount') || _pending.containsKey('unmount')) {
      return;
    }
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
    // Returning false retires the session before the reconnect can hand it off.
    if (_recovery != null) throw StateError('The Harmony Core is reconnecting');
    final socket = _socket;
    if (socket == null) return false;
    try {
      socket.write('${utf8.decode(bytes)}\n');
      return true;
    } on StateError {
      if (reconnect == null) return false;
      _lost(socket);
      socket.close();
      rethrow;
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

  static Future<File> _preference() async =>
      File('${(await HarmonyHost.directory('cache')).path}/concord-host');

  Future<bool> releaseSavedInterface() async {
    final attempt = _recovery;
    final files = await HarmonyHost.directory('files');
    final saved = await File('${files.path}/harmony-vpn-id').exists();
    if (!saved || !_visible || attempt == null || attempt != _recovery) {
      return false;
    }
    // Only a VpnExtensionContext can release the saved ID. Never remount here.
    yieldCore();
    await HarmonyHost.channel
        .invokeMethod<void>('startVpn')
        .timeout(const Duration(seconds: 3));
    return true;
  }

  Future<void> restoreHost() async {
    if (!enabled || await attach()) return;
    if (!await (await _preference()).exists()) return;
    try {
      await startHost();
    } on Exception {
      await forgetHost();
    }
  }

  Future<void> forgetHost() async {
    await (await _preference()).safeDelete();
  }

  static Future<void> waitForHost(
    Future<void> request,
    Future<bool> Function() connect, {
    Duration timeout = const Duration(seconds: 18),
  }) async {
    AsyncError? failure;
    unawaited(
      request.catchError((Object error, StackTrace stack) {
        failure = AsyncError(error, stack);
      }),
    );
    final timer = Stopwatch()..start();
    while (timer.elapsed < timeout) {
      if (failure case final error?) {
        Error.throwWithStackTrace(error.error, error.stackTrace);
      }
      try {
        if (await connect()) return;
      } on TimeoutException {
        // The previous UI connection can still be closing.
      }
      await Future<void>.delayed(const Duration(milliseconds: 150));
    }
    throw MessageException(currentAppLocalizations.vpnPermissionNotGranted);
  }

  Future<void> startHost() async {
    if (active) return;
    final api = await HarmonyHost.field<int>('api');
    if (!enabled || api < 22) {
      throw UnsupportedError('HarmonyOS VPN requires API 22 and a VPN build');
    }
    try {
      await waitForHost(
        HarmonyHost.channel.invokeMethod<void>('startVpn'),
        attach,
      );
      try {
        await (await _preference()).writeAsString('1');
      } on FileSystemException {
        // A cache write failure must not invalidate a live IPC session.
      }
    } catch (_) {
      if (!active) {
        await HarmonyHost.channel
            .invokeMethod<void>('stopVpn')
            .timeout(const Duration(seconds: 2))
            .catchError((Object _) {});
      }
      rethrow;
    }
  }

  Future<void> mount(VpnOptions options) async {
    final api = await HarmonyHost.field<int>('api');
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
    await changeTunnel(
      jsonEncode({
        'trafficTest': const bool.fromEnvironment('HARMONY_TRAFFIC_TEST'),
        'vpn': effectiveOptions(options).copyWith(routeAddress: routes),
      }),
    );
  }

  Future<void> changeTunnel(String? options) async {
    final socket = _socket;
    if (socket == null) throw StateError('Concord host disconnected');
    final op = options == null ? 'unmount' : 'mount';
    final bytes = await _request(
      socket,
      op,
      options == null ? op : '$op $options',
      const Duration(seconds: 45),
    );
    if (_socket != socket) throw StateError('Concord host changed');
    final reply = jsonDecode(utf8.decode(bytes)) as Map;
    final stamp = reply['tunnel'] as int;
    _startedAt = stamp == 0 ? null : DateTime.fromMillisecondsSinceEpoch(stamp);
    if (reply['ok'] != true || (stamp > 0) != (options != null)) {
      throw MessageException(currentAppLocalizations.vpnServiceStartFailed);
    }
    if (stamp > 0) _sendStatus();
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
    _host = null;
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
