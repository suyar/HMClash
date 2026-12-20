import 'package:fl_clash/core/api/frame_channel.dart';

abstract interface class MobileService {
  SessionFrameChannel get frames;
  Future<String> init();
  Future<void> setUsageRecording(bool on);
  Future<void> collectUsage();
  Future<List<String>> listUsage();
  Future<String> readUsage(String file);
  Future<void> dropUsage(String file);
  Future<void> clearUsage();
}
