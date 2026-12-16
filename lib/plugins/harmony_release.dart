import 'package:fl_clash/common/release_version.dart';

const harmonyRepository = 'suyar/HMClash';
const flClashRepository = 'concord-net/FlClash';
const harmonyBuildTag = String.fromEnvironment('HARMONY_RELEASE_TAG');

final _tag = RegExp(
  r'^hmclash/(v\d+\.\d+\.\d+(?:-[\w.-]+)?(?:\+\d+)?)(?:-([a-zA-Z0-9.-]+))?$',
);

ReleaseVersion? harmonyVersion(String tag) {
  final match = _tag.firstMatch(tag);
  return match == null ? null : ReleaseVersion.tryParse(match[1]!);
}

bool harmonyUpdateAvailable(
  String tag,
  String packageVersion, {
  String installedTag = harmonyBuildTag,
}) {
  final remote = harmonyVersion(tag);
  if (remote == null) throw FormatException('Unexpected HMClash release', tag);
  final installed =
      harmonyVersion(installedTag) ?? ReleaseVersion.tryParse(packageVersion)!;
  final order = remote.compareTo(installed);
  if (order != 0) return order > 0;
  return _tag.firstMatch(tag)?[2] != null &&
      _tag.firstMatch(installedTag)?[2] == null;
}

Iterable<String> harmonyCandidates(
  Iterable<String> tags, {
  required bool stable,
}) {
  final versions = <String, ReleaseVersion>{};
  for (final tag in tags) {
    final version = harmonyVersion(tag);
    if (version == null || stable && version.isPrerelease) continue;
    versions[tag] = version;
  }
  return versions.keys.toList()..sort((a, b) {
    final order = versions[b]!.compareTo(versions[a]!);
    if (order != 0) return order;
    final aFix = _tag.firstMatch(a)?[2] != null;
    final bFix = _tag.firstMatch(b)?[2] != null;
    if (aFix != bFix) return aFix ? -1 : 1;
    return 0;
  });
}
