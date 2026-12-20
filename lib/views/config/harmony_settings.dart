import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_controls.dart';
import 'package:fl_clash/plugins/wifi_ssid.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class HarmonyNotificationItem extends StatelessWidget {
  const HarmonyNotificationItem({super.key});

  Future<void> _change(BuildContext context, bool value) async {
    if (await harmonyControls.setEnabled(value) || !context.mounted || !value) {
      return;
    }
    final l = context.appLocalizations;
    final open = await dialogs.showMessage(
      title: l.harmonyNotification,
      message: TextSpan(text: l.harmonyNotificationDenied),
      confirmText: l.go,
    );
    if (open == true) await harmonyControls.setEnabled(true, settings: true);
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: harmonyControls.enabled,
    builder: (context, enabled, _) => ListItem.toggle(
      title: Text(context.appLocalizations.harmonyNotification),
      value: enabled,
      onChanged: (value) => _change(context, value),
    ),
  );
}

class HarmonyNetworkItem extends ConsumerWidget {
  const HarmonyNetworkItem({super.key, this.certificates = false});

  final bool certificates;

  Future<void> _open(BuildContext context, WidgetRef ref) async {
    final l = context.appLocalizations;
    if (!certificates) {
      final enabled = await HarmonyHost.httpProxyEnabled();
      if (!context.mounted) return;
      final port = ref.read(patchClashConfigProvider).mixedPort;
      final status = switch (enabled) {
        null => l.unknown,
        true => l.enabled,
        false => l.disabled,
      };
      final ok = await dialogs.showMessage(
        title: l.systemProxy,
        message: TextSpan(
          text:
              '${l.status} · $status\n${l.mixedPort} · 127.0.0.1:$port\n\n${l.harmonyProxyGuide}',
        ),
        confirmText: l.openSettings,
      );
      if (ok != true || !context.mounted) return;
    }
    final opened = await HarmonyHost.openNetworkSettings(
      certificates: certificates,
    );
    if (!opened && context.mounted) {
      dialogs.showBanner(l.harmonySettingsFailed, level: BannerLevel.warning);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.appLocalizations;
    return ListItem(
      title: Text(certificates ? l.harmonyCaSettings : l.systemProxy),
      subtitle: Text(certificates ? l.harmonyCaHint : l.harmonyProxyHint),
      onTap: () => _open(context, ref),
    );
  }
}

class HarmonyGeoSourceItem extends ConsumerWidget {
  const HarmonyGeoSourceItem({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = context.appLocalizations;
    final source = ref.watch(
      patchClashConfigProvider.select((s) => s.harmonyGeoSource),
    );
    return ListItem<HarmonyGeoSource>.options(
      title: Text(l10n.geoSource),
      subtitle: Text(switch (source) {
        HarmonyGeoSource.follow => l10n.geoSourceFollowHint,
        HarmonyGeoSource.subscription => l10n.geoSourceSubscriptionHint,
        HarmonyGeoSource.custom => l10n.geoSourceCustomHint,
      }),
      options: HarmonyGeoSource.values,
      value: source,
      textBuilder: (value) => switch (value) {
        HarmonyGeoSource.follow => l10n.geoSourceFollow,
        HarmonyGeoSource.subscription => l10n.geoSourceSubscription,
        HarmonyGeoSource.custom => l10n.geoSourceCustom,
      },
      onChanged: (value) => ref
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith(harmonyGeoSource: value)),
    );
  }
}

class HarmonyExcludeWifi extends ConsumerWidget {
  const HarmonyExcludeWifi({super.key});

  Future<void> _excludeCurrentWifi(BuildContext context, WidgetRef ref) async {
    if (ref.read(safeModeProvider)) return;
    final l = context.appLocalizations;
    try {
      final permission = await wifiSsidManager.checkPermission();
      if (!context.mounted) return;
      if (permission != WifiSsidPermission.granted) {
        dialogs.showBanner(l.harmonyWifiUnavailable);
        return;
      }
      final ssid = await wifiSsidManager.getSsid();
      if (!context.mounted) return;
      if (ssid == null || ssid.isEmpty) {
        dialogs.showBanner(l.harmonyWifiUnavailable);
        return;
      }
      if (ref.read(excludeSSIDsProvider).contains(ssid)) {
        dialogs.showBanner(l.existsTip('SSID'));
        return;
      }
      ref
          .read(excludeSSIDsProvider.notifier)
          .update((items) => [...items, ssid]);
    } on PlatformException {
      if (context.mounted) dialogs.showBanner(l.harmonyWifiUnavailable);
    }
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) => SliverPadding(
    padding: context.listInsets.page().copyWith(
      top: context.sectionsTopPadding,
    ),
    sliver: SliverToBoxAdapter(
      child: generateSection(
        items: [
          ListItem(
            title: Text(context.appLocalizations.harmonyExcludeWifi),
            trailing: const GlyphIcon(AppGlyphs.wifi),
            onTap: () => _excludeCurrentWifi(context, ref),
          ),
        ],
      ),
    ),
  );
}
