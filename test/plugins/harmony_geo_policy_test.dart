import 'dart:convert';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/harmony_geo.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/config/harmony_settings.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../helpers/test_app.dart';

void main() {
  const site = GeoResource.GEOSITE;
  const ip = GeoResource.MMDB;
  const global = 'https://global.test/ip';
  const remote = 'https://subscription.test/site?key=private';
  const custom = 'https://custom.test/site';
  final patch = defaultClashConfig.copyWith(
    geoXUrl: {...defaultGeoXUrl, ip: global},
    harmonyCustomGeoUrls: {...defaultGeoXUrl, site: custom},
  );
  const raw = {
    'geosite': remote,
    'geoip': '',
    'mmdb': 'file:///bad',
    'asn': 123,
  };
  final links = subscriptionGeoUrls(ProfileType.url, raw);

  test('old preferences follow FlClash and ignore subscription URLs', () {
    final legacy = PatchClashConfig.fromJson({'geox-url': patch.geoXUrl.raw});
    expect(legacy.harmonyGeoSource, HarmonyGeoSource.follow);
    expect(legacy.resolveGeoUrls(links), patch.geoXUrl);
  });

  test('only explicit valid subscription fields override global URLs', () {
    expect(links, {site: remote});
    expect(subscriptionGeoUrls(ProfileType.file, raw), isEmpty);
    expect(subscriptionGeoUrls(ProfileType.custom, raw), isEmpty);
    expect(subscriptionGeoUrls(ProfileType.url, null), isEmpty);
    expect(
      subscriptionGeoUrls(ProfileType.url, {
        'asn': 'https://u:p@test.example/a',
      }),
      isEmpty,
    );
    final p = patch.copyWith(harmonyGeoSource: HarmonyGeoSource.subscription);
    expect(p.resolveGeoUrls(links), {...patch.geoXUrl, site: remote});
    expect(p.resolveGeoUrls(const {}), patch.geoXUrl);
    expect(jsonEncode(p), isNot(contains('private')));
  });

  test(
    'custom addresses survive restart and switches without changing global ones',
    () {
      final p = patch.copyWith(harmonyGeoSource: HarmonyGeoSource.custom);
      final restored = PatchClashConfig.fromJson(
        jsonDecode(jsonEncode(p)) as Map<String, dynamic>,
      );
      expect(restored.resolveGeoUrls(links), p.harmonyCustomGeoUrls);
      expect(restored.resolveGeoUrls(const {}), p.harmonyCustomGeoUrls);
      expect(restored.geoXUrl[ip], global);
      expect(restored.setupOnly, isNot(patch.setupOnly));
    },
  );

  test(
    'switches drop active URLs and late results from the previous profile',
    () {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      final current = container.read(currentProfileIdProvider.notifier);
      current.value = 1;
      container.read(activeGeoLinksProvider.notifier).setForProfile(1, links);
      expect(container.read(activeGeoLinksProvider), links);
      current.value = 2;
      expect(container.read(activeGeoLinksProvider), isEmpty);
      container.read(activeGeoLinksProvider.notifier).setForProfile(1, links);
      expect(container.read(activeGeoLinksProvider), isEmpty);
    },
  );

  testWidgets('resource selector defaults to follow and switches to custom', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    globalState.container = container;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const TestApp(
          locale: Locale('zh'),
          child: HarmonyGeoSourceItem(),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('跟随 FlClash'), findsOneWidget);
    await tester.tap(find.text('数据库来源'));
    await tester.pumpAndSettle();
    expect(find.text('优先使用订阅'), findsOneWidget);
    await tester.tap(find.text('自定义来源'));
    await tester.pumpAndSettle();
    expect(
      container.read(patchClashConfigProvider).harmonyGeoSource,
      HarmonyGeoSource.custom,
    );
  });
}
