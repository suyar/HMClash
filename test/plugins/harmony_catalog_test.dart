import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const header = '$harmonyCatalogHeader\tlocal\n';
  const app = '42\tcom.example.one\tExample';
  test('sync accepts only fresh device-bound batches with complete rows', () {
    final now = harmonyCatalogTime;
    HarmonySyncBatch parse(
      String line, {
      String owner = 'local',
      int age = 0,
      String mode = 'merge',
    }) {
      final raw = 'HMClash-sync-v2\t$owner\t${now - age}\t$mode\n$line\n';
      return parseHarmonySync((base64Encode(utf8.encode(raw)), 'local', now));
    }

    const row = '$app\t123';
    final batch = parse(row);
    expect(batch.apps.values.single.installedAt, 123);
    expect(batch.apps.values.single.checkedAt, now);
    expect(() => parse(row, owner: 'other'), throwsFormatException);
    expect(() => parse(row, age: 180), throwsFormatException);
    expect(() => parse(row, age: -1), throwsFormatException);
    expect(() => parse(row, mode: 'full'), throwsFormatException);
    expect(() => parse(row, mode: 'unknown'), throwsFormatException);
    expect(() => parse(row, mode: 'remove'), throwsFormatException);
    expect(() => parse('$row\n$row'), throwsFormatException);
    expect(() => parse(app), throwsFormatException);
    expect(() => parse('$app\t0'), throwsFormatException);
    expect(parse('com.example.one', mode: 'remove').removed, {
      'com.example.one',
    });
  });

  test(
    'incremental updates retain untargeted rows and invalidate reused UIDs',
    () async {
      final temp = await Directory.systemTemp.createTemp('sync-');
      addTearDown(() => temp.delete(recursive: true));
      final path = File('${temp.path}/apps.json');
      final catalog = HarmonyCatalog(file: path);
      addTearDown(catalog.dispose);
      final now = harmonyCatalogTime;
      const a = 'com.example.one';
      const b = 'com.example.two';
      final icon = Uint8List.fromList([1]);
      HarmonyApp row(String name, int uid, int stamp) =>
          HarmonyApp(name, name, uid, checkedAt: now, installedAt: stamp);
      Future<HarmonySyncResult> put(HarmonyApp app) => catalog.sync(
        HarmonySyncBatch(HarmonySyncMode.merge, {app.bundle: app}, const {}),
      );
      final first = row(a, 42, 1);
      await catalog.replace({a: first.withIcon(icon)});
      final initial = catalog.value;
      final results = await Future.wait([put(first), put(row(b, 43, 1))]);
      expect(results.first.changed, 0);
      expect(results.last.added, 1);
      expect(catalog.value[a]!.icon, icon);
      await expectLater(
        catalog.replace({}, expected: initial),
        throwsStateError,
      );
      expect((await put(row(a, 42, 2))).changed, 1);
      expect(catalog.value[a]!.icon, isNull);
      expect((await put(row(a, 43, 3))).invalid, 2);
      final removed = await catalog.sync(
        const HarmonySyncBatch(HarmonySyncMode.remove, {}, {b}),
      );
      expect(removed.removed, 1);
      expect(removed.invalid, 1);
      expect(catalog.value[a]!.current(now), isFalse);
      expect((await put(row(a, 43, 3))).invalid, 0);
      final reopened = HarmonyCatalog(file: path);
      addTearDown(reopened.dispose);
      await reopened.load();
      expect(reopened.value[a]!.checkedAt, now);
      expect(reopened.value[a]!.current(now + harmonyUidLifetime), isFalse);
      expect(reopened.value[a]!.current(now - 1), isFalse);
      expect(reopened.value[a]!.installedAt, 3);
      const self = 'com.follow.hmclash';
      final snapshot = await catalog.sync(
        HarmonySyncBatch(HarmonySyncMode.full, {
          self: row(self, 45, 1),
        }, const {}),
      );
      expect(snapshot.removed, 1);
      expect(catalog.value.keys, [self]);
    },
  );

  test('system picker keeps only safe names and never supplies a UID', () {
    expect(
      harmonyAppNames({
        'com.example.browser': ' Browser ',
        'com.example.bad': 'Line\nbreak',
        'com.example.none': null,
        'https://invalid.example': 'Invalid',
        'not a bundle': 'Other',
      }),
      {
        'com.example.browser': 'Browser',
        'com.example.bad': 'com.example.bad',
        'com.example.none': 'com.example.none',
      },
    );
  });

  test(
    'saved picker labels follow both lists independently of the HDC catalog',
    () async {
      final dir = await Directory.systemTemp.createTemp('hm-labels-');
      addTearDown(() => dir.delete(recursive: true));
      final file = File('${dir.path}/labels.json');
      final labels = HarmonyAppLabels(file: file);
      const a = 'com.example.a';
      const b = 'com.example.b';
      await Future.wait([
        labels.save({a}, {a: 'Alpha', b: 'Discard'}),
        labels.save({a, b}, {b: 'Beta'}),
      ]);
      expect(await HarmonyAppLabels(file: file).load(), {
        a: 'Alpha',
        b: 'Beta',
      });
      await labels.save({b}, {});
      expect(await labels.load(), {b: 'Beta'});
      await labels.save({}, {});
      expect(await file.exists(), isFalse);
      await file.writeAsString('{');
      expect(await labels.load(), isEmpty);
    },
  );

  test(
    'catalog is bound to the local installation and rejects malformed rows',
    () {
      final entries = parseHarmonyCatalog('$header$app\n', 'local');
      expect(entries['com.example.one']?.label, 'Example');
      expect(entries['com.example.one']?.uid, 42);
      expect(
        () => parseHarmonyCatalog('$header$app', 'other'),
        throwsFormatException,
      );
      for (final line in [
        '',
        '0\tcom.test.zero\tZero',
        '-1\tcom.test.negative\tNegative',
        '42\t../../file\tPath',
        '42\tcom.test.url\thidden\u202e',
        '42\tcom.test.url\t',
        '$app\n$app',
      ]) {
        expect(
          () => parseHarmonyCatalog('$header$line', 'local'),
          throwsFormatException,
        );
      }
    },
  );

  test(
    'private directory persists across reopen and is removed on clear',
    () async {
      final temp = await Directory.systemTemp.createTemp('catalog-test');
      addTearDown(() => temp.delete(recursive: true));
      final path = File('${temp.path}/catalog.json');
      final first = HarmonyCatalog(file: path);
      final second = HarmonyCatalog(file: path);
      addTearDown(first.dispose);
      addTearDown(second.dispose);
      await first.replace(parseHarmonyCatalog('$header$app', 'local'));
      await second.load();
      expect(second.value['com.example.one']?.uid, 42);
      await second.replace(const {});
      expect(second.value, isEmpty);
      expect(await path.exists(), isFalse);
    },
  );

  test('refresh preserves icons only for the same bundle and UID', () {
    final catalog = HarmonyCatalog();
    addTearDown(catalog.dispose);
    const name = 'com.example.one';
    final icon = Uint8List.fromList([1, 2]);
    catalog.value = {name: HarmonyApp(name, 'Old', 42, icon: icon)};
    final same = catalog.withSavedIcons(
      parseHarmonyCatalog('$header$app', 'local'),
    );
    expect(same[name]?.icon, icon);
    expect(same[name]?.label, 'Example');
    final replaced = catalog.withSavedIcons({
      name: const HarmonyApp(name, 'New', 43),
    });
    expect(replaced[name]?.icon, isNull);
    expect(catalog.withSavedIcons({}), isEmpty);
  });

  test('thumbnail keeps image data and discards original metadata', () async {
    final bytes = await File('assets/images/icon.png').readAsBytes();
    final result = await harmonyThumbnail(bytes);
    expect(ascii.decode(result.sublist(1, 4)), 'PNG');
    expect(result.buffer.asByteData().getUint32(16), 120);
    expect(result.buffer.asByteData().getUint32(20), 120);
  });
}
