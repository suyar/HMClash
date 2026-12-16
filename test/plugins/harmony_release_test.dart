import 'package:fl_clash/plugins/harmony_release.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const base = 'hmclash/v0.9.5';
  const revision = '$base+2';
  const hotfix = '$revision-resume';

  test(
    'HMClash compares versions and same-version fixes without repeat prompts',
    () {
      bool newer(String tag, String installed) =>
          harmonyUpdateAvailable(tag, '0.9.5', installedTag: installed);
      expect(newer(revision, base), isTrue);
      expect(newer(hotfix, revision), isTrue);
      expect(newer(hotfix, hotfix), isFalse);
      expect(newer(revision, hotfix), isFalse);
      expect(newer('$base+10', hotfix), isTrue);
      expect(newer('hmclash/v0.9.6', hotfix), isTrue);
      expect(harmonyVersion('v0.9.9'), isNull);
      expect(harmonyVersion('hmclash/v0.9.5/other'), isNull);
    },
  );

  test('stable filters upstream and pre tags and selects the hotfix', () {
    final candidates = harmonyCandidates([
      'v9.0.0',
      'hmclash/v1.0.0-pre.1',
      base,
      revision,
      hotfix,
    ], stable: true);
    expect(candidates, [hotfix, revision, base]);
  });
}
