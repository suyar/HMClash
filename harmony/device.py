"""Install and launch only the dedicated development bundle. Never uninstall."""
import argparse
import os
import re
import subprocess
import time
from pathlib import Path

from build import APP, check_hap
from release import LOCK

BUNDLE = 'com.follow.hmclash'
HDC = Path(os.environ['DEVECO_SDK_HOME']) / 'default/openharmony/toolchains/hdc.exe'


def hdc(*args):
    return subprocess.check_output([HDC, *args], timeout=120, text=True,
                                   encoding='utf8', errors='replace').strip()


def launch(require_ipc, geo_test=False, document_test=False, catalog_test=False):
    result = hdc('shell', 'aa start -b ' + BUNDLE + ' -a EntryAbility')
    if 'success' not in result.lower():
        raise RuntimeError(result)
    time.sleep(7)
    pid = hdc('shell', 'pidof ' + BUNDLE)
    if not re.fullmatch(r'\d+', pid):
        raise RuntimeError('Application did not stay alive')
    if catalog_test:
        for _ in range(30):
            messages = hdc('shell', f'hilog -x -P {pid} | grep -F "HMClash Catalog test"')
            if 'HMClash Catalog test FAIL' in messages:
                break
            if 'HMClash Catalog test PASS' in messages:
                print('Catalog validation, fallback and cleanup passed. Restore the normal HAP.')
                return
            time.sleep(1)
        raise RuntimeError('Isolated catalog test did not pass')
    if geo_test or document_test:
        suite = 'WebDAV+Documents' if document_test else 'WebDAV'
        if document_test:
            print('Cancel save, save the ZIP locally, cancel open, then select that ZIP.', flush=True)
        for _ in range(180 if document_test else 30):
            messages = hdc('shell', f'hilog -x -P {pid} | grep -F "HMClash Geo test"')
            if 'HMClash Geo test FAIL' in messages:
                break
            if 'HMClash Geo test PASS' in messages:
                if f'HMClash Geo test PASS [{suite}]' not in messages:
                    raise RuntimeError('Test mode does not match the installed HAP')
                print(f'Subscription, Geo, backup and {suite} passed. Restore the normal HAP.')
                return
            time.sleep(1)
        raise RuntimeError('Isolated subscription, Geo or backup test did not pass')
    for _ in range(18):
        messages = hdc('shell', f'hilog -x -P {pid} | grep -F "HMClash:"')
        if 'Navigator ready, Core probe passed' in messages or hdc('shell', 'pidof ' + BUNDLE) != pid:
            break
        time.sleep(1)
    if 'Navigator ready, Core probe passed' not in messages:
        raise RuntimeError('Navigation or Core response probe did not pass')
    if require_ipc and 'VPN IPC probe passed' not in messages:
        raise RuntimeError('Unix socket probe not observed')
    if re.search(r'HMClash: (Flutter|Bootstrap) ', messages) or hdc('shell', 'pidof ' + BUNDLE) != pid:
        raise RuntimeError('A startup exception was reported')
    print('Navigator present, four Core replies matched, process still alive')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--launch-only', action='store_true')
    parser.add_argument('--release', action='store_true')
    parser.add_argument('--app-picker', action='store_true')
    check = parser.add_mutually_exclusive_group()
    check.add_argument('--require-ipc', action='store_true')
    check.add_argument('--geo-test', action='store_true')
    check.add_argument('--catalog-test', action='store_true')
    check.add_argument('--document-test', action='store_true')
    args = parser.parse_args()
    if args.release and (args.geo_test or args.document_test or args.catalog_test):
        parser.error('Run isolated data tests with a test build')
    if LOCK['bundle'] != BUNDLE:
        raise ValueError('Unexpected bundle')
    targets = hdc('list', 'targets').splitlines()
    if len(targets) != 1 or targets[0] == '[Empty]':
        raise RuntimeError('Expected one connected HarmonyOS device')
    hap = APP / 'ohos/entry/build/default/outputs/default/entry-default-signed.hap'
    check_hap(hap, release=args.release, app_picker=args.app_picker)
    for flag in ['const.product.model', 'const.ohos.apiversion']:
        print(flag, hdc('shell', 'param get ' + flag))
    if not args.launch_only:
        installed = hdc('install', '-r', str(hap))
        if 'success' not in installed.lower():
            raise RuntimeError(installed)
        print('In-place installation completed')
    launch(args.require_ipc, args.geo_test, args.document_test, args.catalog_test)


if __name__ == '__main__':
    main()
