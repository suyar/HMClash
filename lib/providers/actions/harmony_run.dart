part of '../action.dart';

final class _HarmonyRun extends _ListenerRun {
  _HarmonyRun(super.setup, super.ref, this.host);
  final HarmonyService host;

  @override
  bool get claimsStops => true;

  @override
  (int?, Future<int?>) restore(bool autoRun) => (null, _restore(autoRun));

  Future<int?> _restore(bool autoRun) async {
    final since = host.tunnelStarted;
    if (since != null) return since.millisecondsSinceEpoch;
    if (bootGuard.takeVpnResume() && _ref.read(vpnSettingProvider).enable) {
      return 0;
    }
    return _setup.restoreService(autoRun);
  }

  Future<void> _startVpn(
    VpnOptions options,
    SetupParams Function() readSetup,
    bool Function() wanted,
  ) async {
    final core = _setup._core;
    if (!host.harmonyHosted) {
      await core.api.stopEngine();
      if (!wanted()) return;
      await host.hostHarmony();
      final current = readSetup();
      final setup = host.appliedSetup ?? current;
      await core.setupConfig(
        params: setup.copyWith(
          selectedMap: current.selectedMap,
          options: current.options,
          host: current.host,
        ),
      );
    }
    if (!wanted()) return;
    await core.api.startEngine();
    try {
      if (!wanted()) {
        await core.api.stopEngine();
        return;
      }
      await host.startHarmony(options);
    } catch (_) {
      await core.api.stopEngine();
      rethrow;
    }
  }

  Future<void> _listen(bool on, bool Function() wanted) async {
    if (!on) {
      if (host.tunnelActive) await host.stopHarmony();
      await bootGuard.setVpnActive(false);
      await _setup._core.api.stopEngine();
      host.harmonyState.proxy(null);
      return;
    }
    final options = await _ref.read(vpnOptionsProvider.future);
    if (!wanted()) return;
    if (options.enable) {
      if (!host.tunnelActive) {
        await _startVpn(options, () => _ref.read(setupParamsProvider), wanted);
      }
      if (!host.tunnelActive) return;
      await bootGuard.setVpnActive(true);
      await _setup._core.api.engineStatus();
      if (const bool.fromEnvironment('HARMONY_TRAFFIC_TEST')) {
        unawaited(HarmonyHost.verifyTraffic(options.port));
      }
      return;
    }
    if (host.tunnelActive) await host.stopHarmony();
    await bootGuard.setVpnActive(false);
    if (!wanted()) return;
    await _setup._core.api.startEngine();
    host.harmonyState.proxy(options);
    if (HarmonyHost.loopbackTest) {
      await HarmonyHost.checkListener(options.port);
    }
  }

  @override
  DateTime get startTime => host.harmonyState.runningSince ?? clock.now();

  @override
  void claim(_RunRequest run) {
    final state = host.harmonyState;
    final suspended = _ref.read(suspendProvider);
    state.select(run.running, suspended: suspended);
  }

  @override
  Future<bool> deliverListener(
    _RunRequest run,
    bool listen,
    bool Function() wanted,
  ) async {
    final state = host.harmonyState;
    final token = state.request(run.running, suspended: run.running && !listen);
    var success = false;
    try {
      await host.awaitHarmony();
      if (!wanted() || state.intent != token) return false;
      await _listen(listen, wanted);
      success = true;
      return wanted() && state.intent == token;
    } finally {
      state.finish(token, running: success ? run.running : host.tunnelActive);
    }
  }

  @override
  Future<void> restart(_RunRequest run, VpnRestartTarget target) =>
      _setup._listenerScheduler.run(() async {
        final state = host.harmonyState;
        bool wanted() =>
            _setup._isCurrent(run) &&
            run.running &&
            !_ref.read(suspendProvider) &&
            _ref.read(vpnOptionsProvider).value == target.options;
        bool current() =>
            wanted() &&
            host.frames.generation == target.id.generation &&
            state.settled &&
            _setup._preparing == null;
        if (!current()) return;
        await host.refreshHarmony();
        if (!current() ||
            state.runningSince?.millisecondsSinceEpoch != target.id.serial) {
          return;
        }
        final token = state.request(true);
        try {
          await _listen(false, wanted);
          if (!wanted() ||
              state.intent != token ||
              host.frames.generation != target.id.generation) {
            return;
          }
          await _listen(true, wanted);
          if (wanted()) _setup._confirm(startTime);
        } finally {
          if (_setup._isCurrent(run) &&
              state.runningSince == null &&
              !_ref.read(suspendProvider)) {
            _setup._confirm(null);
            _setup._showConfirmed();
          }
          state.finish(token, running: _ref.read(isStartProvider));
        }
      });
}
