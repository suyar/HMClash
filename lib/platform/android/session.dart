import 'package:fl_clash/plugins/service.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';

Future<void> synchronizeAndroidSession(
  Service android,
  void Function(String) elapsed,
) async {
  try {
    await globalState.container.read(vpnOptionsProvider.future);
  } finally {
    elapsed('vpnOptions');
  }
  try {
    final error = await android.syncState(
      globalState.container.read(sharedStateProvider),
    );
    if (error.isNotEmpty) throw StateError(error);
  } finally {
    elapsed('syncState');
  }
}
