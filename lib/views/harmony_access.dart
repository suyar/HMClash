import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:fl_clash/plugins/harmony_app_directory.dart';
import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:fl_clash/plugins/harmony_common_apps.dart';
import 'package:fl_clash/plugins/harmony_vpn.dart';
import 'package:fl_clash/plugins/harmony_service.dart';
import 'package:fl_clash/ui/icons/icons.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/features/form/form.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/platform/harmony/providers.dart';
import 'package:fl_clash/widgets/harmony_app_icon.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/foundation.dart' show compute;
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

Map<String, HarmonyApp> _parseCatalog((String, String) input) =>
    parseHarmonyCatalog(input.$1, input.$2);

typedef _Selection = ({List<String> bundles, Map<String, String> labels});

List<String> harmonyBundleList(String raw) {
  return const LineSplitter()
      .convert(raw)
      .map((row) => row.trim())
      .where(harmonyBundleValid)
      .toSet()
      .toList();
}

class HarmonyAccessView extends ConsumerWidget {
  const HarmonyAccessView({super.key});

  void _update(
    WidgetRef ref,
    AccessControlProps Function(AccessControlProps) edit,
  ) {
    final next = edit(ref.read(vpnSettingProvider).accessControlProps);
    final limit = HarmonyVpn.applicationLimit(ref.read(versionProvider));
    if (next.currentList.length > limit && next.enable) {
      dialogs.showBanner(
        currentAppLocalizations.harmonyApplicationLimit(limit),
        level: BannerLevel.warning,
      );
      return;
    }
    ref.read(vpnSettingProvider.notifier).update((state) {
      return state.copyWith(
        accessControlProps: next.currentList.isEmpty
            ? next.copyWith(enable: false)
            : next,
      );
    });
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.appLocalizations;
    final access = vpnSettingProvider.select((s) => s.accessControlProps);
    final selected = ref.watch(access);
    final api = ref.watch(versionProvider);
    final limit = HarmonyVpn.applicationLimit(api);
    void save(List<String> list, [Map<String, String> labels = const {}]) {
      final unique = list.toSet().toList();
      if (unique.length > limit) {
        dialogs.showBanner(
          l.harmonyApplicationLimit(limit),
          level: BannerLevel.warning,
        );
        return;
      }
      _update(ref, (s) => s.copyWithNewList(unique));
      if (system.isHarmony) {
        final saved = ref.read(vpnSettingProvider).accessControlProps;
        unawaited(
          harmonyAppLabels
              .save({...saved.acceptList, ...saved.rejectList}, labels)
              .then((_) {
                if (context.mounted) {
                  ref.invalidate(harmonyUsageLabelsProvider);
                }
              })
              .catchError((Object _) {
                if (context.mounted) {
                  dialogs.showBanner(
                    l.harmonyLabelsFailed,
                    level: BannerLevel.warning,
                  );
                }
              }),
        );
      }
    }

    return Scaffold(
      title: l.harmonyAppProxy,
      body: ListView(
        padding: context.listInsets.page().copyWith(
          top: context.contentTopPadding,
          bottom: 32 + context.bottomInset,
        ),
        children: [
          generateSection(
            items: [
              ConfigToggleItem(
                title: (l) => l.accessControl,
                enabled: selected.currentList.isNotEmpty || selected.enable,
                selector: access.select((s) => s.enable),
                onChanged: (ref, value) =>
                    _update(ref, (s) => s.copyWith(enable: value)),
              ),
              ConfigOptionsItem<AccessControlMode>(
                title: (l) => l.mode,
                options: AccessControlMode.values,
                selector: access.select((s) => s.mode),
                textBuilder: (mode) => mode == AccessControlMode.acceptSelected
                    ? l.whitelistMode
                    : l.blacklistMode,
                onChanged: (ref, value) =>
                    _update(ref, (s) => s.copyWith(mode: value)),
              ),
              ConfigListEditItem(
                title: (l) => l.harmonyBundleNames,
                description: (l) => l.harmonyBundleHint,
                itemMaxLength: 128,
                itemValidator: (value, l) => harmonyBundleValid(value ?? '')
                    ? null
                    : l.harmonyBundleHint,
                selector: access.select((s) => s.currentList),
                onChanged: (ref, value) => save(value),
              ),
            ],
            footer: selected.mode == AccessControlMode.acceptSelected
                ? l.accessControlAllowDesc
                : l.accessControlNotAllowDesc,
          ),
          generateSection(
            items: [
              if (api >= 23)
                ConfigToggleItem(
                  title: (l) => l.alwaysFindProcess,
                  selector: patchClashConfigProvider.select(
                    (s) => s.findProcessMode == FindProcessMode.always,
                  ),
                  onChanged: (ref, value) => ref
                      .read(patchClashConfigProvider.notifier)
                      .update(
                        (s) => s.copyWith(
                          findProcessMode: value
                              ? FindProcessMode.always
                              : FindProcessMode.strict,
                        ),
                      ),
                ),
              ListItem.open(
                title: Text(l.harmonyDetectedApps),
                widget: HarmonyAppPicker(
                  initial: selected.currentList,
                  limit: limit,
                  systemPicker: const HarmonySystemPicker(),
                  load: harmonyService.harmonyApplications,
                ),
                onChanged: (value) {
                  if (value is _Selection && ref.context.mounted) {
                    save(value.bundles, value.labels);
                  }
                },
              ),
            ],
            footer: api >= 23 ? l.harmonyDetectedHint : l.harmonyImportHint,
          ),
        ],
      ),
    );
  }
}

class HarmonyAppPicker extends StatefulWidget {
  const HarmonyAppPicker({
    super.key,
    required this.initial,
    required this.load,
    this.systemPicker,
    this.directory,
    this.limit = 256,
  });
  final List<String> initial;
  final int limit;
  final HarmonySystemPicker? systemPicker;
  final HarmonyAppDirectory? directory;
  final Future<HarmonyApplications> Function() load;

  @override
  State<HarmonyAppPicker> createState() => _HarmonyAppPickerState();
}

class _HarmonyAppPickerState extends State<HarmonyAppPicker> {
  late final Set<String> _picked = widget.initial.toSet();
  List<String> _names = const [];
  List<String> _visible = const [];
  String _query = '';
  bool _loading = false;
  bool _failed = false;
  int _hidden = 0;
  final Set<String> _imported = {};
  final Set<String> _fromSystem = {};
  final Set<String> _pasted = {};
  Set<String> _detected = {};
  final Map<String, String> _labels = {};
  HarmonyDirectorySnapshot? _directory;
  Map<String, HarmonyCommonApp> get _common => _directory?.apps ?? const {};
  bool _updating = false;
  bool _showCommon = false;
  bool _selectedOnly = false;
  HarmonyAppCategory _category = HarmonyAppCategory.all;
  bool _canPick = false;

  bool _busy = false;
  Set<int> _sharedUids = const {};
  Timer? _expiry;

  void _filter() {
    final names = _selectedOnly
        ? _picked.toList()
        : _showCommon
        ? [
            for (final entry in _common.entries)
              if (_category == HarmonyAppCategory.all ||
                  entry.value.category == _category)
                entry.key,
          ]
        : {..._names, ..._picked}.toList();
    if (_query.isEmpty) {
      _visible = names;
      return;
    }
    final catalog = harmonyCatalog.value;
    _visible = names.where((name) {
      final app = catalog[name];
      return name.toLowerCase().contains(_query) ||
          (_common[name]?.matches(_query) ?? false) ||
          (_labels[name]?.toLowerCase().contains(_query) ?? false) ||
          app != null &&
              (app.label.toLowerCase().contains(_query) ||
                  app.uid.toString() == _query &&
                      !_sharedUids.contains(app.uid) &&
                      app.current(harmonyCatalogTime));
    }).toList();
  }

  void _search(String text) {
    final query = text.trim().toLowerCase();
    if (_query == query) return;
    setState(() {
      _query = query;
      _filter();
    });
  }

  Future<void> _replace(Map<String, HarmonyApp> apps) async {
    final expected = harmonyCatalog.value;
    final l = context.appLocalizations;
    final clear = apps.isEmpty;
    final ok = await dialogs.showMessage(
      title: l.harmonyCatalog,
      message: TextSpan(
        text: clear
            ? l.harmonyCatalogDelete
            : l.harmonyCatalogConfirm(apps.length),
      ),
      confirmText: clear ? l.delete : l.import,
      destructive: clear,
    );
    if (ok != true || !mounted) return;
    await harmonyCatalog.replace(apps, expected: expected);
    var applied = false;
    try {
      applied = await harmonyService.reloadHarmonyCatalog();
    } catch (_) {
      applied = false;
    }
    if (!mounted) return;
    if (!applied) {
      dialogs.showBanner(l.vpnConfigChangeDetected, level: BannerLevel.warning);
    }
    await _refresh();
  }

  Future<void> _icon(String name) async {
    final expected = harmonyCatalog.value;
    final app = expected[name];
    if (_busy || app == null) return;
    _busy = true;
    final l = context.appLocalizations;
    try {
      final reset = app.icon != null;
      final ok = await dialogs.showMessage(
        title: app.label,
        message: TextSpan(text: reset ? l.harmonyResetIcon : l.harmonyPickIcon),
        confirmText: reset ? l.reset : l.localImage,
      );
      if (ok != true || !mounted) return;
      final data = reset ? null : await picker.harmonyBundleFile();
      if (data == null && !reset || !mounted) return;
      final icon = data == null ? null : await harmonyThumbnail(data);
      await harmonyCatalog.replace({
        ...expected,
        app.bundle: app.withIcon(icon),
      }, expected: expected);
    } catch (_) {
      if (mounted) {
        dialogs.showBanner(l.harmonyPickIcon, level: BannerLevel.warning);
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _choose() async {
    if (_busy || _loading || !_canPick) return;
    _busy = true;
    final l = context.appLocalizations;
    try {
      final items = await widget.systemPicker!.pick();
      if (!mounted || items.isEmpty) return;
      if ({..._picked, ...items.keys}.length > widget.limit) {
        dialogs.showBanner(
          l.harmonyApplicationLimit(widget.limit),
          level: BannerLevel.warning,
        );
        return;
      }
      setState(() {
        _labels.addAll(items);
        _fromSystem.addAll(items.keys);
        _picked.addAll(items.keys);
        _names = {..._names, ...items.keys}.toList()..sort();
        _filter();
      });
    } catch (_) {
      if (mounted) {
        dialogs.showBanner(l.harmonyPickerFailed, level: BannerLevel.warning);
      }
    } finally {
      _busy = false;
    }
  }

  Future<void> _paste() async {
    if (_busy || _loading) return;
    _busy = true;
    final l = context.appLocalizations;
    try {
      final matcher = HarmonyAppMatcher(_common, harmonyCatalog.value, _labels);
      final raw = await dialogs.showCommonDialog<String>(
        child: InputDialog(
          title: l.harmonyBatch,
          value: '',
          hintText: l.harmonyBatchHint,
          keyboardType: TextInputType.multiline,
          selectAll: true,
          maxLength: 32768,
          autovalidateMode: AutovalidateMode.disabled,
          validator: (value) {
            final result = matcher.match(value ?? '');
            if (result.unknown case final String item) {
              return l.harmonyBatchUnknown(item.characters.take(48).toString());
            }
            if (result.bundles.isEmpty) return l.harmonyBatchHint;
            if ({..._picked, ...result.bundles}.length > widget.limit) {
              return l.harmonyApplicationLimit(widget.limit);
            }
            return null;
          },
        ),
      );
      if (!mounted || raw == null) return;
      final items = matcher.match(raw).bundles;
      setState(() {
        _pasted.addAll(items);
        _picked.addAll(items);
        _names = {..._names, ...items}.toList()..sort();
        _filter();
      });
    } finally {
      _busy = false;
    }
  }

  Future<void> _import({bool clear = false}) async {
    if (_busy || _loading) return;
    _busy = true;
    final l = context.appLocalizations;
    try {
      if (clear) {
        await _replace(const {});
        return;
      }
      final pending = await HarmonyHost.channel.invokeMethod<String>(
        'takeCatalog',
      );
      if (!mounted) return;
      if (pending != null && pending.isNotEmpty) {
        final raw = utf8.decode(base64Decode(pending));
        final owner = await HarmonyHost.field<String>('catalogOwner');
        final apps = await compute(_parseCatalog, (raw, owner));
        if (mounted) await _replace(harmonyCatalog.withSavedIcons(apps));
        return;
      }
      final data = await picker.harmonyBundleFile();
      if (data == null || !mounted) return;
      final items = harmonyBundleList(utf8.decode(data));
      if (items.isEmpty) throw const FormatException();
      if (!mounted) return;
      setState(() {
        _imported.addAll(items);
        _names = {..._names, ..._imported}.toList()..sort();
        _filter();
      });
    } catch (_) {
      if (mounted) {
        dialogs.showBanner(l.harmonyImportHint, level: BannerLevel.warning);
      }
    } finally {
      _busy = false;
    }
  }

  @override
  void initState() {
    super.initState();
    harmonyCatalog.addListener(_catalogChanged);
    _watchExpiry();
    unawaited(_loadCommon());
    unawaited(_refresh());
  }

  @override
  void dispose() {
    harmonyCatalog.removeListener(_catalogChanged);
    _expiry?.cancel();
    super.dispose();
  }

  void _watchExpiry() {
    _expiry?.cancel();
    final now = harmonyCatalogTime;
    final apps = harmonyCatalog.value.values;
    _sharedUids = harmonyUidConflicts(apps);
    int? next;
    for (final app in apps) {
      final expires = app.checkedAt + harmonyUidLifetime;
      if (app.current(now) && (next == null || expires < next)) next = expires;
    }
    if (next != null) {
      _expiry = Timer(Duration(seconds: next - now), _catalogChanged);
    }
  }

  void _catalogChanged() {
    _watchExpiry();
    setState(() {
      _detected = {};
      _rebuildNames();
    });
  }

  void _rebuildNames() {
    _names = {
      ...harmonyCatalog.value.keys,
      ..._imported,
      ..._pasted,
      ..._fromSystem,
      ...widget.initial,
      ..._picked,
      ..._detected,
    }.toList()..sort();
    _filter();
  }

  Future<void> _loadCommon() async {
    try {
      final snapshot = widget.directory != null || system.isHarmony
          ? await (widget.directory ?? harmonyAppDirectory).load()
          : await HarmonyDirectorySnapshot.builtin();
      if (!mounted) return;
      setState(() {
        _directory = snapshot;
        _filter();
      });
    } catch (_) {
      // A missing optional asset must not block device and file selection.
    }
  }

  Future<void> _updateCommon() async {
    if (_updating || _busy) return;
    setState(() => _updating = true);
    try {
      final next = await (widget.directory ?? harmonyAppDirectory).update();
      if (!mounted) return;
      final changed = next.version != _directory?.version;
      setState(() {
        _directory = next;
        _filter();
      });
      final l = context.appLocalizations;
      dialogs.showBanner(
        changed ? l.harmonyDirectoryDone : l.harmonyDirectoryCurrent,
      );
    } catch (_) {
      if (mounted) {
        dialogs.showBanner(
          context.appLocalizations.harmonyDirectoryFailed,
          level: BannerLevel.warning,
        );
      }
    } finally {
      if (mounted) setState(() => _updating = false);
    }
  }

  Future<void> _refresh() async {
    if (_loading) return;
    setState(() => _loading = true);
    var detected = const <String>[];
    try {
      if (system.isHarmony) {
        await harmonyCatalog.load();
        final labels = await harmonyAppLabels.load();
        for (final bundle in widget.initial) {
          final label = labels[bundle];
          if (label != null) _labels.putIfAbsent(bundle, () => label);
        }
      }
      _canPick = await widget.systemPicker?.available() ?? false;
      if (!mounted) return;
      final apps = await widget.load().timeout(const Duration(seconds: 3));
      if (!mounted) return;
      _hidden = apps.hidden;
      detected = apps.names;
      _failed = false;
    } catch (_) {
      _failed = true;
    } finally {
      _detected = detected.where(harmonyBundleValid).toSet();
      _rebuildNames();
      if (mounted) setState(() => _loading = false);
    }
  }

  String _source(AppLocalizations l, String name, HarmonyApp? app) {
    if (app != null) {
      if (_sharedUids.contains(app.uid)) return l.harmonyUidConflict;
      if (!app.current(harmonyCatalogTime)) return l.harmonyUidExpired;
    }
    if (_fromSystem.contains(name)) return l.harmonySystemNow;
    if (app != null) return l.harmonyHdc;
    if (_labels.containsKey(name)) return l.harmonySystemSaved;
    if (_detected.contains(name)) return l.harmonyObserved;
    if (_pasted.contains(name)) return l.harmonyPasted;
    if (_imported.contains(name)) return l.harmonyImported;
    if (_common.containsKey(name)) {
      return _directory!.bundled ? l.harmonyBuiltin : l.harmonyDirectoryOnline;
    }
    return l.harmonySaved;
  }

  @override
  Widget build(BuildContext context) {
    final l = context.appLocalizations;
    final catalog = harmonyCatalog.value;
    final names = _visible;
    final chinese = l.localeName.startsWith('zh');
    final showSources = !_showCommon && !_selectedOnly;
    final headers = <Widget>[
      if (_canPick && showSources)
        ListItem(
          title: Text(l.harmonySystemPicker),
          subtitle: Text(l.harmonySystemPickerHint),
          trailing: const GlyphIcon(AppGlyphs.add),
          onTap: _choose,
        ),
      if (!_selectedOnly && _common.isNotEmpty)
        ListItem(
          title: Text(l.harmonyCommonApps),
          subtitle: Text(l.harmonyCommonHint),
          trailing: GlyphIcon(
            _showCommon ? AppGlyphs.chevronUp : AppGlyphs.chevronDown,
          ),
          onTap: () => setState(() {
            _showCommon = !_showCommon;
            _filter();
          }),
        ),
      if (_showCommon && !_selectedOnly) ...[
        ListItem(
          title: Text(l.harmonyDirectoryUpdate),
          subtitle: Text(
            l.harmonyDirectoryVersion(_directory!.version, _common.length),
          ),
          trailing: _updating
              ? Text(l.loading)
              : const GlyphIcon(AppGlyphs.sync),
          onTap: _updating ? null : _updateCommon,
        ),
        ListItem<HarmonyAppCategory>.options(
          title: Text(l.harmonyCategory),
          options: HarmonyAppCategory.values,
          value: _category,
          textBuilder: (value) => switch (value) {
            HarmonyAppCategory.all => l.connectionsAll,
            HarmonyAppCategory.social => l.harmonySocial,
            HarmonyAppCategory.browser => l.harmonyBrowser,
            HarmonyAppCategory.media => l.harmonyMedia,
            HarmonyAppCategory.travel => l.harmonyTravel,
            HarmonyAppCategory.shopping => l.harmonyShopping,
            HarmonyAppCategory.finance => l.harmonyFinance,
            HarmonyAppCategory.work => l.harmonyWork,
            HarmonyAppCategory.games => l.harmonyGames,
            HarmonyAppCategory.tools => l.harmonyTools,
          },
          onChanged: (value) => setState(() {
            _category = value;
            _filter();
          }),
        ),
      ],
      if (showSources) ...[
        ListItem(
          title: Text(l.harmonyBatch),
          trailing: const GlyphIcon(AppGlyphs.paste),
          onTap: _paste,
        ),
        ListItem(
          title: Text(l.importFile),
          subtitle: Text(l.harmonyImportHint),
          trailing: const GlyphIcon(AppGlyphs.appsList),
          onTap: _import,
        ),
      ],
      ListItem.toggle(
        title: Text(l.harmonySelectedOnly),
        subtitle: Text(l.accessControlSelectedCount(_picked.length)),
        value: _selectedOnly,
        onChanged: (value) => setState(() {
          _selectedOnly = value;
          _filter();
        }),
      ),
      if (_failed && showSources)
        ListItem(title: Text(l.retry), onTap: _refresh)
      else if (names.isEmpty)
        ListItem(title: Text(l.noData)),
      if (_hidden > 0 && showSources)
        ListItem(title: Text(l.harmonyHiddenApps(_hidden))),
      if (catalog.isNotEmpty && showSources)
        ListItem(
          title: Text(l.harmonyCatalog),
          subtitle: Text(l.harmonyIconHint),
          trailing: Text(l.delete),
          onTap: () => _import(clear: true),
        ),
    ];
    final all = names.isNotEmpty && _picked.containsAll(names);
    final select = IconButtonData(
      glyph: all ? AppGlyphs.deselect : AppGlyphs.selectAll,
      tooltip: all ? l.cancelSelectAll : l.selectAll,
      onPressed: names.isEmpty
          ? null
          : () => setState(() {
              if (all) {
                _picked.removeAll(names);
              } else if (names.length > widget.limit ||
                  {..._picked, ...names}.length > widget.limit) {
                dialogs.showBanner(
                  l.harmonyApplicationLimit(widget.limit),
                  level: BannerLevel.warning,
                );
              } else {
                _picked.addAll(names);
              }
            }),
    );
    return Scaffold(
      title: l.harmonyDetectedApps,
      isLoading: _loading,
      searchState: AppBarSearchState(onSearch: _search),
      searchInBar: true,
      searchActions: [if (showSources) select],
      iconActions: [
        if (showSources)
          IconButtonData(
            glyph: AppGlyphs.sync,
            tooltip: l.update,
            onPressed: _loading ? null : _refresh,
          ),
        if (showSources) select,
      ],
      confirmationAction: IconButtonData(
        glyph: AppGlyphs.check,
        tooltip: l.save,
        onPressed: () => Navigator.of(context).pop((
          bundles: _picked.toList(),
          labels: {
            for (final key in _picked)
              if (_labels[key] case final String label) key: label,
          },
        )),
      ),
      body: Builder(
        builder: (context) => PrismListView(
          padding: context.listInsets.page().copyWith(
            top: context.contentTopPadding,
            bottom: 32 + context.bottomInset,
          ),
          itemCount: names.length + headers.length,
          itemBuilder: (context, row) {
            if (row < headers.length) return headers[row];
            final name = names[row - headers.length];
            final app = catalog[name];
            final common = _common[name];
            final label =
                app?.label ??
                _labels[name] ??
                (chinese ? common?.zh : common?.en) ??
                name;
            final icon = HarmonyAppIcon(
              bundle: name,
              size: 44,
              label: label == name ? null : label,
            );
            return ListItem.checkbox(
              key: ValueKey(name),
              leading: app == null || name == HarmonyHost.bundle
                  ? icon
                  : Semantics(
                      label: l.icon,
                      button: true,
                      child: GestureDetector(
                        onTap: () => _icon(name),
                        child: icon,
                      ),
                    ),
              title: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis),
              subtitle: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (label != name)
                    Text(name, maxLines: 1, overflow: TextOverflow.ellipsis),
                  Text(_source(l, name, app)),
                ],
              ),
              value: _picked.contains(name),
              onChanged: (checked) => setState(() {
                if (checked == true && _picked.length >= widget.limit) {
                  dialogs.showBanner(
                    l.harmonyApplicationLimit(widget.limit),
                    level: BannerLevel.warning,
                  );
                } else if (checked == true) {
                  _picked.add(name);
                } else {
                  _picked.remove(name);
                  if (_selectedOnly) _filter();
                }
              }),
            );
          },
        ),
      ),
    );
  }
}
