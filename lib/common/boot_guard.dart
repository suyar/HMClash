import 'dart:math';

import 'package:fl_clash/common/boot_record.dart';
import 'package:fl_clash/common/function.dart';
import 'package:fl_clash/common/preferences.dart';
import 'package:fl_clash/common/print.dart';
import 'package:fl_clash/common/system.dart';
import 'package:fl_clash/enum/enum.dart';

class BootGuard {
  final bool _supported;
  final bool _harmony;
  final _writes = SerialTaskScheduler();
  bool _vpnActive = false;
  bool _resumeVpn = false;

  final Future<BootRecord?> Function() _readRecord;
  final Future<void> Function(BootRecord record) _writeRecord;
  final Future<AppExitInfo?> Function() _readExitInfo;
  final int Function() _now;

  BootDecision _decision = const BootDecision();

  BootGuard({
    bool? supported,
    bool? harmony,
    Future<BootRecord?> Function()? readRecord,
    Future<void> Function(BootRecord record)? writeRecord,
    Future<AppExitInfo?> Function()? readExitInfo,
    int Function()? now,
  }) : _supported =
           supported ?? (system.isAndroid || (harmony ?? system.isHarmony)),
       _harmony = harmony ?? system.isHarmony,
       _readRecord = readRecord ?? preferences.getBootRecord,
       _writeRecord = writeRecord ?? preferences.saveBootRecord,
       _readExitInfo = readExitInfo ?? system.lastExitInfo,
       _now = now ?? _currentMilliseconds;

  static int _currentMilliseconds() => DateTime.now().millisecondsSinceEpoch;

  BootDecision get decision => _decision;

  bool takeVpnResume() {
    final resume = _resumeVpn;
    _resumeVpn = false;
    return resume;
  }

  Future<BootDecision> evaluate({required int? profileId}) async {
    if (!_supported) {
      return _decision;
    }
    final record = await _readRecord();
    final exitInfo = await _readExitInfo();
    final now = _now();
    final validExit =
        record != null &&
        exitInfo != null &&
        exitInfo.timestamp > record.handledExitAt &&
        exitInfo.timestamp >= record.startedAt &&
        exitInfo.timestamp <= now;
    final interrupted =
        validExit && (exitInfo.reason.isCrash || exitInfo.recoveryLaunch);
    _resumeVpn =
        _harmony &&
        validExit &&
        record.stage == BootStage.running &&
        record.vpnActive &&
        record.profileId == profileId &&
        (interrupted ||
            exitInfo.reason == AppExitReason.excessiveResourceUsage);
    final decision = _harmony && !interrupted
        ? const BootDecision()
        : resolveBootDecision(record: record, exitInfo: exitInfo);
    if (decision.isDegraded) {
      commonPrint.log(
        'Previous launch did not finish: $decision',
        logLevel: LogLevel.warning,
      );
    }
    await _writeRecord(
      BootRecord(
        stage: BootStage.starting,
        profileId: decision.recovery == BootRecovery.clearProfile
            ? null
            : profileId,
        startedAt: now,
        failureCount: decision.failureCount,
        lastFailedProfileId:
            decision.failedProfileId ?? record?.lastFailedProfileId,
        handledExitAt: max(
          record?.handledExitAt ?? 0,
          _harmony && !validExit ? 0 : exitInfo?.timestamp ?? 0,
        ),
      ),
    );
    _decision = decision;
    return decision;
  }

  Future<void> setVpnActive(bool active) async {
    if (!_supported || !_harmony || _vpnActive == active) return;
    _vpnActive = active;
    try {
      await _writes.run(() async {
        final record = await _readRecord();
        if (record?.stage != BootStage.running) return;
        await _writeRunning(record!);
      });
    } catch (_) {
      commonPrint.log(
        'VPN recovery state unavailable',
        logLevel: LogLevel.warning,
      );
    }
  }

  Future<void> markRunning() => _writes.run(() async {
    if (!_supported) {
      return;
    }
    final record = await _readRecord();
    if (record == null) {
      return;
    }
    await _writeRunning(record);
  });

  Future<void> _writeRunning(BootRecord record) async {
    await _writeRecord(
      BootRecord(
        stage: BootStage.running,
        vpnActive: _vpnActive,
        profileId: record.profileId,
        startedAt: record.startedAt,
        failureCount: _decision.isDegraded ? record.failureCount : 0,
        lastFailedProfileId: record.lastFailedProfileId,
        handledExitAt: record.handledExitAt,
      ),
    );
  }

  Future<void> markClosed() => _writes.run(() async {
    if (!_supported) {
      return;
    }
    final record = await _readRecord();
    if (record == null) {
      return;
    }
    await _writeRecord(
      BootRecord(
        profileId: record.profileId,
        startedAt: record.startedAt,
        lastFailedProfileId: record.lastFailedProfileId,
        handledExitAt: record.handledExitAt,
      ),
    );
  });
}

final bootGuard = BootGuard();
