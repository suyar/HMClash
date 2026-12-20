import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:fl_clash/providers/usage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Harmony usage labels follow the local catalog without Android',
    () async {
      final previous = harmonyCatalog.value;
      addTearDown(() => harmonyCatalog.value = previous);
      final container = ProviderContainer.test();
      final sub = container.listen(harmonyUsageLabelsProvider, (_, _) {});
      addTearDown(sub.close);
      const id = 'com.example.mail';
      harmonyCatalog.value = const {id: HarmonyApp(id, ' Mail ', 42)};
      final labels = await container.read(harmonyUsageLabelsProvider.future);
      expect(labels[id], 'Mail');
      expect(labels[HarmonyHost.bundle], HarmonyHost.appName);
      harmonyCatalog.value = const {};
      expect(
        await container.read(harmonyUsageLabelsProvider.future),
        isNot(contains(id)),
      );
    },
  );

  test('a label is shown trimmed', () {
    expect(usableLabel('Mail'), 'Mail');
    expect(usableLabel('  Mail  '), 'Mail');
  });

  test('a label with nothing to show is no label, so the package name '
      'stands', () {
    expect(usableLabel(''), isNull);
    expect(usableLabel(' \u3000\n'), isNull);
    expect(usableLabel(null), isNull);
  });
}
