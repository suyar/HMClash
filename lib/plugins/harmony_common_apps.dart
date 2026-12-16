import 'dart:convert';

import 'package:fl_clash/plugins/harmony_catalog.dart';
import 'package:flutter/services.dart';

enum HarmonyAppCategory {
  all,
  social,
  browser,
  media,
  travel,
  shopping,
  finance,
  work,
  games,
  tools,
}

class HarmonyCommonApp {
  HarmonyCommonApp(this.zh, this.en, String aliases, this.category)
    : aliases = aliases.toLowerCase().split(' '),
      _keywords = '$zh $en $aliases'.toLowerCase();

  final String zh;
  final String en;
  final List<String> aliases;
  final HarmonyAppCategory category;
  final String _keywords;

  bool matches(String query) => _keywords.contains(query);

  static Future<Map<String, HarmonyCommonApp>> load() async {
    final raw = await rootBundle.loadString(
      'assets/data/harmony_apps.json',
      cache: false,
    );
    return parse(jsonDecode(raw));
  }

  static Map<String, HarmonyCommonApp> parse(Object? rows) {
    if (rows is! List || rows.isEmpty || rows.length > 1000) {
      throw const FormatException('Invalid app count');
    }
    final invalid = RegExp(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]');
    bool valid(String text, [int limit = 128]) =>
        text.isNotEmpty &&
        text.length <= limit &&
        text == text.trim() &&
        !invalid.hasMatch(text);
    final apps = <String, HarmonyCommonApp>{};
    for (final item in rows) {
      if (item is! Map || item.length != 5) throw const FormatException();
      if (item
          case {
            'bundle': final String bundle,
            'zh': final String zh,
            'en': final String en,
            'aliases': final String aliases,
            'category': final String category,
          }
          when harmonyBundleValid(bundle) &&
              !apps.containsKey(bundle) &&
              valid(zh) &&
              valid(en) &&
              valid(aliases, 256) &&
              category != 'all' &&
              HarmonyAppCategory.values.asNameMap().containsKey(category)) {
        apps[bundle] = HarmonyCommonApp(
          zh,
          en,
          aliases,
          HarmonyAppCategory.values.byName(category),
        );
      } else {
        throw const FormatException('Invalid HarmonyOS app entry');
      }
    }
    return apps;
  }
}

class HarmonyAppMatcher {
  HarmonyAppMatcher(
    Map<String, HarmonyCommonApp> common,
    Map<String, HarmonyApp> catalog,
    Map<String, String> labels,
  ) {
    for (final entry in common.entries) {
      final app = entry.value;
      for (final name in [app.zh, app.en, ...app.aliases]) {
        _add(name, entry.key);
      }
    }
    for (final app in catalog.values) {
      _add(app.label, app.bundle);
    }
    labels.forEach((bundle, label) => _add(label, bundle));
  }

  final _names = <String, Set<String>>{};
  final _bundles = <String>{};

  void _add(String name, String bundle) {
    _bundles.add(bundle);
    (_names[name.trim().toLowerCase()] ??= {}).add(bundle);
  }

  ({Set<String> bundles, String? unknown}) match(String text) {
    final bundles = <String>{};
    for (final part in text.split(RegExp(r'[\r\n\t,;\uFF0C\uFF1B\u3001]+'))) {
      final item = part.trim();
      if (item.isEmpty) continue;
      final matches = _names[item.toLowerCase()];
      if (_bundles.contains(item)) {
        bundles.add(item);
      } else if (matches != null && matches.length == 1) {
        bundles.add(matches.single);
      } else if (matches == null && harmonyBundleValid(item)) {
        bundles.add(item);
      } else {
        return (bundles: <String>{}, unknown: item);
      }
    }
    return (bundles: bundles, unknown: null);
  }
}
