import 'package:fl_clash/models/models.dart';
import 'package:flutter/foundation.dart';

enum HarmonyLink { local, recovering, attached }

class HarmonyServiceState extends ChangeNotifier {
  HarmonyLink _link = HarmonyLink.local;
  HarmonyLink get link => _link;
  int? _host;
  int? get host => _host;
  int _revision = -1;
  bool get versioned => _revision >= 0;
  int _operation = 0;
  bool get changing => _operation != 0;
  DateTime? _startedAt;
  DateTime? get startedAt => _startedAt;
  VpnOptions? _options;
  VpnOptions? get options => _options ?? _proxyOptions;
  VpnOptions? _proxyOptions;
  DateTime? _proxyStarted;
  DateTime? get runningSince => _startedAt ?? _proxyStarted;

  void proxy(VpnOptions? options) {
    if (options != null && options.enable) {
      throw ArgumentError('Expected ordinary proxy options');
    }
    _proxyOptions = options?.effective;
    _proxyStarted = options == null ? null : _proxyStarted ?? DateTime.now();
    notifyListeners();
  }

  String? _failure;
  String? get failure => _failure;

  int _intent = 0;
  int get intent => _intent;
  bool _wanted = false;
  bool get wanted => _wanted;
  bool _paused = false;
  bool get paused => _paused;
  bool _dispatching = false;
  bool get settled =>
      !_dispatching && !changing && link != HarmonyLink.recovering;

  void select(bool running, {bool suspended = false}) {
    _update(running, suspended, false);
  }

  int request(bool running, {bool suspended = false}) =>
      _update(running, suspended, true);

  int _update(bool running, bool suspended, bool dispatching) {
    _wanted = running;
    _paused = running && suspended;
    _dispatching = dispatching;
    final ticket = ++_intent;
    notifyListeners();
    return ticket;
  }

  void finish(int ticket, {required bool running}) {
    if (ticket != _intent) return;
    _dispatching = false;
    _wanted = running;
    if (!running) _paused = false;
    notifyListeners();
  }

  void disconnected({required bool recovering}) {
    _link = recovering ? HarmonyLink.recovering : HarmonyLink.local;
    if (!recovering) {
      _proxyOptions = null;
      _proxyStarted = null;
      _host = null;
      _revision = -1;
      _operation = 0;
      _startedAt = null;
      _options = null;
      _failure = null;
    }
    notifyListeners();
  }

  bool observe(Object? value, {bool handshake = false}) {
    final map = value is Map ? value : null;
    final host = map?['host'] ?? (handshake ? null : _host);
    final stamp = map == null ? (value == true ? 0 : value) : map['tunnel'];
    final revision = map?['revision'] ?? -1;
    final operation = map?['operation'] ?? 0;
    if ((handshake && map != null && host == null) ||
        (host != null && (host is! int || host <= 0)) ||
        stamp is! int ||
        stamp < 0 ||
        stamp > DateTime.now().millisecondsSinceEpoch ||
        revision is! int ||
        revision < -1 ||
        operation is! int ||
        operation < 0) {
      throw const FormatException('Invalid VPN snapshot');
    }
    if (!handshake && host != _host) return false;
    if (host == _host && revision < _revision) return false;
    final raw = map?['options'];
    final options = raw is Map<String, dynamic>
        ? VpnOptions.fromJson(raw)
        : null;
    if (revision >= 0 && ((stamp != 0) != (options != null))) {
      throw const FormatException('Inconsistent VPN snapshot');
    }
    final failure = map?['failure'] as String?;
    if (_link == HarmonyLink.attached &&
        _host == host &&
        _revision == revision &&
        _operation == operation &&
        _failure == failure &&
        _options == options &&
        (_startedAt?.millisecondsSinceEpoch ?? 0) == stamp) {
      return true;
    }
    if (stamp != 0 || (_host != null && _host != host)) {
      _proxyOptions = null;
      _proxyStarted = null;
    }
    _host = host as int?;
    _revision = revision;
    _operation = operation;
    _failure = failure;
    _options = options;
    _startedAt = stamp == 0 ? null : DateTime.fromMillisecondsSinceEpoch(stamp);
    _link = HarmonyLink.attached;
    notifyListeners();
    return true;
  }
}
