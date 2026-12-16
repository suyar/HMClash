import unittest
from unittest.mock import patch

import apps


class AppSyncTest(unittest.TestCase):
    token = '0123456789abcdef'

    def test_scoped_and_full_are_distinct(self):
        merge = apps.script(['com.example.one'] * 2, sync_id=self.token)
        self.assertEqual(merge.count('com.example.one'), 1)
        self.assertNotIn('bm dump -a', merge)
        self.assertIn('mode=merge', merge)
        self.assertIn('--ps hmSync ' + self.token, merge)
        full = apps.script([], include_all=True, sync_id=self.token)
        self.assertIn('mode=full', full)
        self.assertIn('bm dump -a', full)
        remove = apps.script(['com.example.one'], remove=True, sync_id=self.token)
        self.assertIn('mode=remove', remove)
        manual = apps.script(['com.example.one'])
        self.assertIn('mode=manual', manual)
        self.assertNotIn('--ps hmSync', manual)

    def test_scope_and_arguments_are_checked(self):
        for names in [[], ['com.a;echo'], ['a.b\n'], ['com.a', 'invalid']]:
            with self.assertRaises(ValueError):
                apps.script(names)
        for options in [dict(include_all=True), dict(remove=True), dict(sync_id='bad')]:
            with self.assertRaises(ValueError):
                apps.script(['com.example.one'], **options)

    def test_acknowledgement_is_bound_to_the_request(self):
        with patch.object(apps, 'hdc', side_effect=[
            'CatalogSync other:ok:8:8:8:8', 'CatalogSync ' + self.token + ':ok:1:2:3:0',
        ]), patch.object(apps.time, 'sleep'), patch('builtins.print') as output:
            apps.wait_for_sync(self.token)
            output.assert_called_once_with('Synced. Added 1, changed 2, removed 3, disabled mappings 0.')
        for status in ['failed', 'reload:0:0:0:1', '']:
            with patch.object(apps, 'hdc', return_value='CatalogSync ' + self.token + ':' + status), \
                    patch.object(apps.time, 'sleep'), patch('builtins.print'), self.assertRaises(RuntimeError):
                apps.wait_for_sync(self.token)


if __name__ == '__main__':
    unittest.main()
