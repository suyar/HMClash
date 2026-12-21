import 'dart:ffi';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:fl_clash/core/api/channels/ffi_channel.dart';
import 'package:fl_clash/plugins/harmony_vpn.dart';

class HarmonyLibrary implements ConcordLibrary {
  final HarmonyVpn vpn;
  late final NativeConcordLibrary _local = NativeConcordLibrary.open();
  SendPort? _remote;

  HarmonyLibrary(this.vpn);

  @override
  bool initialize() => true;

  @override
  int get vmPostCObjectAddress => NativeApi.postCObject.address;

  @override
  bool vmAcceptsNativePost(SendPort port) => postNullFromNative(port);

  late final bool _localReady = _startLocal();

  bool _startLocal() {
    final start = DynamicLibrary.open('libconcord.so')
        .lookupFunction<
          Int32 Function(Pointer<Void>, Pointer<Void>),
          int Function(Pointer<Void>, Pointer<Void>)
        >('concord_start');
    return start(nullptr, nullptr) == 0 && _local.initialize();
  }

  @override
  int open(SendPort port) {
    if (!vpn.active) {
      if (!HarmonyVpn.claimCore()) return 0;
      return _localReady ? _local.open(port) : 0;
    }
    _remote = port;
    return 1;
  }

  void receive(Uint8List data) => _remote?.send(data);

  @override
  void close(int session) {
    if (_remote == null) {
      _local.close(session);
    } else {
      _remote = null;
    }
  }

  @override
  bool send(int session, Uint8List frame) =>
      _remote == null ? _local.send(session, frame) : vpn.sendFrame(frame);
}
