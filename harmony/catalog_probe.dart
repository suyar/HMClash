import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_app_directory.dart';
import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

Future<void> exercise(Directory home) async {
  final apps = jsonDecode(
    await rootBundle.loadString('assets/data/harmony_apps.json'),
  );
  String revision(int version) => jsonEncode({
    'schema': 1,
    'version': version,
    'apps': apps,
    'sha256': sha256
        .convert(utf8.encode(jsonEncode([1, version, apps])))
        .toString(),
  });
  var data = revision(2);
  final store = HarmonyAppDirectory(directory: home, fetch: () async => data);
  Future<void> check(int version) async {
    final fresh = await HarmonyAppDirectory(directory: home).load();
    if (fresh.version != version || fresh.apps.isEmpty) {
      throw StateError('read');
    }
  }

  await check(1);
  await store.update();
  await store.update();
  await check(2);
  data = revision(3);
  await store.update();
  await check(3);
  for (final bad in [
    revision(2),
    revision(4).replaceFirst('"version":4', '"version":5'),
    '{',
  ]) {
    data = bad;
    try {
      await store.update();
      throw StateError('invalid update accepted');
    } on FormatException {
      await check(3);
    }
  }
  final files = await home
      .list()
      .where((entity) => entity is File)
      .cast<File>()
      .toList();
  if (files.length != 2) throw StateError('slot count');
  for (final version in [3, 2]) {
    for (final file in files) {
      if (await file.readAsString() == revision(version)) {
        await file.writeAsString('{', flush: true);
      }
    }
    await check(version - 1);
  }
}

Future<void> checkLocalSync(Directory home) async {
  final now = harmonyCatalogTime;
  final file = File('${home.path}/local.json');
  final catalog = HarmonyCatalog(file: file);
  const first = 'com.example.one';
  const second = 'com.example.two';
  Future<HarmonySyncResult> send(String mode, String rows) {
    final text = 'HMClash-sync-v2\tfixture\t$now\t$mode\n$rows\n';
    return catalog.sync(
      parseHarmonySync((base64Encode(utf8.encode(text)), 'fixture', now)),
    );
  }

  try {
    await catalog.replace({
      first: HarmonyApp(first, 'Old', 42, checkedAt: now - harmonyUidLifetime),
    });
    final expired = await send('merge', '43\t$second\tSecond\t1000');
    if (expired.invalid != 1 || expired.added != 1) throw StateError('expired');
    final conflict = await send('merge', '43\t$first\tNew\t2000');
    if (conflict.invalid != 2 || conflict.changed != 1) {
      throw StateError('shared');
    }
    final removed = await send('remove', second);
    if (removed.removed != 1 || removed.invalid != 1) throw StateError('reuse');
    final valid = await send('merge', '44\t$first\tNew\t3000');
    if (valid.invalid != 0 || valid.changed != 1) throw StateError('recheck');
    await send('remove', first);
    if (await file.exists()) throw StateError('remove');
  } finally {
    catalog.dispose();
  }
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const Text('Catalog test', textDirection: TextDirection.ltr));
  var result = 'PASS';
  try {
    final home = await (await HarmonyHost.directory(
      'temp',
    )).createTemp('catalog-test-');
    try {
      await exercise(home);
      await checkLocalSync(home);
    } finally {
      await home.delete(recursive: true);
    }
    if (await home.exists()) throw StateError('cleanup');
  } catch (error) {
    result = 'FAIL ${error.runtimeType}';
  }
  debugPrint('HMClash Catalog test $result');
  runApp(Text('Catalog test $result', textDirection: TextDirection.ltr));
}
