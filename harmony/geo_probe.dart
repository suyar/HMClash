// Test-only entry point. All files and HTTP responses belong to this run.
// ignore_for_file: invalid_use_of_visible_for_testing_member
import 'dart:convert';
import 'dart:io';

import 'package:drift/native.dart';
import 'package:file_picker/file_picker.dart' show PlatformFile;
import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/common/dav_client.dart';
import 'package:fl_clash/common/migration.dart';
import 'package:fl_clash/database/database.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_geo.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

const _documentsEnabled = bool.fromEnvironment('HARMONY_DOCUMENT_TEST');

Future<File> _webDav(Directory home, File archive) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  final client = DAVClient(
    DAVProps(
      uri: 'http://127.0.0.1:${server.port}/dav/',
      user: 'fixture',
      fileName: 'sample backup.zip',
    ),
  );
  final methods = <String>[];
  final stored = <int>[];
  var partial = false;
  server.listen((request) async {
    final response = request.response;
    final path = request.uri.pathSegments.join('/');
    final object = 'dav${client.backupFile}';
    methods.add(request.method);
    if (request.headers.value(HttpHeaders.authorizationHeader) !=
        'Basic ${base64.encode(utf8.encode('fixture:'))}') {
      response.statusCode = HttpStatus.unauthorized;
    } else if (request.method == 'OPTIONS' && path == 'dav/') {
      response.statusCode = HttpStatus.noContent;
    } else if (request.method == 'MKCOL' && path == 'dav${client.root}/') {
      response.statusCode = HttpStatus.created;
    } else if (request.method == 'PUT' && path == object) {
      await request.forEach(stored.addAll);
      response.statusCode = HttpStatus.created;
    } else if (request.method == 'GET' && path == object && stored.isNotEmpty) {
      if (partial) {
        response.statusCode = HttpStatus.partialContent;
        response.headers.set('content-range', 'bytes 0-0/${stored.length}');
        response.add([stored.first]);
      } else {
        response.add(stored);
      }
    } else {
      response.statusCode = HttpStatus.notFound;
    }
    await response.close();
  });
  try {
    if (!await client.ping()) throw StateError('WebDAV ping');
    final local = File('${home.path}/download.zip');
    await client.upload(archive.path);
    await client.download(local.path);
    final expected = await archive.readAsBytes();
    if (!listEquals(expected, await local.readAsBytes())) {
      throw StateError('WebDAV content');
    }
    partial = true;
    try {
      await client.download(local.path);
      throw StateError('accepted partial download');
    } on DAVException catch (error) {
      if (error.statusCode != HttpStatus.partialContent) rethrow;
    }
    if (methods.join(',') != 'OPTIONS,MKCOL,PUT,GET,GET' ||
        !listEquals(expected, await local.readAsBytes())) {
      throw StateError('partial download replaced backup');
    }
    debugPrint('HMClash WebDAV test PASS');
    return local;
  } finally {
    await server.close(force: true);
  }
}

Future<PlatformFile> _documents(File archive) async {
  final name = 'HMClash-check-${uuidV4.substring(0, 8)}.zip';
  Future<Uri?> save() async {
    final input = await archive.copy('${archive.path}.export');
    final uri = await picker.saveFileWithPath(name, input.path);
    if (await input.exists()) throw StateError('export cleanup');
    return uri;
  }

  debugPrint('HMClash Document cancel-save');
  if (await save() != null) throw StateError('expected save cancellation');
  debugPrint('HMClash Document save $name');
  final saved = await save();
  if (saved == null || saved.pathSegments.last != name) {
    throw StateError('unexpected destination');
  }
  debugPrint('HMClash Document cancel-open');
  final cancelled = await picker.pickerFile();
  if (cancelled != null) {
    await cancelled.releaseImport();
    throw StateError('expected open cancellation');
  }
  debugPrint('HMClash Document open $name');
  final picked = await picker.pickerFile();
  if (picked == null) throw StateError('no document');
  try {
    if (picked.name != name ||
        !listEquals(await archive.readAsBytes(), await picked.readAsBytes())) {
      throw StateError('document content');
    }
    return picked;
  } catch (_) {
    await picked.releaseImport();
    rethrow;
  }
}

Future<void> _roundTrip(
  Directory home,
  Profile profile,
  String expected,
) async {
  final snapshot = '${home.path}/snapshot.sqlite';
  final path = '${home.path}/test.zip';
  final staging = '${home.path}/restore';
  final original = Database(
    NativeDatabase.createInBackground(File('${home.path}/source.sqlite')),
  );
  try {
    await original.profilesDao.putAll([profile.toCompanion()]);
    await original.rulesDao.putRule(
      const Rule(id: 1, content: 'example.test', order: 'a'),
      profileId: profile.id,
    );
    await original.customStatement('VACUUM INTO ?', [snapshot]);
  } finally {
    await original.close();
  }
  final config = Config(
    themeProps: const ThemeProps(),
    currentProfileId: profile.id,
    patchClashConfig: defaultClashConfig.copyWith(
      harmonyGeoSource: HarmonyGeoSource.subscription,
    ),
  );
  Future<void> pack() => backupTask((
    archivePath: path,
    configMap: {...config.toJson(), 'version': Migration.currentVersion},
    databaseSnapshotPath: snapshot,
    homeDirPath: home.path,
    entries: [BackupEntries.profile(profile.id)],
  ));
  await pack();
  final archive = await _webDav(home, File(path));
  final PlatformFile picked;
  if (_documentsEnabled) {
    picked = await _documents(archive);
  } else {
    final folder = await Directory(
      '${home.path}/import-00000000-0000-4000-8000-000000000001',
    ).create();
    final copy = await archive.copy('${folder.path}/sample.zip');
    picked = picker.harmonyImport(copy, home);
  }
  final source = File(picked.path!).parent;
  final data = await restoreTask((
    archivePath: picked.path!,
    stagingDirPath: staging,
  )).whenComplete(picked.releaseImport);
  if (await source.exists() || !await File(path).exists()) {
    throw StateError('import cleanup');
  }
  if (_documentsEnabled) debugPrint('HMClash Document test PASS');
  final restored = Config.fromJson(data.configMap!);
  final yaml = File(
    BackupEntries.resolve(staging, BackupEntries.profile(profile.id)),
  );
  if (data.profiles.single.url != profile.url ||
      data.profiles.single.subscriptionInfo?.download != 42 ||
      restored.currentProfileId != profile.id ||
      restored.patchClashConfig.harmonyGeoSource !=
          HarmonyGeoSource.subscription ||
      await yaml.readAsString() != expected ||
      data.rules.single.content != 'example.test') {
    throw StateError('archive content');
  }
  final target = Database(
    NativeDatabase.createInBackground(File('${home.path}/target.sqlite')),
  );
  try {
    await target.restore(
      data.profiles,
      data.scripts,
      data.rules,
      data.disabledRules,
      data.proxyGroups,
      isOverride: true,
    );
    if ((await target.profilesDao.query().get()).single.label !=
        profile.label) {
      throw StateError('restore');
    }
    final newer = Database(NativeDatabase(File(snapshot)));
    try {
      await newer.customStatement(
        'PRAGMA user_version = ${target.schemaVersion + 1}',
      );
    } finally {
      await newer.close();
    }
    await pack();
    try {
      await restoreTask((
        archivePath: path,
        stagingDirPath: '${home.path}/newer',
      ));
      throw StateError('accepted a newer database');
    } on BackupException catch (error) {
      if (error.failure != BackupFailure.newerVersion) rethrow;
    }
    await File(path).writeAsBytes([0x50, 0x4b, 0x03, 0x04]);
    try {
      await restoreTask((
        archivePath: path,
        stagingDirPath: '${home.path}/broken',
      ));
      throw StateError('accepted a truncated archive');
    } on BackupException catch (error) {
      if (error.failure != BackupFailure.invalid) rethrow;
    }
    if ((await target.profilesDao.query().get()).single.id != profile.id) {
      throw StateError('failed restore changed data');
    }
  } finally {
    await target.close();
  }
}

// Tiny protobuf fixtures with one domain or CIDR per category.
List<int> _fixture(bool site, String code) {
  List<int> field(int tag, List<int> bytes) => [tag, bytes.length, ...bytes];
  final record = site
      ? [8, 2, ...field(18, ascii.encode('example.test'))]
      : [
          ...field(10, [192, 0, 2, 0]),
          16,
          24,
        ];
  return [
    for (final name in ['CN', code])
      ...field(10, [...field(10, ascii.encode(name)), ...field(18, record)]),
  ];
}

Future<void> _exercise(Directory home, HttpServer server) async {
  final core = HarmonyCore();
  final requests = <String>[];
  final site = _fixture(true, 'NEW');
  final ip = _fixture(false, 'US');
  final url = 'http://127.0.0.1:${server.port}';
  final yaml = 'geox-url:\n  geosite: $url/site\nrules:\n  - MATCH,DIRECT\n';
  var downloads = 0;
  server.listen((request) async {
    if (request.uri.path == '/subscription') {
      downloads++;
      request.response.headers
        ..set('content-disposition', 'attachment; filename="local.yaml"')
        ..set('subscription-userinfo', 'download=${downloads * 21}; total=100');
      request.response.add(switch (downloads) {
        1 => utf8.encode('rules: [MATCH,DIRECT]\n'),
        2 => gzip.encode(utf8.encode(yaml)),
        _ => utf8.encode('rules: ['),
      });
      await request.response.close();
      return;
    }
    requests.add(request.uri.path);
    request.response.add(request.uri.path == '/ip' ? ip : site);
    await request.response.close();
  });
  Future<Map> call(String method, Map<String, Object> args) async {
    final reply = await core.invoke(
      jsonEncode({'id': method, 'method': method, 'arguments': args}),
    );
    final result = jsonDecode(utf8.decode(reply)) as Map;
    if (result['id'] != method) throw StateError('response ID');
    return result;
  }

  File file(String name) => File('${home.path}/$name');
  final init = await call('core.init', {'home-dir': home.path, 'version': 1});
  if (init['error'] != null) throw StateError('core init');
  await file('GEOSITE.dat').writeAsBytes(_fixture(true, 'OLD'));
  await file('GEOIP.dat').writeAsBytes(_fixture(false, 'UK'));
  Future<String?> validate(String path, String key) async {
    final reply = await call('config.validate', {'path': path});
    if (reply['error'] != null) throw StateError('validation');
    return reply['result'] as String?;
  }

  final link = '$url/subscription';
  final scanned = profileUrlFromQrCodes([
    'invalid',
    'clash://install-config?url=${Uri.encodeQueryComponent(link)}',
  ]);
  if (scanned != link) throw StateError('install-config URL');
  final subscription = Profile.normal(url: scanned!);
  final first = await subscription.update(validate: validate);
  if (first.subscriptionInfo?.download != 21 ||
      !first.label.contains('local')) {
    throw StateError('subscription headers');
  }
  final updated = await first.update(validate: validate);
  try {
    await updated.update(validate: validate);
    throw StateError('accepted invalid subscription');
  } on MessageException {
    if (downloads != 3) rethrow;
  }
  final profile = await updated.file;
  if (await profile.readAsString() != yaml ||
      requests.isNotEmpty ||
      await profile.parent.list().any((entry) => entry.path.endsWith('.tmp'))) {
    throw StateError('update rollback');
  }
  debugPrint('HMClash Subscription test PASS');
  final raw = await call('config.read', {'path': profile.path});
  final links = subscriptionGeoUrls(ProfileType.url, raw['result']['geox-url']);
  final settings = defaultClashConfig.copyWith(
    harmonyGeoSource: HarmonyGeoSource.subscription,
    geoXUrl: {GeoResource.GEOIP: '$url/ip', GeoResource.GEOSITE: '$url/unused'},
  );
  final urls = settings.resolveGeoUrls(links);
  if (links.length != 1 ||
      urls[GeoResource.GEOIP] != '$url/ip' ||
      urls[GeoResource.GEOSITE] != '$url/site') {
    throw StateError('partial URL merge');
  }
  Future<Map> apply(String code) async {
    await file('config.yaml').writeAsString(
      jsonEncode({
        'geodata-mode': true,
        'geox-url': urls.raw,
        'rules': ['GEOSITE,$code,DIRECT', 'GEOIP,US,DIRECT', 'MATCH,DIRECT'],
      }),
    );
    return call('config.setup', {});
  }

  final result = await apply('new');
  if (result['error'] != null ||
      requests.join(',') != '/site,/ip' ||
      !listEquals(await file('GEOSITE.dat').readAsBytes(), site) ||
      !listEquals(await file('GEOIP.dat').readAsBytes(), ip)) {
    throw StateError(
      'two-database recovery ${requests.length} ${result['error']}',
    );
  }
  final again = await apply('new');
  if (again['error'] != null || requests.length != 2) {
    throw StateError('repeat');
  }
  final failure = await apply('absent');
  if (failure['error']?['code'] != 'config_rejected' ||
      requests.join(',') != '/site,/ip,/site' ||
      !listEquals(await file('GEOSITE.dat').readAsBytes(), site)) {
    throw StateError('retry limit');
  }
  debugPrint('HMClash Geo recovery PASS');
  await _roundTrip(home, updated, yaml);
  debugPrint('HMClash Backup test PASS');
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  const direction = TextDirection.ltr;
  runApp(const Text('Geo test', textDirection: direction));
  var status = 'PASS';
  try {
    final home = await (await HarmonyHost.directory(
      'temp',
    )).createTemp('geo-test-');
    try {
      AppPath.supportDirectory = () async => home;
      AppPath.temporaryDirectory = () async => home;
      AppPath.cacheDirectory = () async => home;
      AppPath.downloadDirectory = () async => home;
      await appPath.rebind();
      if (await appPath.homeDirPath != home.path ||
          await appPath.tempPath != home.path) {
        throw StateError('test isolation');
      }
      globalState.packageInfo = await HarmonyHost.package();
      globalState.container = ProviderContainer();
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      try {
        await _exercise(home, server);
      } finally {
        await server.close(force: true);
        globalState.container.dispose();
      }
    } finally {
      await home.delete(recursive: true);
    }
  } catch (error) {
    status = 'FAIL ${error.runtimeType}';
  }
  const suite = _documentsEnabled ? 'WebDAV+Documents' : 'WebDAV';
  debugPrint('HMClash Geo test $status [$suite]');
  runApp(Text('Geo test $status', textDirection: direction));
}
