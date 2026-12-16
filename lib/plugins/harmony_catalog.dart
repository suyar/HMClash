import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:fl_clash/common/file.dart';
import 'package:fl_clash/plugins/harmony.dart';
import 'package:flutter/foundation.dart';

final _bundle = RegExp(r'^[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+$');
final _control = RegExp(r'[\x00-\x1F\x7F\u202A-\u202E\u2066-\u2069]');

bool harmonyBundleValid(String name) =>
    name.length <= 128 && _bundle.hasMatch(name);

Map<String, String> harmonyAppNames(Map<Object?, Object?> entries) {
  final names = <String, String>{};
  for (final entry in entries.entries) {
    final name = entry.key;
    final label = entry.value;
    if (name is! String || !harmonyBundleValid(name)) continue;
    names[name] =
        label is String &&
            label.trim().isNotEmpty &&
            label.length <= 160 &&
            !_control.hasMatch(label)
        ? label.trim()
        : name;
  }
  return names;
}

class HarmonySystemPicker {
  const HarmonySystemPicker();

  Future<bool> available() async {
    try {
      return await HarmonyHost.channel.invokeMethod<bool>('canPickApps') ??
          false;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, String>> pick() async {
    final data = await HarmonyHost.channel.invokeMapMethod<String, String>(
      'pickApps',
    );
    return harmonyAppNames(data ?? const {});
  }
}

class HarmonyAppLabels {
  HarmonyAppLabels({this.file});
  final File? file;
  Future<void> _pending = Future.value();

  Future<File> _storage() async =>
      file ??
      File('${(await HarmonyHost.directory('files')).path}/hm-app-labels.json');

  Future<Map<String, String>> _read() async {
    try {
      final path = await _storage();
      if (await path.exists() && await path.length() <= 512 * 1024) {
        return harmonyAppNames(
          jsonDecode(await path.readAsString()) as Map<String, dynamic>,
        );
      }
    } catch (_) {
      return {};
    }
    return {};
  }

  Future<Map<String, String>> load() => _pending.then((_) => _read());

  Future<void> save(Set<String> keep, Map<String, String> selected) {
    final task = _pending.then((_) async {
      final labels = await _read()
        ..addAll(harmonyAppNames(selected));
      labels.removeWhere((name, _) => !keep.contains(name));
      final path = await _storage();
      if (labels.isEmpty) {
        if (await path.exists()) await path.delete();
      } else {
        await path.writeAsStringAtomically(jsonEncode(labels));
      }
    });
    _pending = task.catchError((_) {});
    return task;
  }
}

final harmonyAppLabels = HarmonyAppLabels();

int get harmonyCatalogTime => DateTime.now().millisecondsSinceEpoch ~/ 1000;
const harmonyUidLifetime = 7 * 24 * 60 * 60;

class HarmonyApp {
  const HarmonyApp(
    this.bundle,
    this.label,
    this.uid, {
    this.icon,
    this.checkedAt = 0,
    this.installedAt = 0,
  });
  final String bundle;
  final String label;
  final int uid;
  final Uint8List? icon;
  final int checkedAt;
  final int installedAt;

  bool current(int now) =>
      checkedAt > 0 && checkedAt <= now && now - checkedAt < harmonyUidLifetime;

  bool sameInstallation(HarmonyApp other) =>
      uid == other.uid &&
      (installedAt == 0 ||
          other.installedAt == 0 ||
          installedAt == other.installedAt);

  HarmonyApp withIcon(Uint8List? image) => HarmonyApp(
    bundle,
    label,
    uid,
    icon: image,
    checkedAt: checkedAt,
    installedAt: installedAt,
  );

  Map<String, Object> toJson() => {
    'bundle': bundle,
    'label': label,
    'uid': uid,
    'checkedAt': checkedAt,
    'installedAt': installedAt,
    if (icon != null) 'icon': base64Encode(icon!),
  };
}

const harmonyCatalogHeader = 'HMClash-apps-v1';

Map<String, HarmonyApp> parseHarmonyCatalog(String text, String owner) {
  final lines = const LineSplitter().convert(text);
  if (lines.length < 2 || lines.first != '$harmonyCatalogHeader\t$owner') {
    throw const FormatException();
  }
  return _parseRows(lines.skip(1), harmonyCatalogTime, legacy: true);
}

Map<String, HarmonyApp> _parseRows(
  Iterable<String> rows,
  int checkedAt, {
  bool legacy = false,
}) {
  final apps = <String, HarmonyApp>{};
  for (final row in rows) {
    final fields = row.split('\t');
    if (fields.length != (legacy ? 3 : 4)) throw const FormatException();
    final installedAt = legacy ? 0 : int.tryParse(fields[3], radix: 10) ?? 0;
    if (!legacy && installedAt <= 0) throw const FormatException();
    final [raw, bundle, label, ...] = fields;
    final uid = int.tryParse(raw, radix: 10) ?? 0;
    if (uid <= 0 ||
        uid > 0x7fffffff ||
        !harmonyBundleValid(bundle) ||
        label.isEmpty ||
        label.length > 160 ||
        _control.hasMatch(label) ||
        apps.containsKey(bundle)) {
      throw const FormatException();
    }
    apps[bundle] = HarmonyApp(
      bundle,
      label,
      uid,
      checkedAt: checkedAt,
      installedAt: installedAt,
    );
  }
  return apps;
}

enum HarmonySyncMode { merge, full, remove }

class HarmonySyncBatch {
  const HarmonySyncBatch(this.mode, this.apps, this.removed);
  final HarmonySyncMode mode;
  final Map<String, HarmonyApp> apps;
  final Set<String> removed;
}

HarmonySyncBatch parseHarmonySync((String, String, int) input) {
  final (payload, owner, now) = input;
  if (payload.length > 126000) throw const FormatException();
  final lines = const LineSplitter().convert(
    utf8.decode(base64Decode(payload)),
  );
  if (lines.length < 2) throw const FormatException();
  final head = lines.first.split('\t');
  if (head.length != 4 ||
      head.first != 'HMClash-sync-v2' ||
      owner.isEmpty ||
      head[1] != owner) {
    throw const FormatException();
  }
  final stamp = int.parse(head[2], radix: 10);
  if (stamp <= 0 || stamp > now || now - stamp >= 180) {
    throw const FormatException();
  }
  final mode = HarmonySyncMode.values.asNameMap()[head[3]];
  if (mode == null) throw const FormatException();
  if (mode == HarmonySyncMode.remove) {
    final names = lines.skip(1).toSet();
    if (!names.every(harmonyBundleValid)) throw const FormatException();
    return HarmonySyncBatch(mode, const {}, names);
  }
  final apps = _parseRows(lines.skip(1), stamp);
  if (mode == HarmonySyncMode.full && !apps.containsKey(HarmonyHost.bundle)) {
    throw const FormatException();
  }
  return HarmonySyncBatch(mode, apps, const {});
}

typedef HarmonySyncResult = ({
  int added,
  int changed,
  int removed,
  int invalid,
});

Set<int> harmonyUidConflicts(Iterable<HarmonyApp> apps) {
  final seen = <int>{};
  return {
    for (final app in apps)
      if (!seen.add(app.uid)) app.uid,
  };
}

Map<String, HarmonyApp> _decode(String text) {
  final entries = jsonDecode(text) as List;
  return {
    for (final row in entries.cast<Map<String, dynamic>>())
      row['bundle'] as String: HarmonyApp(
        row['bundle'] as String,
        row['label'] as String,
        row['uid'] as int,
        checkedAt: row['checkedAt'] as int? ?? 0,
        installedAt: row['installedAt'] as int? ?? 0,
        icon: row['icon'] == null ? null : base64Decode(row['icon'] as String),
      ),
  };
}

Future<Uint8List> harmonyThumbnail(Uint8List data) async {
  final buffer = await ui.ImmutableBuffer.fromUint8List(data);
  try {
    final descriptor = await ui.ImageDescriptor.encoded(buffer);
    try {
      if (descriptor.width > 4096 || descriptor.height > 4096) {
        throw const FormatException();
      }
      final codec = await descriptor.instantiateCodec(
        targetWidth: 120,
        targetHeight: 120,
      );
      try {
        final image = (await codec.getNextFrame()).image;
        try {
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          if (png == null) throw const FormatException();
          return png.buffer.asUint8List();
        } finally {
          image.dispose();
        }
      } finally {
        codec.dispose();
      }
    } finally {
      descriptor.dispose();
    }
  } finally {
    buffer.dispose();
  }
}

class HarmonyCatalog extends ValueNotifier<Map<String, HarmonyApp>> {
  HarmonyCatalog({this.file}) : super(const {});
  final File? file;
  Future<void>? _load;

  Future<File> _storage() async =>
      file ??
      File('${(await HarmonyHost.directory('files')).path}/hm-apps-v1.json');

  Future<void> load() => _load ??= _read();

  Map<String, HarmonyApp> withSavedIcons(Map<String, HarmonyApp> apps) {
    return apps.map((name, app) {
      final saved = value[name];
      if (saved == null || saved.icon == null || !saved.sameInstallation(app)) {
        return MapEntry(name, app);
      }
      return MapEntry(name, app.withIcon(saved.icon));
    });
  }

  Future<void> _read() async {
    try {
      final source = await _storage();
      if (await source.exists() && await source.length() <= 2 * 1024 * 1024) {
        value = await compute(_decode, await source.readAsString());
      }
    } catch (_) {
      value = const {};
    }
  }

  Future<void> _writes = Future.value();

  Future<T> _write<T>(Future<T> Function() action) {
    final task = _writes.then((_) async {
      await load();
      return action();
    });
    _writes = task.then<void>((_) {}, onError: (Object _) {});
    return task;
  }

  Future<void> replace(
    Map<String, HarmonyApp> apps, {
    Map<String, HarmonyApp>? expected,
  }) => _write(() {
    if (expected != null && !identical(value, expected)) {
      throw StateError('Catalog changed during edit');
    }
    return _save(apps);
  });

  Future<HarmonySyncResult> sync(HarmonySyncBatch batch) => _write(() async {
    final previous = value;
    final next = batch.mode == HarmonySyncMode.full
        ? <String, HarmonyApp>{}
        : {...previous};
    var added = 0;
    var changed = 0;
    for (final entry in withSavedIcons(batch.apps).entries) {
      final old = previous[entry.key];
      if (old == null) {
        added++;
      } else {
        if (entry.value.checkedAt < old.checkedAt &&
            old.checkedAt <= harmonyCatalogTime) {
          throw const FormatException();
        }
        if (old.label != entry.value.label ||
            !old.sameInstallation(entry.value)) {
          changed++;
        }
      }
      next[entry.key] = entry.value;
    }
    for (final name in batch.removed) {
      next.remove(name);
    }
    final shared = harmonyUidConflicts(next.values);
    final now = harmonyCatalogTime;
    final invalid = next.values
        .where((app) => !app.current(now) || shared.contains(app.uid))
        .length;
    final removed = previous.keys
        .where((name) => !next.containsKey(name))
        .length;
    await _save(next);
    return (added: added, changed: changed, removed: removed, invalid: invalid);
  });

  Future<void> _save(Map<String, HarmonyApp> apps) async {
    final path = await _storage();
    final shared = harmonyUidConflicts(apps.values);
    if (shared.isNotEmpty) {
      // Dropping one of two conflicting rows must not revalidate the other.
      apps = apps.map(
        (name, app) => MapEntry(
          name,
          shared.contains(app.uid)
              ? HarmonyApp(
                  name,
                  app.label,
                  app.uid,
                  installedAt: app.installedAt,
                  icon: app.icon,
                )
              : app,
        ),
      );
    }
    if (apps.isEmpty) {
      if (await path.exists()) await path.delete();
    } else {
      final text = await compute(_encode, apps);
      await path.writeAsStringAtomically(text);
    }
    value = Map.unmodifiable(apps);
  }

  static String _encode(Map<String, HarmonyApp> apps) {
    final text = jsonEncode(apps.values.toList());
    if (utf8.encode(text).length > 2 * 1024 * 1024) {
      throw const FormatException();
    }
    return text;
  }
}

final harmonyCatalog = HarmonyCatalog();
