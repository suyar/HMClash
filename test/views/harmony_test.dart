import 'dart:collection';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/plugins/harmony_app_directory.dart';
import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:fl_clash/plugins/harmony_common_apps.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/ui/scaffold/scaffold.dart';
import 'package:fl_clash/views/config/harmony_settings.dart';
import 'package:fl_clash/views/about.dart';
import 'package:fl_clash/views/harmony_access.dart';
import 'package:fl_clash/widgets/config_item.dart';
import 'package:fl_clash/widgets/harmony_app_icon.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';

import '../helpers/test_app.dart';
import '../helpers/test_profiles.dart';

class _SystemPicker extends HarmonySystemPicker {
  const _SystemPicker(this.choose, {this.enabled = true});

  final Future<Map<String, String>> Function() choose;
  final bool enabled;

  @override
  Future<bool> available() async => enabled;

  @override
  Future<Map<String, String>> pick() => choose();
}

class _Directory extends HarmonyAppDirectory {
  int calls = 0;

  @override
  Future<HarmonyDirectorySnapshot> load() => HarmonyDirectorySnapshot.builtin();

  @override
  Future<HarmonyDirectorySnapshot> update() async {
    if (++calls > 1) throw const FormatException();
    return HarmonyDirectorySnapshot(2, {
      'com.example.new': HarmonyCommonApp(
        '测试',
        'New entry',
        'demo',
        HarmonyAppCategory.work,
      ),
    }, 'fixture');
  }
}

class _CountingApps extends MapView<String, HarmonyApp> {
  _CountingApps(super.map);

  int reads = 0;

  @override
  HarmonyApp? operator [](Object? key) {
    reads++;
    return super[key];
  }
}

void main() {
  late ProviderContainer container;

  Future<void> show(
    WidgetTester tester,
    Widget page, {
    Size size = const Size(1000, 3000),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    container = ProviderContainer(
      overrides: [profilesProvider.overrideWith(TestProfiles.new)],
    );
    addTearDown(container.dispose);
    globalState.container = container;
    globalState.packageInfo = PackageInfo(
      appName: 'HMClash',
      packageName: 'com.follow.hmclash',
      version: '0.9.5',
      buildNumber: '1',
    );
    container.read(viewSizeProvider.notifier).value = size;
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: TestApp(child: page),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('About shows only the project, upstream and core links', (
    tester,
  ) async {
    await show(tester, const AboutView());
    expect(find.textContaining('github.com/'), findsNWidgets(3));
    expect(find.text('github.com/suyar/HMClash'), findsOneWidget);
    expect(find.text('github.com/concord-net/FlClash'), findsOneWidget);
    expect(find.text('github.com/concord-net/concord'), findsOneWidget);
    expect(find.textContaining('Telegram'), findsNothing);
    expect(find.text(currentAppLocalizations.checkUpdate), findsOneWidget);
  });

  testWidgets('system actions explain proxy and certificate limits', (
    tester,
  ) async {
    await show(
      tester,
      const Column(
        children: [
          HarmonyNetworkItem(),
          HarmonyNetworkItem(certificates: true),
        ],
      ),
    );
    final l = currentAppLocalizations;
    expect(find.text(l.systemProxy), findsOneWidget);
    expect(find.text(l.harmonyCaSettings), findsOneWidget);
    expect(find.text(l.harmonyCaHint), findsOneWidget);
    expect(find.text(l.harmonyProxyHint), findsOneWidget);
  });

  testWidgets('picker keeps saved names, validates and selects multiple apps', (
    tester,
  ) async {
    await show(
      tester,
      HarmonyAppPicker(
        initial: const ['com.example.old'],
        load: () async => (
          hidden: 2,
          names: [
            'com.example.a',
            'com.example.b',
            'com.example.a',
            'not valid',
          ],
        ),
      ),
    );
    final l = currentAppLocalizations;
    expect(find.text(l.harmonyHiddenApps(2)), findsOneWidget);
    expect(find.text('not valid'), findsNothing);
    expect(find.text('com.example.old'), findsOneWidget);
    expect(find.text('com.example.a'), findsOneWidget);
    expect(find.text(l.accessControlSelectedCount(1)), findsOneWidget);
    await tester.tap(find.text('com.example.a'));
    await tester.pumpAndSettle();
    expect(find.text(l.accessControlSelectedCount(2)), findsOneWidget);
    await tester.tap(find.text('com.example.b'));
    await tester.pumpAndSettle();
    expect(find.text(l.accessControlSelectedCount(3)), findsOneWidget);
  });

  testWidgets('native picks merge into the draft and preserve HDC rows', (
    tester,
  ) async {
    const first = 'com.example.existing';
    const second = 'com.example.new';
    harmonyCatalog.value = {
      first: HarmonyApp(first, 'From HDC', 123, checkedAt: harmonyCatalogTime),
    };
    addTearDown(() => harmonyCatalog.value = const {});
    var calls = 0;
    await show(
      tester,
      HarmonyAppPicker(
        initial: const [first],
        limit: 2,
        systemPicker: _SystemPicker(() async {
          if (++calls == 1) return {};
          return {first: 'Other', second: 'New app'};
        }),
        load: () async => (names: <String>[], hidden: 0),
      ),
    );
    final l = currentAppLocalizations;
    expect(find.text(l.importFile), findsOneWidget);
    expect(find.text(l.harmonyHdc), findsOneWidget);
    await tester.tap(find.text(l.harmonySystemPicker));
    await tester.pumpAndSettle();
    expect(find.text(l.accessControlSelectedCount(1)), findsOneWidget);
    for (var i = 0; i < 2; i++) {
      await tester.tap(find.text(l.harmonySystemPicker));
      await tester.pumpAndSettle();
      expect(find.text(l.accessControlSelectedCount(2)), findsOneWidget);
      expect(find.text('From HDC'), findsOneWidget);
      expect(find.text(second), findsOneWidget);
      expect(find.text(l.harmonySystemNow), findsNWidgets(2));
    }
    expect(harmonyCatalog.value.keys, [first]);
    tester
        .widget<Scaffold>(find.byType(Scaffold))
        .searchState!
        .onSearch('NEW APP');
    await tester.pumpAndSettle();
    expect(find.text('New app'), findsOneWidget);
    expect(find.text('From HDC'), findsNothing);
  });

  testWidgets('the offline catalog ships valid case-sensitive bundle IDs', (
    tester,
  ) async {
    final apps = await HarmonyCommonApp.load();
    expect(apps.length, greaterThanOrEqualTo(70));
    expect(apps['com.chinarailway.ticketingHM']?.zh, '铁路12306');
    expect(apps['com.huawei.hmos.browser']?.en, 'Huawei Browser');
    expect(apps['com.tencent.wechat']?.matches('weixin'), isTrue);
    expect(apps.containsKey('com.follow.hmclash'), isFalse);
    expect(
      apps.values.map((app) => app.category).toSet(),
      HarmonyAppCategory.values.skip(1).toSet(),
    );
  });

  testWidgets(
    'bulk names require unique exact matches and preserve bundle case',
    (tester) async {
      final matcher = HarmonyAppMatcher(
        await HarmonyCommonApp.load(),
        const {'com.test.a': HarmonyApp('com.test.a', 'Same', 42)},
        const {'com.test.b': 'Same', 'com.test.c': 'Device app'},
      );
      final mixed = matcher.match(
        ' 微信，WeChat;wx、Huawei Browser\r\ncom.chinarailway.ticketingHM\tDevice app；com.test.a',
      );
      expect(mixed.unknown, isNull);
      expect(mixed.bundles, {
        'com.tencent.wechat',
        'com.huawei.hmos.browser',
        'com.chinarailway.ticketingHM',
        'com.test.c',
        'com.test.a',
      });
      expect(matcher.match('com.test.c, same').bundles, isEmpty);
      expect(matcher.match('same').unknown, 'same');
      expect(matcher.match('WeCh').unknown, 'WeCh');
      expect(matcher.match('https://example.test').bundles, isEmpty);
    },
  );

  testWidgets('paste validates the whole batch before adding to the draft', (
    tester,
  ) async {
    await show(
      tester,
      HarmonyAppPicker(
        initial: const ['com.test.saved'],
        limit: 2,
        load: () async => (names: <String>[], hidden: 0),
      ),
    );
    final l = currentAppLocalizations;
    await tester.tap(find.text(l.harmonyBatch));
    await tester.pumpAndSettle();
    Future<void> submit(String text) async {
      await tester.enterText(find.byType(EditableText), text);
      await tester.tap(find.text(l.submit));
      await tester.pumpAndSettle();
    }

    await submit('微信,unknown');
    expect(find.text(l.harmonyBatchUnknown('unknown')), findsOneWidget);
    await submit('微信,com.test.more');
    expect(find.text(l.harmonyApplicationLimit(2)), findsOneWidget);
    await submit('Huawei Browser\ncom.huawei.hmos.browser');
    expect(find.text(l.accessControlSelectedCount(2)), findsOneWidget);
    expect(find.text('com.huawei.hmos.browser'), findsOneWidget);
    expect(find.text(l.harmonyPasted), findsOneWidget);
    expect(find.text('com.tencent.wechat'), findsNothing);
    expect(harmonyCatalog.value, isEmpty);
  });

  testWidgets('category and selected-only filters keep distinct scopes', (
    tester,
  ) async {
    await show(
      tester,
      HarmonyAppPicker(
        initial: const ['com.test.saved'],
        load: () async => (names: ['com.test.record'], hidden: 0),
      ),
    );
    final l = currentAppLocalizations;
    expect(find.text(l.harmonySaved), findsOneWidget);
    expect(find.text(l.harmonyObserved), findsOneWidget);
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await tap(l.harmonyCommonApps);
    await tap(l.harmonyCategory);
    await tap(l.harmonySocial);
    expect(find.text('com.huawei.hmos.browser'), findsNothing);
    expect(find.text(l.harmonyBuiltin), findsWidgets);
    await tap('com.tencent.wechat');
    await tap(l.harmonySelectedOnly);
    expect(find.text('com.test.saved'), findsOneWidget);
    expect(find.text('com.test.record'), findsNothing);
    await tap('com.tencent.wechat');
    expect(find.text('com.tencent.wechat'), findsNothing);
    await tap(l.harmonySelectedOnly);
    expect(find.text(l.harmonySocial), findsOneWidget);
    expect(find.text('com.tencent.wechat'), findsOneWidget);
    expect(find.text(l.accessControlSelectedCount(1)), findsOneWidget);
  });

  testWidgets('manual updates keep the draft, search and last usable catalog', (
    tester,
  ) async {
    final directory = _Directory();
    await show(
      tester,
      HarmonyAppPicker(
        directory: directory,
        initial: const [],
        load: () async => (names: <String>[], hidden: 0),
      ),
    );
    final l = currentAppLocalizations;
    Future<void> tap(String text) async {
      await tester.tap(find.text(text));
      await tester.pumpAndSettle();
    }

    await tap(l.harmonyCommonApps);
    expect(directory.calls, 0);
    await tap('com.huawei.hmos.browser');
    final search = tester.widget<Scaffold>(find.byType(Scaffold)).searchState!;
    search.onSearch('com.example.new');
    await tester.pumpAndSettle();
    expect(find.text(l.noData), findsOneWidget);
    await tap(l.harmonyDirectoryUpdate);
    expect(find.text(l.harmonyDirectoryVersion(2, 1)), findsOneWidget);
    expect(find.text(l.harmonyDirectoryOnline), findsOneWidget);
    await tap(l.harmonyDirectoryUpdate);
    expect(directory.calls, 2);
    expect(find.text('com.example.new'), findsOneWidget);
    expect(find.text(l.accessControlSelectedCount(1)), findsOneWidget);
    await tap(l.harmonySelectedOnly);
    expect(find.text(l.noData), findsOneWidget);
    search.onSearch('');
    await tester.pumpAndSettle();
    expect(find.text('com.huawei.hmos.browser'), findsOneWidget);
  });

  testWidgets('offline and file selection work without the picker ACL', (
    tester,
  ) async {
    await show(
      tester,
      HarmonyAppPicker(
        initial: const [],
        systemPicker: _SystemPicker(() async => {}, enabled: false),
        load: () async => (names: <String>[], hidden: 0),
      ),
    );
    final l = currentAppLocalizations;
    expect(find.text(l.harmonySystemPicker), findsNothing);
    expect(find.text(l.importFile), findsOneWidget);
    expect(find.text(l.harmonyCommonApps), findsOneWidget);
    const browser = 'com.huawei.hmos.browser';
    const wechat = 'com.tencent.wechat';
    expect(find.text(browser), findsNothing);
    await tester.tap(find.text(l.harmonyCommonApps));
    await tester.pumpAndSettle();
    expect(find.text(l.harmonyCommonHint), findsOneWidget);
    expect(find.text(browser), findsOneWidget);
    final page = tester.widget<Scaffold>(find.byType(Scaffold));
    expect(page.searchActions, isEmpty);
    expect(page.iconActions, isEmpty);
    for (final term in ['微信', ' WeiXin ', 'WX', 'WeChat', wechat]) {
      page.searchState!.onSearch(term);
      await tester.pumpAndSettle();
      expect(find.text(wechat), findsOneWidget);
      expect(find.text(browser), findsNothing);
    }
    await tester.tap(find.text(wechat));
    await tester.pumpAndSettle();
    page.searchState!.onSearch('');
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.harmonyCommonApps));
    await tester.pumpAndSettle();
    expect(find.text(l.accessControlSelectedCount(1)), findsOneWidget);
    expect(find.text(wechat), findsOneWidget);
    expect(find.text(browser), findsNothing);
    expect(harmonyCatalog.value, isEmpty);
  });

  testWidgets('common apps reuse device labels and respect the shared limit', (
    tester,
  ) async {
    const browser = 'com.huawei.hmos.browser';
    const wechat = 'com.tencent.wechat';
    harmonyCatalog.value = {browser: const HarmonyApp(browser, 'HDC name', 12)};
    addTearDown(() => harmonyCatalog.value = const {});
    await show(
      tester,
      HarmonyAppPicker(
        initial: const [browser],
        limit: 2,
        systemPicker: _SystemPicker(() async => {wechat: 'Device name'}),
        load: () async => (names: [browser], hidden: 0),
      ),
    );
    final l = currentAppLocalizations;
    await tester.tap(find.text(l.harmonySystemPicker));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.harmonyCommonApps));
    await tester.pumpAndSettle();
    expect(find.text(browser), findsOneWidget);
    expect(find.text(wechat), findsOneWidget);
    expect(find.text('HDC name'), findsOneWidget);
    expect(find.text('Device name'), findsOneWidget);
    await tester.tap(find.text('com.tencent.mqq'));
    await tester.pumpAndSettle();
    expect(find.text(l.accessControlSelectedCount(2)), findsOneWidget);
    await tester.tap(find.text(wechat));
    await tester.pumpAndSettle();
    expect(find.text(l.accessControlSelectedCount(1)), findsOneWidget);
    expect(harmonyCatalog.value.keys, [browser]);
  });

  testWidgets(
    'picker failure and oversized batches preserve the current list',
    (tester) async {
      var calls = 0;
      await show(
        tester,
        HarmonyAppPicker(
          initial: const ['com.example.a'],
          limit: 1,
          systemPicker: _SystemPicker(() async {
            if (calls++ == 0) throw StateError('unavailable');
            return {'com.example.b': 'Too many'};
          }),
          load: () async => (names: <String>[], hidden: 0),
        ),
      );
      final l = currentAppLocalizations;
      for (var i = 0; i < 2; i++) {
        await tester.tap(find.text(l.harmonySystemPicker));
        await tester.pumpAndSettle();
        expect(find.text(l.accessControlSelectedCount(1)), findsOneWidget);
        expect(find.text('Too many'), findsNothing);
      }
      expect(calls, 2);
      expect(tester.takeException(), isNull);
    },
  );

  test('bundle import deduplicates names and excludes URLs and invalid rows', () {
    expect(
      harmonyBundleList(
        ' com.test.a\r\ncom.test.a\nhttps://example.com\nno spaces\ncom.test.b\n',
      ),
      ['com.test.a', 'com.test.b'],
    );
  });

  testWidgets(
    'active picker tracks HDC expiry and conflicts without losing selection',
    (tester) async {
      const a = 'com.test.first';
      const b = 'com.test.second';
      addTearDown(() => harmonyCatalog.value = const {});
      await show(
        tester,
        HarmonyAppPicker(
          initial: const [a],
          load: () async => (names: <String>[], hidden: 0),
        ),
      );
      final l = currentAppLocalizations;
      final now = harmonyCatalogTime;
      harmonyCatalog.value = {
        a: HarmonyApp(a, 'First', 42, checkedAt: now - harmonyUidLifetime),
        b: HarmonyApp(b, 'Second', 43, checkedAt: now),
      };
      await tester.pumpAndSettle();
      expect(find.text(l.harmonyUidExpired), findsOneWidget);
      expect(find.text(l.harmonyHdc), findsOneWidget);
      harmonyCatalog.value = {
        a: HarmonyApp(a, 'First', 43, checkedAt: now),
        b: HarmonyApp(b, 'Second', 43, checkedAt: now),
      };
      await tester.pumpAndSettle();
      expect(find.text(l.harmonyUidConflict), findsNWidgets(2));
      final search = tester
          .widget<Scaffold>(find.byType(Scaffold))
          .searchState!;
      search.onSearch('43');
      await tester.pumpAndSettle();
      expect(find.text(l.noData), findsOneWidget);
      harmonyCatalog.value = {a: HarmonyApp(a, 'First', 43, checkedAt: now)};
      await tester.pumpAndSettle();
      expect(find.text('First'), findsOneWidget);
      expect(find.text(l.accessControlSelectedCount(1)), findsOneWidget);
    },
  );

  testWidgets('catalog rows stay lazy and keep their labels when offline', (
    tester,
  ) async {
    final apps = {
      for (var i = 0; i < 2000; i++)
        'com.example.a$i': HarmonyApp('com.example.a$i', 'App $i', i + 1),
    };
    harmonyCatalog.value = apps;
    addTearDown(() => harmonyCatalog.value = const {});
    await show(
      tester,
      HarmonyAppPicker(
        initial: const ['com.example.a0'],
        load: () async => throw StateError('offline'),
      ),
    );
    expect(find.text('App 0'), findsOneWidget);
    expect(find.text('com.example.a0'), findsOneWidget);
    expect(
      find.byType(HarmonyAppIcon).evaluate().length,
      inInclusiveRange(1, 80),
    );
    expect(find.text(currentAppLocalizations.retry), findsOneWidget);
  });

  testWidgets('app picker can retry after the extension disconnects', (
    tester,
  ) async {
    var calls = 0;
    await show(
      tester,
      HarmonyAppPicker(
        initial: const [],
        load: () async {
          if (calls++ == 0) throw StateError('disconnected');
          return (hidden: 0, names: ['com.example.app']);
        },
      ),
    );
    await tester.tap(find.text(currentAppLocalizations.retry));
    await tester.pumpAndSettle();
    expect(find.text('com.example.app'), findsOneWidget);
  });

  testWidgets('picking a filtered app does not rescan the full directory', (
    tester,
  ) async {
    final apps = _CountingApps({
      for (var i = 0; i < 2000; i++)
        'com.example.a$i': HarmonyApp(
          'com.example.a$i',
          'Browser $i',
          i + 1,
          checkedAt: harmonyCatalogTime,
        ),
    });
    harmonyCatalog.value = apps;
    addTearDown(() => harmonyCatalog.value = const {});
    await show(
      tester,
      HarmonyAppPicker(
        initial: const [],
        load: () async => (names: <String>[], hidden: 0),
      ),
    );
    Future<void> search(String text) async {
      tester
          .widget<Scaffold>(find.byType(Scaffold))
          .searchState!
          .onSearch(text);
      await tester.pumpAndSettle();
    }

    await search('  bRowSer 1999 ');
    expect(find.byType(HarmonyAppIcon), findsOneWidget);
    apps.reads = 0;
    await tester.tap(find.text('Browser 1999'));
    await tester.pumpAndSettle();
    expect(apps.reads, lessThan(10));
    expect(
      find.text(currentAppLocalizations.accessControlSelectedCount(1)),
      findsOneWidget,
    );
    await search('2000');
    expect(find.text('Browser 1999'), findsOneWidget);
    await search('unknown');
    expect(find.text(currentAppLocalizations.noData), findsOneWidget);
    await search('');
    expect(find.text('Browser 0'), findsOneWidget);
  });

  testWidgets('large text on a narrow display keeps the picker usable', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 1.4;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final name = 'com.example.${'a' * 110}';
    await show(
      tester,
      HarmonyAppPicker(
        initial: const [],
        load: () async => (names: [name], hidden: 2),
      ),
      size: const Size(320, 640),
    );
    await tester.scrollUntilVisible(
      find.text(name),
      220,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text(name));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(
      find.text(currentAppLocalizations.accessControlSelectedCount(1)),
      findsOneWidget,
    );
  });

  testWidgets('offline picks apply only when the user saves the draft', (
    tester,
  ) async {
    await show(tester, const HarmonyAccessView());
    final l = currentAppLocalizations;
    const browser = 'com.huawei.hmos.browser';
    Future<void> advance() async {
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pump();
    }

    for (final save in [false, true]) {
      await tester.tap(find.text(l.harmonyDetectedApps));
      await advance();
      await tester.tap(find.text(l.harmonyCommonApps));
      await advance();
      await tester.tap(find.text(browser));
      await advance();
      final picker = find.byType(HarmonyAppPicker);
      if (save) {
        final page = tester.widget<Scaffold>(
          find.descendant(of: picker, matching: find.byType(Scaffold)),
        );
        page.confirmationAction!.onPressed!();
      } else {
        Navigator.of(tester.element(picker)).pop();
      }
      await advance();
      final policy = container.read(vpnSettingProvider).accessControlProps;
      expect(policy.rejectList, save ? [browser] : isEmpty);
      expect(policy.acceptList, isEmpty);
      expect(policy.enable, isFalse);
    }
  });

  testWidgets('Harmony access control cannot enable an empty policy', (
    tester,
  ) async {
    await show(tester, const HarmonyAccessView());
    final l = currentAppLocalizations;
    expect(find.text(l.harmonyBundleNames), findsOneWidget);
    await tester.tap(find.text(l.accessControl));
    await tester.pumpAndSettle();
    expect(
      container.read(vpnSettingProvider).accessControlProps.enable,
      isFalse,
    );
  });

  testWidgets('Harmony validates bundle names and separates the two lists', (
    tester,
  ) async {
    await show(tester, const HarmonyAccessView());
    final editor = tester.widget<ConfigListEditItem>(
      find.byType(ConfigListEditItem),
    );
    final ref = tester.element(find.byType(HarmonyAccessView)) as WidgetRef;
    final validate = editor.itemValidator!;
    final l = currentAppLocalizations;
    expect(validate('com.example.app', l), isNull);
    expect(validate('invalid / app', l), isNotNull);
    editor.onChanged(ref, ['com.example.app', 'com.example.app']);
    await tester.pumpAndSettle();
    await tester.tap(find.text(l.accessControl));
    await tester.pumpAndSettle();
    expect(
      container.read(vpnSettingProvider).accessControlProps.enable,
      isTrue,
    );
    final mode = tester.widget<ConfigOptionsItem<AccessControlMode>>(
      find.byType(ConfigOptionsItem<AccessControlMode>),
    );
    mode.onChanged(ref, AccessControlMode.acceptSelected);
    await tester.pumpAndSettle();
    final policy = container.read(vpnSettingProvider).accessControlProps;
    expect(policy.rejectList, ['com.example.app']);
    expect(policy.acceptList, isEmpty);
    expect(policy.enable, isFalse);
  });
}
