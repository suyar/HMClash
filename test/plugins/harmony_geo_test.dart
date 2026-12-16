import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony_geo.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const base =
      'https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/';
  test('Concord default URLs use their exact release filenames', () {
    expect(defaultClashConfig.geoXUrl, {
      GeoResource.GEOSITE: '${base}geosite.dat',
      GeoResource.MMDB: '${base}geoip.metadb',
      GeoResource.ASN: '${base}GeoLite2-ASN.mmdb',
    });
  });

  late Directory directory;
  late File db;
  final shipped = File('assets/data/GEOIP.metadb');
  final replacement = Uint8List.fromList([10, 4, 10, 2, 67, 78]);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('geo-test-');
    db = File('${directory.path}/GEOIP.metadb');
  });
  tearDown(() => directory.delete(recursive: true));

  test('fresh install writes the entire asset once', () async {
    await installHarmonyGeo(db, () async => replacement);
    await installHarmonyGeo(db, () => fail('unnecessary asset load'));
    expect(await db.readAsBytes(), replacement);
  });

  for (final name in ['GEOIP.dat', 'GEOSITE.dat', 'GEOIP.metadb', 'ASN.mmdb']) {
    test('replaces stock v0.9.5 $name', () async {
      final stock = await Process.run('git', [
        'show',
        'v0.9.5:assets/data/$name',
      ], stdoutEncoding: null);
      expect(stock.exitCode, 0);
      final target = File('${directory.path}/$name');
      await target.writeAsBytes(stock.stdout as List<int>);
      await installHarmonyGeo(target, () async => replacement);
      expect(await target.readAsBytes(), replacement);
      expect(directory.listSync(), hasLength(1));
    });
  }

  test('a custom database of the original size survives', () async {
    final bytes = await shipped.readAsBytes();
    bytes.last ^= 1;
    await db.writeAsBytes(bytes);
    await installHarmonyGeo(db, () => fail('custom database'));
    expect((await db.readAsBytes()).last, bytes.last);
  });

  test('failed asset load leaves the old database intact', () async {
    await shipped.copy(db.path);
    await expectLater(
      installHarmonyGeo(db, () async => Uint8List(0)),
      throwsFormatException,
    );
    expect(await db.length(), await shipped.length());
    expect(directory.listSync(), hasLength(1));
  });
}
