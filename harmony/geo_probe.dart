// Test-only entry point. No preference store, subscription, VPN or public network.
import 'dart:convert';
import 'dart:io';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_geo.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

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
  server.listen((request) async {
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
  final url = 'http://127.0.0.1:${server.port}';
  final profile = await file(
    'test.yaml',
  ).writeAsString('geox-url:\n  geosite: $url/site\n');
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
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      try {
        await _exercise(home, server);
      } finally {
        await server.close(force: true);
      }
    } finally {
      await home.delete(recursive: true);
    }
  } catch (error) {
    status = 'FAIL $error';
  }
  debugPrint('HMClash Geo test $status');
  runApp(Text('Geo test $status', textDirection: direction));
}
