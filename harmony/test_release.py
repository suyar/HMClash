import json
import unittest

from release import LOCK, ROOT, review_queue
from stage import branded_locale
from traffic import verify_trial


class ReviewTest(unittest.TestCase):
    def test_harmony_identity(self):
        app_scope = ROOT / 'ohos/AppScope'
        entry = ROOT / 'ohos/entry/src/main'
        app = json.loads((app_scope / 'app.json5').read_text(encoding='utf8'))['app']
        self.assertEqual(app['bundleName'], LOCK['bundle'])
        self.assertEqual(app['icon'], '$media:layered_image')
        module = json.loads((entry / 'module.json5').read_text(encoding='utf8'))['module']
        self.assertEqual(module['abilities'][0]['icon'], app['icon'])
        for root in [app_scope, entry]:
            for source in (root / 'resources').glob('*/element/string.json'):
                labels = json.loads(source.read_text(encoding='utf8'))['string']
                name = 'app_name' if root == app_scope else 'EntryAbility_label'
                self.assertEqual(next(x['value'] for x in labels if x['name'] == name), LOCK['appName'])
        for source in (ROOT / 'arb').glob('intl_*.arb'):
            original = json.loads(source.read_text(encoding='utf8'))
            branded = json.loads(branded_locale(source))
            self.assertEqual(branded['geoSourceFollow'], original['geoSourceFollow'])
            self.assertNotIn('FlClash', branded['disclaimerDesc'])

    def test_geo_files_match_flutter_and_core_defaults(self):
        base = 'https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/'
        flutter = (ROOT / 'lib/models/clash_config.dart').read_text(encoding='utf8')
        core = (ROOT / 'core/Clash.Meta/config/config.go').read_text(encoding='utf8')
        files = LOCK['geo']['files']
        self.assertEqual({key: source['name'] for key, source in files.items()}, {
            'GEOIP.dat': 'geoip.dat', 'GEOSITE.dat': 'geosite.dat',
            'GEOIP.metadb': 'geoip.metadb', 'ASN.mmdb': 'GeoLite2-ASN.mmdb',
        })
        for source in files.values():
            self.assertIn(base + source['name'], flutter)
            self.assertIn(base + source['name'], core)
            self.assertRegex(source['sha256'], r'^[a-f0-9]{64}$')

    def test_previous_review_only_matches_identical_source(self):
        rows = [{'path': name, 'sha256': 'a'} for name in ['same', 'new', 'edited']]
        notes = {name: dict(sha256=sha, summary='checked', remaining='test')
                 for name, sha in [('same', 'a'), ('edited', 'b'), ('deleted', 'a')]}
        self.assertEqual([item[1] for item in review_queue(rows, notes)],
                         ['reviewed', 'pending', 'changed', 'removed'])


class TrafficTest(unittest.TestCase):
    def trial(self, policy, response):
        ext = ' 10 11 I A00000/com.follow.hmclash:vpn/HMClash: '
        ui = ' 12 12 I A00000/com.follow.hmclash/HMClash: '
        return '\n'.join([
            ext + 'VPN extension created', ext + 'VPN Core ready',
            ext + 'Probe route ' + policy, ext + 'Probe route ' + policy,
            ui + 'HTTPS probe mixed ' + response,
            ui + 'HTTPS probe system ' + response,
            ext + 'VPN extension destroyed',
        ])

    def test_both_routes(self):
        verify_trial(self.trial('DIRECT', 'HTTP 200'), 'DIRECT')
        verify_trial(self.trial('REJECT', 'TLS interrupted'), 'REJECT')

    def test_incomplete_or_inconsistent_evidence(self):
        good = self.trial('DIRECT', 'HTTP 200')
        for invalid in [good + '\n' + good.rsplit('\n', 1)[0],
                        good.replace('system', 'mixed'),
                        good.replace('12 12', '10 12'),
                        good.replace('DIRECT', 'REJECT', 1),
                        good.replace('HTTP 200', 'TLS interrupted')]:
            with self.subTest(invalid=invalid), self.assertRaises(ValueError):
                verify_trial(invalid, 'DIRECT')


if __name__ == '__main__':
    unittest.main()
