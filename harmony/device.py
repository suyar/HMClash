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


def launch(require_ipc, geo_test=False):
    result = hdc('shell', 'aa start -b ' + BUNDLE + ' -a EntryAbility')
    if 'success' not in result.lower():
        raise RuntimeError(result)
    time.sleep(7)
    pid = hdc('shell', 'pidof ' + BUNDLE)
    if not re.fullmatch(r'\d+', pid):
        raise RuntimeError('Application did not stay alive')
    if geo_test:
        messages = hdc('shell', f'hilog -x -P {pid} | grep -F "HMClash Geo test"')
        if 'HMClash Geo test PASS' not in messages:
            raise RuntimeError('Geo recovery test did not pass')
        print('Geo recovery test passed. Restore the normal HAP after testing.')
        return
    messages = hdc('shell', f'hilog -x -P {pid} | grep -F "HMClash:"')
    if 'Navigator ready, Core probe passed' not in messages:
        raise RuntimeError('Navigation or Core response probe did not pass')
    if require_ipc and 'VPN IPC probe passed' not in messages:
        raise RuntimeError('Unix socket probe not observed')
    if re.search(r'HMClash: (Flutter|Bootstrap) ', messages):
        raise RuntimeError('A startup exception was reported')
    print('Navigator present, four Core replies matched, process alive at seven seconds')


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--launch-only', action='store_true')
    parser.add_argument('--release', action='store_true')
    check = parser.add_mutually_exclusive_group()
    check.add_argument('--require-ipc', action='store_true')
    check.add_argument('--geo-test', action='store_true')
    args = parser.parse_args()
    if LOCK['bundle'] != BUNDLE:
        raise ValueError('Unexpected bundle')
    targets = hdc('list', 'targets').splitlines()
    if len(targets) != 1 or targets[0] == '[Empty]':
        raise RuntimeError('Expected one connected HarmonyOS device')
    hap = APP / 'ohos/entry/build/default/outputs/default/entry-default-signed.hap'
    check_hap(hap, release=args.release)
    for flag in ['const.product.model', 'const.ohos.apiversion']:
        print(flag, hdc('shell', 'param get ' + flag))
    if not args.launch_only:
        installed = hdc('install', '-r', str(hap))
        if 'success' not in installed.lower():
            raise RuntimeError(installed)
        print('Isolated install completed')
    launch(args.require_ipc, args.geo_test)


if __name__ == '__main__':
    main()
