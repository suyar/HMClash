import 'dart:io';

import 'package:fl_clash/plugins/harmony.dart';

class HarmonyUsage {
  HarmonyUsage(this.directory);

  final Directory directory;
  static final _name = RegExp(r'^[0-9]{19}-[0-9]+\.json$');

  static Future<HarmonyUsage> open() async {
    final root = await HarmonyHost.directory('files');
    return HarmonyUsage(Directory('${root.path}/harmony-usage'));
  }

  File _file(String name) {
    if (!_name.hasMatch(name)) {
      throw const FormatException('Invalid usage batch');
    }
    return File('${directory.path}/$name');
  }

  Future<List<String>> list() async {
    final names = <String>[];
    if (await directory.exists()) {
      await for (final entity in directory.list(followLinks: false)) {
        final name = entity.uri.pathSegments.last;
        if (entity is File && _name.hasMatch(name)) names.add(name);
      }
    }
    return names..sort();
  }

  Future<String> read(String name) => _file(name).readAsString();

  Future<void> drop(String name) async {
    await _file(name).delete();
  }

  Future<void> clear() async {
    if (await directory.exists()) await directory.delete(recursive: true);
  }
}
