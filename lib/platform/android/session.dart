import 'package:fl_clash/plugins/service.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';

Future<void> synchronizeAndroidSession(Service android) async {
  await globalState.container.read(vpnOptionsProvider.future);
  final error = await android.syncState(
    globalState.container.read(sharedStateProvider),
  );
  if (error.isNotEmpty) throw StateError(error);
}
