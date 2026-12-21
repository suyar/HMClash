"""Exercise real merge trees in disposable repositories without network access."""
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import patch

from release import upgrade_plan
from upgrade import git, plan, write_report


class UpgradeTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.repo = Path(tmp.name)
        self.git('init', '-q', '-b', 'ohos')
        self.git('config', 'user.name', 'Fixture')
        self.git('config', 'user.email', 'fixture@example.invalid')
        self.git('config', 'commit.gpgSign', 'false')
        self.git('config', 'core.autocrlf', 'false')
        self.shared = 'lib/core/controller.dart'
        self.put(self.shared, 'base')
        self.put('lib/database/old.dart', 'schema')
        self.put('remove.md', 'old')
        self.base = self.commit('base')

    def git(self, *args):
        return git(self.repo, *args)

    def put(self, name, text):
        path = self.repo / name
        path.parent.mkdir(exist_ok=True, parents=True)
        path.write_text(text, encoding='utf8')

    def commit(self, title):
        self.git('add', '-A')
        self.git('commit', '-q', '-m', title)
        return self.git('rev-parse', 'HEAD').strip()

    def preview(self, target):
        return plan(self.repo, self.base, target, 'v1.0.0')

    def test_current_and_invalid_baselines(self):
        result = self.preview(self.base)
        self.assertTrue(result['already_merged'])
        self.assertFalse(result['changes'] or result['blockers'])
        self.put('new.md', 'new')
        newer = self.commit('newer')
        with self.assertRaises(ValueError):
            plan(self.repo, newer, self.base, 'v1.0.0')

    def test_clean_merge_still_requires_schema_review(self):
        self.git('switch', '-q', '-c', 'incoming')
        self.git('mv', 'lib/database/old.dart', 'moved.dart')
        self.put('README.md', 'docs')
        self.put('lib/views/home.dart', 'view')
        target = self.commit('incoming')
        self.git('switch', '-q', 'ohos')
        self.put('harmony/local.dart', 'local')
        self.commit('local')
        report = self.preview(target)
        self.assertFalse(report['has_conflicts'] or report['blockers'])
        self.assertEqual(report['risk_counts'], dict(high=1, medium=1, low=1))
        self.assertEqual(report['changes'][0]['paths'], ['lib/database/old.dart', 'moved.dart'])
        self.assertTrue(report['checks'])

    def test_unmodified_upstream_provider_still_requires_adapter_review(self):
        self.git('switch', '-q', '-c', 'incoming')
        self.put('lib/providers/state/system.dart', 'vpn options')
        target = self.commit('incoming')
        self.git('switch', '-q', 'ohos')
        self.put('lib/platform/harmony/providers.dart', 'overrides')
        self.commit('local')
        report = self.preview(target)
        self.assertFalse(report['has_conflicts'] or report['overlap_count'])
        self.assertEqual(report['changes'][0]['risk'], 'high')
        self.assertTrue(any('harmony_providers_test.dart' in check for check in report['checks']))

    def test_overlap_alone_is_not_a_conflict(self):
        self.git('switch', '-q', '-c', 'incoming')
        self.put(self.shared, 'same')
        target = self.commit('incoming')
        self.git('switch', '-q', 'ohos')
        self.put(self.shared, 'same')
        self.commit('local')
        report = self.preview(target)
        self.assertEqual(report['overlap_count'], 1)
        self.assertFalse(report['has_conflicts'])
        self.assertEqual(report['changes'][0]['risk'], 'high')

    def test_external_gitlink_and_markdown_path(self):
        self.git('switch', '-q', '-c', 'incoming')
        self.git('update-index', '--add', '--cacheinfo', '160000', self.base, 'external')
        self.put('[x](test).dart', 'view')
        self.git('add', '--', ':(literal)[x](test).dart')
        self.git('commit', '-qm', 'new module')
        target = self.git('rev-parse', 'HEAD').strip()
        self.git('switch', '-q', 'ohos')
        report = self.preview(target)
        link = next(row for row in report['changes'] if row['submodule'])
        self.assertEqual(link['risk'], 'high')
        self.assertEqual(link['paths'], ['external'])
        self.git('switch', '-q', 'incoming')
        self.git('update-index', '--force-remove', 'external')
        self.git('update-index', '--add', '--cacheinfo', '160000', self.base, 'moved')
        self.git('commit', '-qm', 'rename module')
        moved = self.git('rev-parse', 'HEAD').strip()
        self.git('switch', '-q', 'ohos')
        self.git('merge', '-q', '--ff-only', target)
        renamed = plan(self.repo, target, moved, 'v1.1.0')['changes']
        self.assertEqual({p for row in renamed for p in row['paths']}, {'external', 'moved'})
        self.assertTrue(all(row['submodule'] and row['risk'] == 'high' for row in renamed))
        write_report(report, self.repo)
        self.assertNotIn('[x](test)', (self.repo / 'upgrade.md').read_text(encoding='utf8'))

    def test_failed_comparison_is_distinct_from_a_conflict(self):
        with patch('release.compare', side_effect=ValueError('offline')), patch('builtins.print'):
            with self.assertRaises(SystemExit) as error:
                upgrade_plan()
        self.assertEqual(error.exception.code, 3)

    def test_content_and_delete_conflicts_do_not_touch_checkout(self):
        self.git('switch', '-q', '-c', 'incoming')
        self.put(self.shared, 'upstream')
        self.git('rm', '-q', 'remove.md')
        target = self.commit('incoming')
        self.git('switch', '-q', 'ohos')
        self.put(self.shared, 'local')
        self.put('remove.md', 'local')
        self.commit('local')
        self.put('private.txt', 'staged')
        self.git('add', 'private.txt')
        self.put('private.txt', 'unstaged')
        self.put('untracked.txt', 'untracked')
        self.put('.gitattributes', '*.dart merge=union\n')

        def snapshot():
            return (self.git('show-ref'), self.git('ls-files', '-s'),
                    self.git('diff'), self.git('status', '--porcelain'))

        before = snapshot()
        report = self.preview(target)
        self.assertEqual(before, snapshot())
        self.assertFalse((self.repo / '.git/MERGE_HEAD').exists())
        self.assertTrue(report['has_conflicts'] and report['dirty'])
        self.assertEqual(set(report['conflicts']), {self.shared, 'remove.md'})
        self.assertGreaterEqual(len(report['details']), 2)
        output = self.repo / 'report'
        write_report(report, output)
        data = (output / 'upgrade.json').read_text(encoding='utf8')
        self.assertEqual(json.loads(data), report)
        self.assertIn(self.shared, (output / 'upgrade.md').read_text(encoding='utf8'))
        self.assertNotIn('private.txt', data)
        self.assertNotIn('untracked.txt', data)
        self.git('add', '.gitattributes')
        self.assertEqual(self.preview(target)['conflicts'], report['conflicts'])


if __name__ == '__main__':
    unittest.main()
