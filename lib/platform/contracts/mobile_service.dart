import 'package:fl_clash/core/api/frame_channel.dart';

abstract interface class MobileService implements UsageService {
  SessionFrameChannel get frames;
  Future<String> init();
}

abstract interface class UsageService {
  Future<void> setUsageRecording(bool on);
  Future<void> collectUsage();
  Future<List<String>> listUsage();
  Future<String> readUsage(String file);
  Future<void> dropUsage(String file);
  Future<void> clearUsage();
}

typedef ServiceClaim = (int revision, Future<bool> taken);

typedef ServiceRunId = ({int generation, int serial});

enum MobileSessionChange { handoff }

abstract interface class ProfileSession<T> {
  bool get initialized;
  set appliedSetup(T value);
}
