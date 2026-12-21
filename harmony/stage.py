"""Make an isolated Flutter build input. Signing data stays in .build."""
import argparse
from pathlib import Path
import hashlib
import json
import shutil
import re
import urllib.request
from prepare import BUILD, ROOT, prepare_ui, prepare_flutter_packages
from release import LOCK

APP = BUILD / 'app'
APP_PICKER_PERMISSION = 'ohos.permission.USE_FRAUD_APP_PICKER'


NATIVE_LIBS = ('libconcord.so', 'libconcord_tsnet.so', 'libhmcore.so', 'libhmvpn.so',
               'libnative.so', 'libsqlite3.so')


def entry_manifest(source, app_picker):
    data = json.loads(source)
    permissions = data['module']['requestPermissions']
    if any(p['name'] == APP_PICKER_PERMISSION for p in permissions):
        raise ValueError('Keep the restricted picker out of the default manifest')
    if not app_picker:
        return source
    permissions.append({'name': APP_PICKER_PERMISSION})
    return (json.dumps(data, ensure_ascii=False, indent=2) + '\n').encode()


def branded_locale(file):
    messages = json.loads(file.read_text(encoding='utf8'))
    for key, value in messages.items():
        if isinstance(value, str) and not key.startswith(('geoSource', 'coreBlocked', '@')):
            messages[key] = re.sub(r'FlClash(?! MITM CA)', LOCK['appName'], value)
    return (json.dumps(messages, ensure_ascii=False, indent=2) + '\n').encode()


def stage_geo(name):
    geo = LOCK['geo']
    source = geo['files'][name]
    digest = source['sha256']
    cache = BUILD / f'geo-{digest}.dat'
    if not cache.exists() or hashlib.sha256(cache.read_bytes()).hexdigest() != digest:
        url = f"https://raw.githubusercontent.com/MetaCubeX/meta-rules-dat/{geo['commit']}/{source['name']}"
        with urllib.request.urlopen(url, timeout=90) as response:
            data = response.read()
        if hashlib.sha256(data).hexdigest() != digest:
            raise ValueError(f'{name} checksum mismatch')
        cache.write_bytes(data)
    dest = APP / 'assets/data' / name
    dest.parent.mkdir(parents=True, exist_ok=True)
    shutil.copyfile(cache, dest)
    return digest


def copy(source, dest):
    dest.parent.mkdir(parents=True, exist_ok=True)
    if not dest.exists() or source.stat().st_mtime_ns != dest.stat().st_mtime_ns:
        shutil.copy2(source, dest)


def remove_previous_aot(app):
    staged = app / 'ohos/entry/libs/arm64-v8a/libapp.so'
    if not staged.exists() and not staged.is_symlink():
        return
    output = app / 'build/ohos/intermediates/flutter/defaultRelease/arm64-v8a/app.so'
    if (staged.is_symlink() or not staged.resolve().is_relative_to(app.resolve()) or
            not output.is_file() or not staged.is_file() or
            hashlib.sha256(staged.read_bytes()).digest() != hashlib.sha256(output.read_bytes()).digest()):
        raise ValueError('Review unexpected Flutter AOT library in staging')
    staged.unlink()


def stage(*, app_picker=False):
    prepare_ui()
    APP.mkdir(parents=True, exist_ok=True)
    prepare_flutter_packages(APP)
    inventory = BUILD / 'stage-files.json'
    previous = json.loads(inventory.read_text(encoding='utf8')) if inventory.exists() else {}
    current = {}
    for folder in ['lib', 'assets', 'arb', 'shaders', 'plugins/dynamic_color', 'plugins/code_forge',
                   'plugins/native/lib', 'plugins/native/hook', 'plugins/setup',
                   'ohos']:
        for file in (ROOT / folder).rglob('*'):
            rel = file.relative_to(ROOT)
            if rel.as_posix() == 'ohos/entry/src/main/module.json5':
                dest = APP / rel
                dest.parent.mkdir(parents=True, exist_ok=True)
                data = entry_manifest(file.read_bytes(), app_picker)
                if not dest.exists() or dest.read_bytes() != data:
                    dest.write_bytes(data)
                current[rel.as_posix()] = hashlib.sha256(data).hexdigest()
                continue
            if rel.parent.as_posix() == 'arb' and file.suffix == '.arb':
                dest = APP / rel
                dest.parent.mkdir(parents=True, exist_ok=True)
                data = branded_locale(file)
                if not dest.exists() or dest.read_bytes() != data:
                    dest.write_bytes(data)
                current[rel.as_posix()] = hashlib.sha256(data).hexdigest()
                continue
            if rel.as_posix() == 'assets/images/icon.png':
                media = ROOT / 'ohos/AppScope/resources/base/media'
                for source, target in [('foreground.png', 'icon.png'), ('background.png', 'hm_background.png')]:
                    path = rel.with_name(target)
                    copy(media / source, APP / path)
                    current[path.as_posix()] = hashlib.sha256((media / source).read_bytes()).hexdigest()
                continue
            if rel.parent.as_posix() == 'assets/data' and file.name in LOCK['geo']['files']:
                current[rel.as_posix()] = stage_geo(file.name)
                continue
            if set(rel.parts) & {'build', 'oh_modules', 'node_modules', 'flutter_assets', '.hvigor',
                                 '.idea', '.dart_tool', 'target', '__pycache__', 'libs', '.cxx'}:
                continue
            if not file.is_file() or file.name in ('local.properties', 'oh-package-lock.json5',
                                                    'GeneratedPluginRegistrant.ets', 'BuildProfile.ets'):
                continue
            if rel.as_posix() == 'ohos/build-profile.json5':
                if not (APP / rel).exists():
                    copy(file, APP / rel)
                continue
            copy(file, APP / rel)
            current[rel.as_posix()] = hashlib.sha256(file.read_bytes()).hexdigest()
    for name in LOCK['geo']['files']:
        path = 'assets/data/' + name
        if path not in current:
            current[path] = stage_geo(name)
    for name in previous.keys() - current.keys():
        dest = (APP / name).resolve()
        if not dest.is_relative_to(APP.resolve()) or dest.name == 'build-profile.json5':
            raise ValueError('Review obsolete staged path')
        if dest.is_file():
            if hashlib.sha256(dest.read_bytes()).hexdigest() != previous[name]:
                raise ValueError(f'Review locally changed staged file {name}')
            dest.unlink()
    inventory.write_text(json.dumps(current, sort_keys=True), encoding='utf8')
    for name in ['pubspec.lock', 'l10n.yaml', 'plugins/native/pubspec.yaml',
                 'concord/assets/ca-certificates.crt']:
        copy(ROOT / name, APP / name)
    libs = Path('ohos/entry/libs/arm64-v8a')
    remove_previous_aot(APP)
    for legacy in (APP / libs).glob('*.so'):
        if legacy.name in NATIVE_LIBS:
            continue
        original = ROOT / libs / legacy.name
        if legacy.is_symlink() or not original.is_file() or original.read_bytes() != legacy.read_bytes():
            raise ValueError('Review unexpected native library in staging: ' + legacy.name)
        legacy.unlink()
    for name in NATIVE_LIBS:
        copy(ROOT / libs / name, APP / libs / name)
    spec = (ROOT / 'pubspec.yaml').read_text(encoding='utf8')
    if len(re.findall(r'^      build_assets: (?:true|false)$', spec, re.M)) != 2:
        raise ValueError('Check upstream build hooks')
    spec = spec.replace('build_assets: true', 'build_assets: false')
    spec = spec.replace('path: plugins/prism_ui', 'path: ../prism_ui')
    spec = spec.replace('  user_defines:', '  user_defines:\n    sqlite3:\n      source: system')
    (APP / 'pubspec.yaml').write_text(spec, encoding='utf8')
    version, number = re.search(r'^version: ([\d.]+)\+(\d+)', spec, re.M).groups()
    manifest = (APP / 'ohos/AppScope/app.json5').read_text(encoding='utf8')
    if json.loads(manifest)['app']['bundleName'] != LOCK['bundle']:
        raise ValueError('AppScope and the release lock must use the same bundle')
    if '"versionName": "' + version + '"' not in manifest or '"versionCode": ' + number not in manifest:
        raise ValueError('Align AppScope version with pubspec.yaml')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--app-picker', action='store_true', help='Stage the restricted application picker for signing')
    stage(app_picker=parser.parse_args().app_picker)
