import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fl_clash/common/file.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_common_apps.dart';
import 'package:fl_clash/plugins/harmony_release.dart';
import 'package:flutter/foundation.dart';

const _maxBytes = 384 * 1024;
const _bundledVersion = 1;

class HarmonyDirectorySnapshot {
  const HarmonyDirectorySnapshot(this.version, this.apps, this.digest);

  final int version;
  final Map<String, HarmonyCommonApp> apps;
  final String digest;
  bool get bundled => version == _bundledVersion;

  static Future<HarmonyDirectorySnapshot> builtin() async =>
      HarmonyDirectorySnapshot(
        _bundledVersion,
        await HarmonyCommonApp.load(),
        '',
      );
}

HarmonyDirectorySnapshot decodeHarmonyDirectory(String text) {
  final doc = jsonDecode(text);
  if (doc
      case {
        'schema': final int schema,
        'version': final int version,
        'sha256': final String digest,
        'apps': final List rows,
      }
      when doc.length == 4 &&
          schema == 1 &&
          version > _bundledVersion &&
          version <= 0x7fffffff &&
          rows.length <= 1000) {
    final apps = HarmonyCommonApp.parse(rows);
    final bytes = utf8.encode(jsonEncode([schema, version, rows]));
    if (sha256.convert(bytes).toString() == digest) {
      return HarmonyDirectorySnapshot(version, apps, digest);
    }
  }
  throw const FormatException('Invalid app catalog');
}

Future<String> _download(Uri uri) async {
  final client = HttpClient()
    ..badCertificateCallback = null
    ..connectionTimeout = const Duration(seconds: 6);
  Future<String> read() async {
    final request = await client.getUrl(uri);
    request.followRedirects = false;
    request.headers.set(
      HttpHeaders.acceptHeader,
      'application/vnd.github.raw+json',
    );
    final response = await request.close();
    if (response.statusCode != 200 || response.contentLength > _maxBytes) {
      throw const HttpException('Cannot fetch app catalog');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response) {
      if (bytes.length + chunk.length > _maxBytes) {
        throw const FormatException();
      }
      bytes.add(chunk);
    }
    return utf8.decode(bytes.takeBytes());
  }

  try {
    return await read().timeout(const Duration(seconds: 12));
  } finally {
    client.close(force: true);
  }
}

Future<String> downloadHarmonyDirectory() async {
  try {
    return await _download(
      Uri.https(
        'raw.githubusercontent.com',
        '/$harmonyRepository/app-catalog/catalog.json',
      ),
    );
  } on Exception catch (error) {
    if (error is! IOException && error is! TimeoutException) rethrow;
  }
  return _download(
    Uri.https(
      'api.github.com',
      '/repos/$harmonyRepository/contents/catalog.json',
      {'ref': 'app-catalog'},
    ),
  );
}

class HarmonyAppDirectory {
  HarmonyAppDirectory({this.directory, this.fetch = downloadHarmonyDirectory});

  final Directory? directory;
  final Future<String> Function() fetch;
  Future<HarmonyDirectorySnapshot>? _pending;

  Future<Directory> _home() async =>
      directory ?? await HarmonyHost.directory('files');

  File _slot(Directory home, int index) =>
      File('${home.path}/hm-common-apps-$index.json');

  Future<({HarmonyDirectorySnapshot snapshot, int next})> _local() async {
    var active = await HarmonyDirectorySnapshot.builtin();
    var next = 0;
    final Directory home;
    try {
      home = await _home();
    } on Exception {
      return (snapshot: active, next: next);
    }
    for (var index = 0; index < 2; index++) {
      final file = _slot(home, index);
      try {
        if (!await file.exists() || await file.length() > _maxBytes) continue;
        final cached = await compute(
          decodeHarmonyDirectory,
          await file.readAsString(),
        );
        if (cached.version > active.version) {
          active = cached;
          next = 1 - index;
        }
      } on Exception {
        continue;
      }
    }
    return (snapshot: active, next: next);
  }

  Future<HarmonyDirectorySnapshot> load() async {
    final pending = _pending;
    if (pending != null) {
      try {
        return await pending;
      } on Exception {
        // Another page started an update. Its failure leaves both slots intact.
      }
    }
    return (await _local()).snapshot;
  }

  Future<HarmonyDirectorySnapshot> update() =>
      _pending ??= _update().whenComplete(() => _pending = null);

  Future<HarmonyDirectorySnapshot> _update() async {
    final local = await _local();
    final text = await fetch();
    if (text.length > _maxBytes) throw const FormatException();
    final remote = await compute(decodeHarmonyDirectory, text);
    if (remote.version < local.snapshot.version ||
        remote.version == local.snapshot.version &&
            remote.digest != local.snapshot.digest) {
      throw const FormatException('Stale or conflicting catalog revision');
    }
    if (remote.version == local.snapshot.version) return local.snapshot;
    await _slot(await _home(), local.next).writeAsStringAtomically(text);
    return remote;
  }
}

final harmonyAppDirectory = HarmonyAppDirectory();
