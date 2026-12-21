"""Build a development HAP with a pinned Flutter OH SDK and the DevEco NDK."""
import argparse
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import urllib.request
import zipfile

from prepare import BUILD, ROOT, prepare_bridge
from platform_check import check_payload
from concord_build import build_concord, rust_env
from release import LOCK, git, verify
from stage import APP, APP_PICKER_PERMISSION, NATIVE_LIBS, stage

SDK = BUILD / 'flutter'
LIBS = ROOT / 'ohos/entry/libs/arm64-v8a'
RUST_TARGET = 'aarch64-unknown-linux-ohos'


def run(*command, cwd=ROOT, env=None):
    subprocess.run(command, cwd=cwd, env=env, check=True)


def setup():
    verify()
    flutter = LOCK['flutter']
    if not SDK.exists():
        run('git', 'clone', '--depth', '1', '--branch', flutter['tag'], flutter['repository'], SDK)
    if git('rev-parse', 'HEAD', repo=SDK).decode().strip() != flutter['commit']:
        raise RuntimeError('Flutter OH revision mismatch')
    if not os.environ.get('DEVECO_SDK_HOME'):
        raise RuntimeError('Set DEVECO_SDK_HOME to the sdk directory of DevEco Studio')
    sdk = Path(os.environ['DEVECO_SDK_HOME'])
    ide = sdk.parent
    native = sdk / 'default/openharmony/native'
    if not (native / 'llvm/bin/clang.exe').is_file():
        raise RuntimeError('Missing Windows HarmonyOS Native SDK')
    os.environ['JAVA_HOME'] = str(ide / 'jbr')
    paths = [SDK / 'bin', ide / 'tools/node', ide / 'tools/ohpm/bin',
             ide / 'tools/hvigor/bin', sdk / 'default/openharmony/toolchains', ide / 'jbr/bin']
    os.environ['PATH'] = os.pathsep.join([*map(str, paths), os.environ['PATH']])
    os.environ['FLUTTER_SUPPRESS_ANALYTICS'] = 'true'
    run('flutter.bat', '--version')
    if not (ROOT / '.dart_tool/package_config.json').is_file():
        run('dart.bat', 'pub', 'get')
    return native


def build_native(native):
    version = LOCK['goVersion']
    info = json.loads(subprocess.check_output(
        ['go', 'env', '-json', 'GOVERSION', 'GOROOT', 'GOMODCACHE'], cwd=ROOT,
        env=dict(os.environ, GOTOOLCHAIN=version)))
    if info['GOVERSION'] != version:
        raise RuntimeError('Review the arm64 runtime overlay before changing Go versions')
    goroot = Path(info['GOROOT'])
    if goroot.is_relative_to(info['GOMODCACHE']):
        # Go rejects runtime overlays inside the module cache.
        copy = BUILD / version
        if not (copy / '.ready').exists():
            shutil.copytree(goroot, copy, dirs_exist_ok=True)
            (copy / '.ready').touch()
        goroot = copy
    os.environ.update(GOTOOLCHAIN='local', GOROOT=str(goroot),
                      PATH=str(goroot / 'bin') + os.pathsep + os.environ['PATH'])
    LIBS.mkdir(parents=True, exist_ok=True)
    llvm = native / 'llvm/bin'
    clang = llvm / 'clang.exe'
    flags = ['--target=aarch64-linux-ohos', '--sysroot=' + (native / 'sysroot').as_posix()]
    prepare_bridge()
    env = rust_env(native)
    env['RUSTUP_TOOLCHAIN'] = LOCK['rustVersion']
    env['CARGO_TARGET_DIR'] = str(ROOT / 'concord/target')
    build_concord(ROOT, env)
    shutil.copy2(ROOT / 'concord/target' / RUST_TARGET / 'release/libconcord.so', LIBS)
    go_env = dict(os.environ, GOOS='linux', GOARCH='arm64', CGO_ENABLED='1',
                  CGO_LDFLAGS='-L' + LIBS.as_posix() + ' -lconcord',
                  CC=subprocess.list2cmdline([clang.as_posix(), *flags]),
                  CGO_CFLAGS=subprocess.list2cmdline(['-I' + (SDK / 'bin/cache/dart-sdk/include').as_posix(),
                                                      '-D__MUSL__', '-O2']))
    run('go', 'build', '-overlay=' + str(BUILD / 'go-overlay.json'), '-trimpath',
        '-tags=ohos,netgo', '-buildmode=c-shared',
        '-ldflags=-s -w -extldflags=-Wl,-soname,libhmcore.so',
        '-o', LIBS / 'libhmcore.so', 'harmony/native/bridge.go', 'harmony/native/vpn.go',
        'harmony/native/concord.go', 'harmony/native/runtime.go', 'harmony/native/usage.go', 'harmony/native/probe.go', 'harmony/native/catalog.go', 'harmony/native/resolvers.go',
        cwd=ROOT, env=go_env)
    tsnet = ROOT / 'concord/crates/tsnet/go'
    if ('toolchain ' + LOCK['goVersion']) not in (tsnet / 'go.mod').read_text().splitlines():
        raise RuntimeError('Review Concord tsnet toolchain')
    tags = (tsnet / 'omit-tags.txt').read_text().split()
    run('go', 'build', '-overlay=' + str(BUILD / 'go-overlay.json'), '-trimpath',
        '-tags=' + ','.join(['netgo', *tags]), '-buildmode=c-shared', '-buildvcs=false',
        '-ldflags=-s -w -buildid= -extldflags=-Wl,-soname,libconcord_tsnet.so',
        '-o', LIBS / 'libconcord_tsnet.so', '.', cwd=tsnet,
        env=dict(go_env, CGO_LDFLAGS=''))
    check_tls(native)
    run(clang, *flags, '-fPIC', '-shared', '-O2', '-Wl,-z,defs', '-Wl,-soname,libhmvpn.so',
        ROOT / 'harmony/native/vpn.c', '-L' + str(LIBS), '-lhmcore', '-lace_napi.z',
        '-o', LIBS / 'libhmvpn.so')
    rust = rust_env(native)
    rust['RUSTUP_TOOLCHAIN'] = LOCK['rustVersion']
    crate = ROOT / 'plugins/native/rust'
    run('cargo', 'build', '--locked', '--release', '--target', RUST_TARGET, cwd=crate, env=rust)
    shutil.copy2(crate / 'target' / RUST_TARGET / 'release/libnative.so', LIBS)
    sqlite = LOCK['sqlite']
    archive = BUILD / 'sqlite.zip'
    if not archive.exists():
        with urllib.request.urlopen(sqlite['url'], timeout=90) as response:
            archive.write_bytes(response.read())
    if hashlib.sha256(archive.read_bytes()).hexdigest() != sqlite['sha256']:
        raise RuntimeError('SQLite source archive checksum mismatch')
    with zipfile.ZipFile(archive) as z:
        source, = [entry for entry in z.namelist() if entry.endswith('/sqlite3.c')]
        (BUILD / 'sqlite3.c').write_bytes(z.read(source))
    run(clang, *flags, '-fPIC', '-O2', '-shared', '-DSQLITE_ENABLE_FTS5',
        '-DSQLITE_ENABLE_RTREE', '-DSQLITE_ENABLE_MATH_FUNCTIONS', '-DSQLITE_THREADSAFE=1',
        '-Wl,-soname,libsqlite3.so', BUILD / 'sqlite3.c', '-o', LIBS / 'libsqlite3.so')


def check_tls(native):
    for library in ['libhmcore.so', 'libconcord_tsnet.so']:
        relocations = subprocess.check_output(
            [native / 'llvm/bin/llvm-readelf.exe', '-r', LIBS / library], text=True)
        if 'R_AARCH64_TLS_TPREL' in relocations or 'R_AARCH64_TLSDESC' not in relocations:
            raise RuntimeError('Unexpected TLS model for ' + library)


def verify_picker_profile(path):
    sdk = Path(os.environ['DEVECO_SDK_HOME']).resolve()
    tool = sdk / 'default/openharmony/toolchains/lib/hap-sign-tool.jar'
    java = sdk.parent / 'jbr/bin/java.exe'
    with tempfile.TemporaryDirectory() as work:
        for command in [
            ['verify-app', '-inFile', str(path.resolve()), '-outCertChain', 'chain.cer',
             '-outProfile', 'signed.p7b'],
            ['verify-profile', '-inFile', 'signed.p7b', '-outFile', 'verified.json'],
        ]:
            subprocess.run([java, '-jar', tool, *command], cwd=work, capture_output=True, check=True)
        report = json.loads((Path(work) / 'verified.json').read_text(encoding='utf8'))
        if not report.get('verifiedPassed') or APP_PICKER_PERMISSION not in report['content'].get(
                'acls', {}).get('allowed-acls', []):
            raise RuntimeError('Signing Profile lacks USE_FRAUD_APP_PICKER. Rebuild without --app-picker '
                               'or select an authorized Profile before installing.')


def check_hap(path, release=False, app_picker=False):
    with zipfile.ZipFile(path) as z:
        app = json.loads(z.read('pack.info'))['summary']['app']
        if app['bundleName'] != LOCK['bundle']:
            raise RuntimeError('Refuse unexpected bundle name')
        permissions = json.loads(z.read('module.json'))['module']['requestPermissions']
        check_payload(z.namelist(), permissions)
        if any(p['name'] == APP_PICKER_PERMISSION for p in permissions) != app_picker:
            raise RuntimeError('Unexpected system app picker permission in HAP')
        for layer, asset in [('foreground', 'icon'), ('background', 'hm_background')]:
            icon = (ROOT / f'ohos/AppScope/resources/base/media/{layer}.png').read_bytes()
            if z.read(f'resources/base/media/{layer}.png') != icon or \
                    z.read(f'resources/rawfile/flutter_assets/assets/images/{asset}.png') != icon:
                raise RuntimeError('Unexpected HMClash icon layer: ' + layer)
        if app['version'] != {'name': LOCK['tag'][1:], 'code': LOCK['versionCode']}:
            raise RuntimeError('HAP version differs from the release lock')
        libraries = [*NATIVE_LIBS, 'libflutter.so']
        if release:
            libraries.append('libapp.so')
        if sorted(name for name in z.namelist() if name.endswith('.so')) != sorted(
                'libs/arm64-v8a/' + name for name in libraries):
            raise RuntimeError('Unexpected native library list in HAP')
        for name in libraries:
            data = z.read('libs/arm64-v8a/' + name)
            if data[:4] != b'\x7fELF' or data[18:20] != b'\xb7\0':
                raise RuntimeError('Unexpected ABI: ' + name)
        kernel = 'resources/rawfile/flutter_assets/kernel_blob.bin'
        if release:
            if kernel in z.namelist() or json.loads(z.read('module.json'))['app'].get('debug'):
                raise RuntimeError('Unexpected debug content in release HAP')
        elif not z.getinfo(kernel).file_size:
            raise RuntimeError('Missing Flutter debug kernel')
        for name, source in LOCK['geo']['files'].items():
            geo = z.read('resources/rawfile/flutter_assets/assets/data/' + name)
            if hashlib.sha256(geo).hexdigest() != source['sha256']:
                raise RuntimeError(f'Unexpected {name} database in HAP')
        bad = z.testzip()
        if bad:
            raise RuntimeError('Corrupt HAP entry ' + bad)
    if app_picker and path.name.endswith('-signed.hap'):
        verify_picker_profile(path)
    print(path, app, hashlib.sha256(path.read_bytes()).hexdigest())


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--reuse-native', action='store_true')
    parser.add_argument('--signed', action='store_true')
    parser.add_argument('--app-picker', action='store_true',
                        help='Include the system app picker (requires USE_FRAUD_APP_PICKER in the signing Profile)')
    parser.add_argument('--ipc-test', action='store_true')
    parser.add_argument('--traffic-test', action='store_true')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--release', action='store_true',
                      help='Build an ARM64 AOT HAP with VPN support and no test modes')
    mode.add_argument('--geo-test', action='store_true',
                      help='Run isolated subscription, Geo recovery and backup tests')
    mode.add_argument('--catalog-test', action='store_true',
                      help='Exercise catalog updates and recovery in temporary storage')
    mode.add_argument('--document-test', action='store_true',
                      help='Also exercise the system save and open dialogs with a synthetic ZIP')
    mode.add_argument('--vpn-test', action='store_true',
                      help='Enable the experimental VPN extension on device')
    mode.add_argument('--loopback-test', action='store_true',
                        help='Enable the real listener and test local proxying on manual start')
    args = parser.parse_args()
    if args.release and args.ipc_test:
        parser.error('--release cannot enable the IPC test')
    if args.traffic_test and not args.vpn_test:
        parser.error('--traffic-test requires --vpn-test')
    native = setup()
    if not args.reuse_native:
        build_native(native)
    else:
        check_tls(native)
    stage(app_picker=args.app_picker)
    probe = args.geo_test or args.document_test or args.catalog_test
    if probe:
        entry = APP / 'lib/main.dart'
        if entry.samefile(ROOT / 'lib/main.dart'):
            raise RuntimeError('Data tests require a disposable staged entry point')
    try:
        if probe:
            source = 'catalog_probe.dart' if args.catalog_test else 'geo_probe.dart'
            shutil.copyfile(ROOT / 'harmony' / source, entry)
        run('flutter.bat', 'build', 'hap', '--release' if args.release else '--debug',
            '--target-platform', 'ohos-arm64',
            '--dart-define=HARMONY_RELEASE_TAG=' + LOCK['releaseTag'],
            '--dart-define=HARMONY_DOCUMENT_TEST=' + str(args.document_test).lower(),
            '--dart-define=HARMONY_IPC_TEST=' + str(args.ipc_test).lower(),
            '--dart-define=HARMONY_TRAFFIC_TEST=' + str(args.traffic_test).lower(),
            '--dart-define=HARMONY_VPN=true' if args.release or args.vpn_test else
            '--dart-define=HARMONY_LOOPBACK_TEST=true' if args.loopback_test else '--dart-define=DEVELOPER=true',
            '--codesign' if args.signed else '--no-codesign', cwd=APP)
    finally:
        if probe:
            shutil.copy2(ROOT / 'lib/main.dart', entry)
    output = APP / 'ohos/entry/build/default/outputs/default'
    check_hap(output / ('entry-default-signed.hap' if args.signed else 'entry-default-unsigned.hap'),
              release=args.release, app_picker=args.app_picker)
