import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fl_clash/plugins/harmony_app_directory.dart';
import 'package:flutter_test/flutter_test.dart';

const _app = {
  'bundle': 'com.example.App',
  'zh': '测试',
  'en': 'Example',
  'category': 'work',
  'aliases': 'demo',
};

String _catalog(
  int version, {
  int schema = 1,
  List<Object> apps = const [_app],
}) {
  final bytes = utf8.encode(jsonEncode([schema, version, apps]));
  return jsonEncode({
    'schema': schema,
    'version': version,
    'sha256': sha256.convert(bytes).toString(),
    'apps': apps,
  });
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'catalog rejects invalid schema, checksum, versions and unsafe rows',
    () {
      final good = _catalog(2);
      expect(decodeHarmonyDirectory(good).apps.keys, ['com.example.App']);
      for (final invalid in [
        good.replaceFirst('Example', 'Changed'),
        good.replaceFirst('"version":2', '"version":3'),
        _catalog(2, schema: 2),
        _catalog(0),
        _catalog(1),
        _catalog(0x80000000),
        _catalog(2, apps: const []),
        _catalog(2, apps: const [_app, _app]),
        for (final fields in [
          {'category': 'all'},
          {'category': 'invalid'},
          {'bundle': 'bad bundle'},
          {'aliases': 'a\nb'},
          {'en': 'a\u202eb'},
          {'zh': ''},
          {'uid': 42},
        ])
          _catalog(
            2,
            apps: [
              {..._app, ...fields},
            ],
          ),
      ]) {
        expect(() => decodeHarmonyDirectory(invalid), throwsFormatException);
      }
    },
  );

  late Directory home;
  late String data;
  late HarmonyAppDirectory store;
  setUp(() async {
    home = await Directory.systemTemp.createTemp('app-catalog-');
    data = _catalog(2);
    store = HarmonyAppDirectory(directory: home, fetch: () async => data);
  });
  tearDown(() => home.delete(recursive: true));

  test(
    'offline startup reads highest valid slot and falls back to the asset',
    () async {
      expect((await store.load()).bundled, isTrue);
      for (var version = 2; version <= 4; version++) {
        data = _catalog(version);
        expect((await store.update()).version, version);
      }
      final slots = await home.list().cast<File>().toList();
      expect(slots, hasLength(2));
      for (final (version, fallback) in [(4, 3), (3, 1)]) {
        for (final file in slots) {
          if (await file.readAsString() == _catalog(version)) {
            await file.writeAsString('{');
          }
        }
        final fresh = HarmonyAppDirectory(directory: home);
        expect((await fresh.load()).version, fallback);
      }
      expect((await store.update()).version, 4);
    },
  );

  test(
    'no-op, failed, stale and conflicting updates preserve the last good file',
    () async {
      data = _catalog(3);
      await store.update();
      final file = await home.list().cast<File>().single;
      final modified = await file.lastModified();
      await store.update();
      for (final invalid in [
        _catalog(2),
        _catalog(
          3,
          apps: [
            {..._app, 'zh': 'changed'},
          ],
        ),
        _catalog(4).replaceFirst('demo', 'wrong'),
        '{',
        'x' * (384 * 1024 + 1),
      ]) {
        data = invalid;
        await expectLater(store.update(), throwsFormatException);
      }
      final offline = HarmonyAppDirectory(
        directory: home,
        fetch: () async => throw TimeoutException('offline'),
      );
      await expectLater(offline.update(), throwsA(isA<TimeoutException>()));
      expect((await offline.load()).version, 3);
      expect(await file.readAsString(), _catalog(3));
      expect(await file.lastModified(), modified);
      expect(await home.list().length, 1);
    },
  );

  test(
    'concurrent checks share one request and load observes the committed revision',
    () async {
      final response = Completer<String>();
      var calls = 0;
      final active = HarmonyAppDirectory(
        directory: home,
        fetch: () {
          calls++;
          return response.future;
        },
      );
      final pending = [active.update(), active.update(), active.load()];
      response.complete(_catalog(2));
      final results = await Future.wait(pending);
      expect(calls, 1);
      expect(results.map((snapshot) => snapshot.version), [2, 2, 2]);
    },
  );
}
