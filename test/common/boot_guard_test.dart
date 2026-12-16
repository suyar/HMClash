import 'package:fl_clash/common/boot_guard.dart';
import 'package:fl_clash/common/boot_record.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:flutter_test/flutter_test.dart';

class _RecordStore {
  BootRecord? record;
  var writes = 0;

  Future<BootRecord?> read() async => record;

  Future<void> write(BootRecord value) async {
    record = value;
    writes++;
  }
}

BootGuard _guard(
  _RecordStore store, {
  bool supported = true,
  bool harmony = false,
  AppExitInfo? exitInfo,
  int now = 5000,
}) {
  return BootGuard(
    supported: supported,
    harmony: harmony,
    readRecord: store.read,
    writeRecord: store.write,
    readExitInfo: () async => exitInfo,
    now: () => now,
  );
}

void main() {
  group('HarmonyOS recovery', () {
    const crash = AppExitInfo(
      reason: AppExitReason.crashNative,
      timestamp: 3000,
    );
    const vpn = BootRecord(
      stage: BootStage.running,
      profileId: 7,
      startedAt: 1000,
      vpnActive: true,
    );

    test('maps OS faults, requests and update exits independently', () {
      const now = 1800000000123;
      expect(harmonyExitInfo([3, now])?.reason, AppExitReason.crashNative);
      expect(harmonyExitInfo([4, now])?.reason, AppExitReason.crash);
      expect(harmonyExitInfo([5, now])?.reason, AppExitReason.anr);
      expect(harmonyExitInfo([8, now])?.reason, AppExitReason.packageUpdated);
      expect(harmonyExitInfo([9, now])?.reason, AppExitReason.userRequested);
      expect(harmonyExitInfo([3, now * 1000])?.timestamp, now);
      expect(harmonyExitInfo([4, now.toString()])?.timestamp, now);
      expect(harmonyExitInfo([2, now.toString(), true])?.recovered, isTrue);
      expect(harmonyExitInfo([3, 0]), isNull);
      expect(harmonyExitInfo(null), isNull);
    });

    test('only a recovery launch may resume after an ordinary exit', () async {
      for (final recovered in [false, true]) {
        final store = _RecordStore()..record = vpn;
        final guard = _guard(
          store,
          harmony: true,
          exitInfo: AppExitInfo(
            reason: AppExitReason.exitSelf,
            timestamp: 2000,
            recovered: recovered,
          ),
        );
        await guard.evaluate(profileId: 7);
        expect(guard.takeVpnResume(), recovered);
      }
    });

    test('an OS recovery during startup skips the failed setup', () async {
      final store = _RecordStore()
        ..record = const BootRecord(
          stage: BootStage.starting,
          profileId: 7,
          startedAt: 1000,
        );
      final guard = _guard(
        store,
        harmony: true,
        exitInfo: const AppExitInfo(
          reason: AppExitReason.exitSelf,
          recovered: true,
          timestamp: 2000,
        ),
      );
      final decision = await guard.evaluate(profileId: 7);
      expect(decision.recovery, BootRecovery.skipAutoSetup);
      expect(guard.takeVpnResume(), isFalse);
    });

    test('resource recovery requires a VPN active at exit', () async {
      for (final active in [true, false]) {
        final store = _RecordStore();
        final first = _guard(store, harmony: true, now: 1000);
        await first.evaluate(profileId: 7);
        await first.markRunning();
        await first.setVpnActive(true);
        if (!active) await first.setVpnActive(false);
        final next = _guard(
          store,
          harmony: true,
          exitInfo: const AppExitInfo(
            reason: AppExitReason.excessiveResourceUsage,
            timestamp: 3000,
          ),
        );
        await next.evaluate(profileId: 7);
        expect(next.takeVpnResume(), active);
      }
    });

    test(
      'only the latest VPN state survives a concurrent boot finish',
      () async {
        final store = _RecordStore();
        final guard = _guard(store, harmony: true);
        await guard.evaluate(profileId: 7);
        await Future.wait([
          guard.setVpnActive(true),
          guard.markRunning(),
          guard.setVpnActive(false),
        ]);
        expect(store.record?.stage, BootStage.running);
        expect(store.record?.vpnActive, isFalse);
      },
    );

    test('recovers a running VPN once without counting a boot crash', () async {
      final store = _RecordStore()..record = BootRecord.fromJson(vpn.toJson());
      final guard = _guard(store, harmony: true, exitInfo: crash);
      expect((await guard.evaluate(profileId: 7)).isDegraded, isFalse);
      expect(guard.takeVpnResume(), isTrue);
      expect(guard.takeVpnResume(), isFalse);
      expect(store.record!.vpnActive, isFalse);
      await guard.setVpnActive(true);
      await guard.markRunning();
      expect(store.record!.vpnActive, isTrue);
      await guard.setVpnActive(false);
      expect(store.record!.vpnActive, isFalse);
      await guard.markClosed();
      expect(store.record!.stage, isNull);
    });

    test('never recovers a changed profile, user stop or stale exit', () async {
      for (final info in <AppExitInfo?>[
        null,
        const AppExitInfo(reason: AppExitReason.userRequested, timestamp: 2000),
        const AppExitInfo(
          reason: AppExitReason.packageUpdated,
          timestamp: 2000,
        ),
        const AppExitInfo(reason: AppExitReason.crash, timestamp: 900),
        const AppExitInfo(reason: AppExitReason.crash, timestamp: 6000),
        crash,
      ]) {
        final store = _RecordStore()..record = vpn;
        final guard = _guard(store, harmony: true, exitInfo: info);
        await guard.evaluate(profileId: info == crash ? 8 : 7);
        expect(guard.takeVpnResume(), isFalse);
      }
    });

    test('only confirmed interrupted launches count toward recovery', () async {
      for (final info in <AppExitInfo?>[null, crash]) {
        final store = _RecordStore()
          ..record = const BootRecord(
            stage: BootStage.starting,
            profileId: 7,
            startedAt: 1000,
            failureCount: 1,
          );
        final guard = _guard(store, harmony: true, exitInfo: info);
        final decision = await guard.evaluate(profileId: 7);
        expect(
          decision.recovery,
          info == null ? BootRecovery.none : BootRecovery.clearProfile,
        );
        expect(guard.takeVpnResume(), isFalse);
      }
    });
  });

  test(
    'a first launch records a starting stage and recovers nothing',
    () async {
      final store = _RecordStore();
      final guard = _guard(store);

      final decision = await guard.evaluate(profileId: 7);

      expect(decision.recovery, BootRecovery.none);
      expect(store.record?.stage, BootStage.starting);
      expect(store.record?.profileId, 7);
      expect(store.record?.startedAt, 5000);
      expect(store.record?.failureCount, 0);
    },
  );

  test('an interrupted launch is carried into the next boot record', () async {
    final store = _RecordStore()
      ..record = const BootRecord(
        stage: BootStage.starting,
        profileId: 7,
        startedAt: 1000,
      );
    final guard = _guard(store);

    final decision = await guard.evaluate(profileId: 7);

    expect(decision.recovery, BootRecovery.skipAutoSetup);
    expect(store.record?.failureCount, 1);
    expect(store.record?.profileId, 7);
    expect(store.record?.lastFailedProfileId, 7);
  });

  test('clearing the profile also drops it from the new boot record', () async {
    final store = _RecordStore()
      ..record = const BootRecord(
        stage: BootStage.starting,
        profileId: 7,
        startedAt: 1000,
        failureCount: 1,
      );
    final guard = _guard(store);

    final decision = await guard.evaluate(profileId: 7);

    expect(decision.recovery, BootRecovery.clearProfile);
    expect(store.record?.profileId, isNull);
    expect(store.record?.lastFailedProfileId, 7);
    expect(store.record?.failureCount, 2);
  });

  test('a consumed exit timestamp is remembered across launches', () async {
    final store = _RecordStore();
    final guard = _guard(
      store,
      exitInfo: const AppExitInfo(
        reason: AppExitReason.userRequested,
        timestamp: 4000,
      ),
    );

    await guard.evaluate(profileId: 7);

    expect(store.record?.handledExitAt, 4000);

    final next = _guard(
      store,
      exitInfo: const AppExitInfo(
        reason: AppExitReason.userRequested,
        timestamp: 4000,
      ),
      now: 6000,
    );
    final decision = await next.evaluate(profileId: 7);

    expect(decision.recovery, BootRecovery.skipAutoSetup);
    expect(store.record?.handledExitAt, 4000);
  });

  test('a completed launch resets the failure count', () async {
    final store = _RecordStore();
    final guard = _guard(store);
    await guard.evaluate(profileId: 7);

    await guard.markRunning();

    expect(store.record?.stage, BootStage.running);
    expect(store.record?.failureCount, 0);
  });

  test('a degraded launch keeps its failure count until a clean run', () async {
    final store = _RecordStore()
      ..record = const BootRecord(
        stage: BootStage.starting,
        profileId: 7,
        startedAt: 1000,
      );
    final guard = _guard(store);
    await guard.evaluate(profileId: 7);

    await guard.markRunning();

    expect(store.record?.stage, BootStage.running);
    expect(store.record?.failureCount, 1);
  });

  test('a clean exit closes the record and clears the failure count', () async {
    final store = _RecordStore()
      ..record = const BootRecord(
        stage: BootStage.starting,
        profileId: 7,
        startedAt: 1000,
        failureCount: 1,
        lastFailedProfileId: 7,
        handledExitAt: 900,
      );
    final guard = _guard(store);

    await guard.markClosed();

    expect(store.record?.stage, isNull);
    expect(store.record?.failureCount, 0);
    expect(store.record?.lastFailedProfileId, 7);
    expect(store.record?.handledExitAt, 900);
  });

  test('markRunning and markClosed do nothing without a record', () async {
    final store = _RecordStore();
    final guard = _guard(store);

    await guard.markRunning();
    await guard.markClosed();

    expect(store.writes, 0);
    expect(store.record, isNull);
  });

  test('an unsupported platform never reads, writes or recovers', () async {
    final store = _RecordStore()
      ..record = const BootRecord(
        stage: BootStage.starting,
        profileId: 7,
        startedAt: 1000,
        failureCount: 1,
      );
    final guard = _guard(store, supported: false);

    final decision = await guard.evaluate(profileId: 7);
    await guard.markRunning();
    await guard.markClosed();

    expect(decision.recovery, BootRecovery.none);
    expect(guard.decision.recovery, BootRecovery.none);
    expect(store.writes, 0);
    expect(store.record?.stage, BootStage.starting);
  });
}
