"""Generate disposable OHOS dependency overlays without modifying submodules."""
import json
import shutil
import subprocess
from pathlib import Path
import re
from urllib.parse import urlparse
from urllib.request import url2pathname

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / '.build'


def runtime_overlay():
    # OHOS dlopen requires TLSDESC. Preserve Go's register contract at both TLS accessors.
    runtime = Path(subprocess.check_output(['go', 'env', 'GOROOT'], text=True).strip()) / 'src/runtime'
    mapping = {}
    for relative in ['asm_arm64.s', 'tls_arm64.s', 'cgo/callbacks_unix.go', 'cgo/gcc_arm64.S']:
        path = runtime / relative
        output = BUILD / path.name
        src = path.read_text(encoding='utf8')
        if relative == 'asm_arm64.s':
            # musl constructors have no argc/argv. Supply empty argv, envp and AT_NULL.
            save = 'MOVD\tR0, _rt0_arm64_lib_argc<>(SB)'
            if src.count(save) != 1:
                raise RuntimeError('Review Go shared library entry point')
            src = src.replace(save, 'MOVD ZR, R0\n\tMOVD $hm_argv<>(SB), R1\n\t' + save)
            src += '\nGLOBL hm_argv<>(SB), NOPTR, $32\n'
        elif relative == 'tls_arm64.s':
            if src.count('runtime·tls_g(SB), R27') != 2:
                raise RuntimeError('Review Go arm64 TLS ABI')
            src = src.split('TEXT runtime·load_g')[0]
            for name in ('load_g', 'save_g'):
                src += (f'TEXT runtime·{name}(SB),NOSPLIT|NOFRAME,$0\n'
                        f'\tMOVD _hm_{name}(SB), R27\n\tJMP (R27)\n\n')
        elif relative.endswith('.go'):
            for name in ('load_g', 'save_g'):
                src += (f'\n//go:cgo_import_static x_hm_{name}\n'
                        f'//go:linkname x_hm_{name} x_hm_{name}\n'
                        f'//go:linkname _hm_{name} _hm_{name}\n'
                        f'var x_hm_{name} byte\nvar _hm_{name} = &x_hm_{name}\n')
        else:
            src += '\n' + (ROOT / 'harmony/native/tls.S').read_text(encoding='utf8') + '\n'
        output.write_bytes(src.encode())
        mapping[str(path)] = str(output)
    return mapping


def prepare_bridge():
    BUILD.mkdir(exist_ok=True)
    (BUILD / 'go-overlay.json').write_text(json.dumps({'Replace': runtime_overlay()}), encoding='utf8')


def prepare_ui(dest=BUILD / 'prism_ui'):
    prism = ROOT / 'plugins/prism_ui'
    for folder in ['lib', 'shaders']:
        shutil.copytree(prism / folder, dest / folder, dirs_exist_ok=True)
    shutil.copy2(prism / 'pubspec.yaml', dest)
    for name, count in [('scroll_behavior', 2), ('side_sheet', 1), ('tooltip', 1),
                        ('text_selection_controls', 2), ('theme_data', 1)]:
        file = dest / 'lib' / (name + '.dart')
        src = file.read_text(encoding='utf8')
        if src.count('TargetPlatform.android') != count or 'TargetPlatform.ohos' in src:
            raise ValueError(f'Review platform switch in {name}')
        file.write_text(src.replace('TargetPlatform.android',
                                    'TargetPlatform.ohos || TargetPlatform.android'), encoding='utf8')


if __name__ == '__main__':
    BUILD.mkdir(exist_ok=True)
    prepare_bridge()
    prepare_ui()


def prepare_flutter_packages(dest):
    config = ROOT / '.dart_tool/package_config.json'
    packages = json.loads(config.read_text(encoding='utf8'))['packages']
    overrides = ['dependency_overrides:']
    for name in ['material_ui', 'cupertino_ui']:
        uri, = [p['rootUri'] for p in packages if p['name'] == name]
        source = (Path(url2pathname(urlparse(uri).path)) if uri.startswith('file:')
                  else (config.parent / url2pathname(uri)).resolve())
        target = dest.parent / name
        if source != target:
            shutil.copytree(source / 'lib', target / 'lib', dirs_exist_ok=True)
            shutil.copy2(source / 'pubspec.yaml', target)
        for file in (target / 'lib').rglob('*.dart'):
            data = file.read_text(encoding='utf8')
            if 'TargetPlatform.ohos || TargetPlatform.android' in data:
                continue
            modified = re.sub(r'TargetPlatform\.android(?=:| \|\|| =>)', 'TargetPlatform.ohos || TargetPlatform.android', data)
            modified = modified.replace('TargetPlatform.ohos || TargetPlatform.android: PredictiveBackPageTransitionsBuilder()', 'TargetPlatform.android: PredictiveBackPageTransitionsBuilder()')
            if modified != data:
                file.write_text(modified, encoding='utf8', newline='\n')
        overrides.append(f'  {name}:\n    path: ../{name}')
    (dest / 'pubspec_overrides.yaml').write_text('\n'.join(overrides)+'\n', encoding='utf8')
