import 'package:fl_clash/common/mitm_network.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/mitm.dart';
import 'package:fl_clash/platform/harmony/providers.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:fl_clash/plugins/harmony_service_state.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/providers/usage.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'Harmony usage labels follow the local catalog without Android',
    () async {
      final previous = harmonyCatalog.value;
      addTearDown(() => harmonyCatalog.value = previous);
      final container = ProviderContainer.test(overrides: harmonyOverrides());
      expect(container.read(packageIconSourceProvider), isNull);
      final sub = container.listen(harmonyUsageLabelsProvider, (_, _) {});
      addTearDown(sub.close);
      const id = 'com.example.mail';
      harmonyCatalog.value = const {id: HarmonyApp(id, ' Mail ', 42)};
      final label = appLabelProvider(id);
      container.listen(label, (_, _) {});
      expect(await container.read(label.future), 'Mail');
      expect(await container.read(appLabelProvider('').future), isNull);
      final labels = await container.read(harmonyUsageLabelsProvider.future);
      expect(labels[id], 'Mail');
      expect(labels[HarmonyHost.bundle], HarmonyHost.appName);
      harmonyCatalog.value = const {};
      expect(await container.read(label.future), isNull);
      expect(
        await container.read(harmonyUsageLabelsProvider.future),
        isNot(contains(id)),
      );
    },
  );

  test(
    'a session supplies pause and running state independently of the requested start',
    () {
      final session = HarmonyServiceState();
      addTearDown(session.dispose);
      final container = ProviderContainer.test(
        overrides: [
          ...harmonyOverrides(session: session),
          suspendProvider.overrideWithValue(true),
          androidServiceViewProvider.overrideWithBuild(
            (_, _) => throw StateError('Android'),
          ),
        ],
      );
      container.listen(serviceViewProvider, (_, _) {});
      expect(container.read(isStartProvider), isFalse);
      expect(container.read(servicePausedProvider), isTrue);
      expect(container.read(serviceViewProvider).running, isNull);
      container.read(runTimeProvider.notifier).value = 1;
      session.select(true);
      expect(container.read(isStartProvider), isTrue);
      expect(container.read(serviceViewProvider).wanted, isTrue);
      expect(container.read(servicePausedProvider), isFalse);
      expect(container.read(serviceViewProvider).running, isFalse);
      session.observe(1);
      expect(container.read(serviceViewProvider).running, isTrue);
      session.disconnected(recovering: true);
      expect(container.read(serviceViewProvider).running, isTrue);
      session.select(true, suspended: true);
      expect(container.read(servicePausedProvider), isTrue);
      session.disconnected(recovering: false);
      container.read(runTimeProvider.notifier).value = null;
      expect(container.read(isStartProvider), isFalse);
      expect(container.read(serviceViewProvider).running, isFalse);
    },
  );

  for (final developer in [false, true]) {
    test(
      'Harmony uses shared routes and supported VPN settings (developer: $developer)',
      () async {
        const apps = AccessControlProps(
          enable: true,
          rejectList: ['com.example.mail'],
        );
        const vpn = VpnProps(
          ipv6: true,
          dnsHijacking: true,
          inet4Address: '192.0.2.1/30',
          inet6Address: '2001:db8::1/126',
          accessControlProps: apps,
        );
        const config = PatchClashConfig(
          mixedPort: 1234,
          tun: Tun(mtu: 1400, congestionController: 'bbr'),
        );
        var routes = ['192.0.2.0/24'];
        final settings = [
          isDeveloperBuildProvider.overrideWithValue(developer),
          vpnSettingProvider.overrideWithBuild((_, _) => vpn),
          patchClashConfigProvider.overrideWithBuild((_, _) => config),
          vpnRouteAddressProvider.overrideWith((_) async => routes),
        ];
        final upstream = ProviderContainer.test(
          overrides: [
            ...settings,
            mitmModuleNetworkProvider.overrideWith(
              (_) async => const MitmNetwork(),
            ),
          ],
        );
        final defaults = await upstream.read(vpnOptionsProvider.future);
        expect(defaults.systemProxy, !developer);
        expect(defaults.allowBypass, isTrue);
        expect(defaults.inet4Address, vpn.inet4Address);
        final container = ProviderContainer.test(
          overrides: [
            ...harmonyOverrides(),
            ...settings,
            networkSettingProvider.overrideWithBuild(
              (_, _) => throw StateError('Unexpected system proxy'),
            ),
          ],
        );
        final options = await container.read(vpnOptionsProvider.future);
        expect(
          options,
          defaults.copyWith(
            inet4Address: '',
            inet6Address: '',
            allowBypass: false,
            systemProxy: false,
            bypassDomain: const [],
          ),
        );
        routes = ['2001:db8::/32'];
        container.invalidate(vpnRouteAddressProvider);
        container.read(vpnSettingProvider.notifier).value = vpn.copyWith(
          ipv6: false,
        );
        expect(
          await container.read(vpnOptionsProvider.future),
          options.copyWith(routeAddress: routes, ipv6: false),
        );
      },
    );
  }
}
