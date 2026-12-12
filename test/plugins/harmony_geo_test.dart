import 'dart:io';
import 'dart:typed_data';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony_geo.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const base =
      'https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/';
  const oldUrl = '${base}geoip-lite.dat';
  const expected = '${base}geoip.dat';
  const marker = 'harmony.geoipLite.v1';
  const custom = 'https://example.test/my-data.dat';
  const original = Config(
    themeProps: defaultThemeProps,
    patchClashConfig: PatchClashConfig(
      geoXUrl: {GeoResource.GEOIP: oldUrl, GeoResource.GEOSITE: custom},
    ),
  );

  test('all four default URLs use their exact release filenames', () {
    expect(defaultClashConfig.geoXUrl, {
      GeoResource.GEOIP: expected,
      GeoResource.GEOSITE: '${base}geosite.dat',
      GeoResource.MMDB: '${base}geoip.metadb',
      GeoResource.ASN: '${base}GeoLite2-ASN.mmdb',
    });
  });

  test(
    'migration respects custom sources and subsequent manual choices',
    () async {
      SharedPreferences.setMockInitialValues({marker: true});
      var replacements = 0;
      final migrated = await migrateHarmonyGeoUrls(
        original,
        (_) async => true,
        () async {
          replacements++;
        },
      );
      expect(replacements, 1);
      expect(migrated.patchClashConfig.geoXUrl, {
        GeoResource.GEOIP: expected,
        GeoResource.GEOSITE: custom,
      });
      final edited = await migrateHarmonyGeoUrls(
        original,
        (_) => fail('second migration'),
        () => fail('manual choice'),
      );
      expect(edited.patchClashConfig.geoXUrl[GeoResource.GEOIP], oldUrl);
    },
  );

  test('a failed save can retry', () async {
    SharedPreferences.setMockInitialValues({marker: true});
    await migrateHarmonyGeoUrls(original, (_) async => false, () async {});
    final retry = await migrateHarmonyGeoUrls(
      original,
      (_) async => true,
      () async {},
    );
    expect(retry.patchClashConfig.geoXUrl[GeoResource.GEOIP], expected);
  });

  test('custom GEOIP sources remain untouched', () async {
    SharedPreferences.setMockInitialValues({marker: true});
    const edited = Config(
      themeProps: defaultThemeProps,
      patchClashConfig: PatchClashConfig(geoXUrl: {GeoResource.GEOIP: custom}),
    );
    final kept = await migrateHarmonyGeoUrls(
      edited,
      (_) => fail('custom source'),
      () => fail('custom file'),
    );
    expect(kept, edited);
  });

  test('unmarked installations keep their existing URLs', () async {
    SharedPreferences.setMockInitialValues({});
    final kept = await migrateHarmonyGeoUrls(
      original,
      (_) => fail('unsolicited migration'),
      () => fail('custom file'),
    );
    expect(kept, original);
  });

  late Directory directory;
  late File db;
  final shipped = File('assets/data/GEOSITE.dat');
  final replacement = Uint8List.fromList([10, 4, 10, 2, 67, 78]);

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('geo-test-');
    db = File('${directory.path}/GEOSITE.dat');
  });
  tearDown(() => directory.delete(recursive: true));

  test('fresh install writes the entire asset once', () async {
    await installHarmonyGeo(db, () async => replacement);
    await installHarmonyGeo(db, () => fail('unnecessary asset load'));
    expect(await db.readAsBytes(), replacement);
  });

  for (final name in ['GEOIP.dat', 'GEOSITE.dat', 'GEOIP.metadb', 'ASN.mmdb']) {
    test('replaces stock v0.9.5 $name', () async {
      final target = await File(
        'assets/data/$name',
      ).copy('${directory.path}/$name');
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
