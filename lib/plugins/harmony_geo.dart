import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:fl_clash/common/constant.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:path/path.dart' show basename, join;
import 'package:fl_clash/common/yaml.dart';

bool validGeoUrl(String value) {
  final uri = Uri.tryParse(value);
  return uri != null &&
      (uri.scheme == 'https' || uri.scheme == 'http') &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty;
}

Map<GeoResource, String> subscriptionGeoUrls(ProfileType type, Object? raw) {
  if (type != ProfileType.url || raw is! Map) return const {};
  return {
    for (final resource in GeoResource.values)
      if (raw[resource.configKey] case final String url
          when validGeoUrl(url.trim()))
        resource: url.trim(),
  };
}

// Concord supplies defaults for omitted keys, so only the source file can distinguish them.
Future<Map<GeoResource, String>> readSubscriptionGeoUrls(String path) =>
    Isolate.run(() async {
      final text = await File(path).readAsString();
      if (text.contains('geox-url')) {
        try {
          final raw = loadPlainYaml(text);
          if (raw is Map) {
            return subscriptionGeoUrls(ProfileType.url, raw['geox-url']);
          }
        } on FormatException {
          return const <GeoResource, String>{};
        }
      }
      return const <GeoResource, String>{};
    });

extension HarmonyGeoPolicy on PatchClashConfig {
  Map<GeoResource, String> resolveGeoUrls(
    Map<GeoResource, String> subscription,
  ) => switch (harmonyGeoSource) {
    HarmonyGeoSource.follow => geoXUrl,
    HarmonyGeoSource.subscription => {
      ...defaultGeoXUrl,
      ...geoXUrl,
      ...subscription,
    },
    HarmonyGeoSource.custom => {...defaultGeoXUrl, ...harmonyCustomGeoUrls},
  };
}

const _original = {
  GEOIP: (
    20512850,
    '2dea9374371ee651b15705293ebd25076cc62948eb8fb8121d69e25db5e1add8',
  ),
  GEOSITE: (
    4433793,
    '098b98841c252e4b0c83cfea9fae19a97b018e142070406f019f7343b9784ad5',
  ),
  MMDB: (
    9643689,
    '7722ab3c5518a27de61f4d444528dbdf3d6067d1614b6c84c66b732fbf9021d7',
  ),
  ASN: (
    10789175,
    'c0507cfb091f42ac525f4eb8a0051a7897f5fac72e852799e01096583566033b',
  ),
};

Future<void> installHarmonyDatabases(String home) async {
  for (final name in const [MMDB, GEOSITE, GEOIP, ASN]) {
    await installHarmonyGeo(File(join(home, name)), () async {
      final bytes = await rootBundle.load('assets/data/$name');
      return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
    });
  }
}

Future<void> installHarmonyGeo(
  File file,
  Future<Uint8List> Function() load,
) async {
  // Preserve manually updated databases, including custom lists of the same size.
  if (await file.exists()) {
    final name = basename(file.path);
    final original = _original[name];
    if (original == null || await file.length() != original.$1) return;
    final digest = await sha256.bind(file.openRead()).first;
    if (digest.toString() != original.$2) return;
  }
  final data = await load();
  if (data.isEmpty) throw const FormatException('Empty geo database asset');
  final temp = File('${file.path}.$pid.tmp');
  try {
    await temp.writeAsBytes(data, flush: true);
    await temp.rename(file.path);
  } finally {
    if (await temp.exists()) await temp.delete();
  }
}
