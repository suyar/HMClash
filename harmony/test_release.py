import json
from pathlib import Path
import tempfile
import unittest

from concord_build import dns_handoff
from platform_check import check_isolation, check_payload, check_source
from release import LOCK, ROOT, review_queue
from stage import APP_PICKER_PERMISSION, branded_locale, entry_manifest, remove_previous_aot
from traffic import verify_trial
from upgrade import assess


class PlatformTest(unittest.TestCase):
    def test_rebuild_only_removes_previous_flutter_output(self):
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory)
            staged = app / 'ohos/entry/libs/arm64-v8a/libapp.so'
            output = app / 'build/ohos/intermediates/flutter/defaultRelease/arm64-v8a/app.so'
            remove_previous_aot(app)
            staged.parent.mkdir(parents=True)
            staged.write_bytes(b'old')
            output.parent.mkdir(parents=True)
            for data in (None, b'new'):
                if data:
                    output.write_bytes(data)
                with self.assertRaisesRegex(ValueError, 'Flutter AOT'):
                    remove_previous_aot(app)
                self.assertEqual(staged.read_bytes(), b'old')
            output.write_bytes(b'old')
            remove_previous_aot(app)
            self.assertFalse(staged.exists())
            self.assertEqual(output.read_bytes(), b'old')

    def test_current_sources(self):
        check_isolation(ROOT)

    def test_platform_boundaries(self):
        for path, source in [
            ('lib/platform/contracts/run.dart', "export '../../plugins/service.dart';"),
            ('lib/platform/harmony/network/events.dart', "import '../../android/session.dart';"),
            ('lib/platform/harmony/bridge/channel.dart', "import 'package:fl_clash/core/controller.dart';"),
            ('lib/core/controller.dart', "import '../plugins/harmony_service.dart';"),
            ('lib/core/lib.dart', "import 'stub.dart' if (dart.library.io) '../plugins/service.dart';"),
            ('lib/providers/actions/harmony_run.dart', 'class _HarmonyRun extends _DesktopRun {}'),
            ('lib/providers/state/system.dart', 'if (system.isHarmony) return null;'),
            ('lib/providers/usage.dart', "import '../plugins/harmony_catalog.dart';"),
            ('lib/bootstrap.dart', "import 'platform/harmony/providers.dart';\n// if (system.isHarmony) ...harmonyOverrides()"),
            ('lib/bootstrap.dart', "import 'platform/harmony/providers.dart';\nfinal overrides = [...harmonyOverrides()];"),
        ]:
            with self.subTest(path=path), self.assertRaises(ValueError):
                check_source(path, source)
        check_source('lib/platform/contracts/contract.dart', "// import '../../plugins/app.dart';")
        self.assertIn('high', assess(['lib/platform/contracts/run.dart'], False, False, False))

    def test_bridge_cycle_and_indirect_service_dependency(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            bridge = root / 'lib/platform/harmony/bridge'
            bridge.mkdir(parents=True)
            (bridge / 'a.dart').write_text("export 'b.dart';")
            (bridge / 'b.dart').write_text("import 'a.dart';")
            with self.assertRaisesRegex(ValueError, 'Platform cycle'):
                check_isolation(root)
            (bridge / 'b.dart').write_text("import '../../../common/boot_record.dart';")
            common = root / 'lib/common'
            common.mkdir()
            (common / 'boot_record.dart').write_text("export '../plugins/harmony_service.dart';")
            with self.assertRaisesRegex(ValueError, 'Platform dependency'):
                check_isolation(root)

    def test_android_entry_points(self):
        for source in ["import 'package:fl_clash/plugins/service.dart';",
                       "import 'service.dart';", 'app?.getPackages()', 'app!.getPackageLabel(id)',
                       'app?.requestInstalledAppsPermission()', 'app?.setBootRestore(true)',
                       'AndroidManager(child: view)', 'App().initShortcuts()',
                       'ref.watch(androidServiceViewProvider)',
                       "const MethodChannel('$packageName/service')"]:
            with self.subTest(source=source), self.assertRaises(ValueError):
                check_source('lib/manager/harmony_manager.dart', source)
        check_source('lib/plugins/harmony.dart', "const MethodChannel('flclash/harmony')")
        with self.assertRaises(ValueError):
            check_source('lib/providers/actions/usage.dart', 'return Service();')

    def test_packaged_content(self):
        check_payload(['libs/arm64-v8a/libapp.so'], [{'name': 'ohos.permission.INTERNET'}])
        for path in ['classes.dex', 'assets/old.APK', 'AndroidManifest.xml', 'lib/test.aar']:
            with self.subTest(path=path), self.assertRaises(ValueError):
                check_payload([path], [])
        with self.assertRaises(ValueError):
            check_payload([], [{'name': 'android.permission.INTERNET'}])


class ReviewTest(unittest.TestCase):
    def test_dns_handoff_follows_engine_lifecycle(self):
        source = (ROOT / 'concord/crates/engine/src/engine/reconcile.rs').read_text('utf8')
        patched = dns_handoff(source)
        start = patched.split('async fn start_admitted(', 1)[1].split('pub async fn stop_listeners(', 1)[0]
        stop = patched.split('async fn stop_admitted(', 1)[1].split('pub(super) fn start_ntp(', 1)[0]
        self.assertLess(start.index('self.sync_dns_server(applied, &runtime).await;'),
                        start.index('self.reconcile_listeners(applied).await;'))
        self.assertIn('if std::env::var_os("HM_VPN_CORE").is_none()', stop)
        self.assertIn('self.dns_server.lock().await.take()', stop)
        self.assertLess(stop.index('stopped.stop().await;'), stop.index('self.faults.set_dns(None);'))
        self.assertLess(stop.index('self.faults.set_dns(None);'), stop.index('self.lifecycle_changed();'))
        with self.assertRaises(ValueError):
            dns_handoff(source.replace('self.set_running(false);', ''))

    def test_picker_permission_is_opt_in(self):
        source = (ROOT / 'ohos/entry/src/main/module.json5').read_bytes()
        enabled = json.loads(entry_manifest(source, True))
        permissions = enabled['module']['requestPermissions']
        self.assertEqual(permissions.pop(), {'name': APP_PICKER_PERMISSION})
        self.assertEqual(enabled, json.loads(source))
        self.assertEqual(entry_manifest(source, False), source)

    def test_concord_toolchain_and_ipc_probe(self):
        tsnet = ROOT / 'concord/crates/tsnet/go'
        self.assertIn('toolchain ' + LOCK['goVersion'], (tsnet / 'go.mod').read_text().splitlines())
        abi, = [line.split()[-1] for line in (tsnet / 'cts.h').read_text(encoding='utf8').splitlines()
                if line.startswith('#define CTS_ABI_VERSION ')]
        probe = (ROOT / 'lib/plugins/harmony_vpn.dart').read_text(encoding='utf8')
        self.assertIn('version() != ' + abi + ')', probe)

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

    def test_shortcuts_target_this_release(self):
        entry = ROOT / 'ohos/entry/src/main'
        module = json.loads((entry / 'module.json5').read_text(encoding='utf8'))['module']
        ability = module['abilities'][0]
        self.assertIn({'name': 'ohos.ability.shortcuts', 'resource': '$profile:shortcuts'}, ability['metadata'])
        resources = entry / 'resources'
        paths = json.loads((resources / 'base/profile/shortcuts.json').read_text(encoding='utf8'))
        self.assertEqual([item['shortcutId'] for item in paths['shortcuts']], ['start', 'stop', 'toggle'])
        for item in paths['shortcuts']:
            self.assertEqual(item['wants'], [{
                'bundleName': LOCK['bundle'], 'abilityName': ability['name'],
                'parameters': {'hmControl': item['shortcutId']},
            }])
            icon = item['icon'].removeprefix('$media:')
            self.assertTrue((resources / f'base/media/{icon}.svg').is_file())
            for source in resources.glob('*/element/string.json'):
                strings = json.loads(source.read_text(encoding='utf8'))['string']
                self.assertIn(item['label'], {'$string:' + row['name'] for row in strings})

    def test_geo_files_match_flutter_and_core_defaults(self):
        base = 'https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/'
        flutter = (ROOT / 'lib/models/clash_config.dart').read_text(encoding='utf8')
        core = (ROOT / 'concord/crates/config/src/keys.rs').read_text(encoding='utf8')
        files = LOCK['geo']['files']
        self.assertEqual({key: source['name'] for key, source in files.items()}, {
            'GEOIP.dat': 'geoip.dat', 'GEOSITE.dat': 'geosite.dat',
            'GEOIP.metadb': 'geoip.metadb', 'ASN.mmdb': 'GeoLite2-ASN.mmdb',
        })
        for source in files.values():
            if source['name'] != 'geoip.dat':
                self.assertIn(base + source['name'], flutter)
                self.assertIn('{base}/' + source['name'], core)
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

    def test_persistent_host(self):
        log = self.trial('DIRECT', 'HTTP 200').replace('extension created', 'interface created')
        log = log.replace('extension destroyed', 'interface released')
        verify_trial(log, 'DIRECT')
        with self.assertRaises(ValueError):
            verify_trial(log.replace('interface released', 'extension destroyed'), 'DIRECT')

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
