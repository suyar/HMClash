import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/plugins/app.dart';
import 'package:fl_clash/plugins/harmony_geo.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart';

Future<void> installGeoAssets(String homePath) async {
  const geoFileNameList = [MMDB, GEOSITE];
  if (system.isHarmony) return installHarmonyDatabases(homePath);
  for (final geoFileName in geoFileNameList) {
    final geoFile = File(join(homePath, geoFileName));
    final isExists = await geoFile.exists();
    if (isExists) {
      continue;
    }
    final asset = 'assets/data/$geoFileName';
    // rootBundle inflates the asset on the platform thread, which Android
    // shares with the UI: the files stall frames for over 100 ms.
    if (app case final app?) {
      await app.extractAsset(asset, geoFile.path);
      continue;
    }
    final data = await rootBundle.load(asset);
    final List<int> bytes = data.buffer.asUint8List();
    await geoFile.writeAsBytes(bytes, flush: true);
  }
}
