"""Generate disposable OHOS dependency overlays without modifying submodules."""
import json
import shutil
import subprocess
from pathlib import Path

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


def prepare_dns():
    dns = ROOT / 'core/Clash.Meta/dns'
    src = (dns / 'patch_android.go').read_text(encoding='utf8')
    if not src.startswith('//go:build android\n'):
        raise ValueError('Review upstream system DNS implementation')
    dest = BUILD / 'system_common.go'
    dest.write_text(src.replace('//go:build android', '//go:build ohos', 1)
                    .replace('import (', 'import (\n\t"sync"')
                    .replace('var systemResolver', 'var systemMu sync.RWMutex\nvar systemResolver')
                    .replace('systemResolver = nil', 'systemMu.Lock()\n\t\tsystemResolver = nil\n\t\tsystemMu.Unlock()')
                    .replace('systemResolver = transform(ns, nil)',
                             'next := transform(ns, nil)\n\tsystemMu.Lock()\n\tsystemResolver = next\n\tsystemMu.Unlock()')
                    .replace('return systemResolver, nil', 'systemMu.RLock()\n\tdefer systemMu.RUnlock()\n\treturn systemResolver, nil')
                    .replace('for _, r := range systemResolver {',
                             'clients, _ := c.getDnsClients()\n\tfor _, r := range clients {'), encoding='utf8')
    path = dns.parent / 'constant/path.go'
    cache = path.read_text(encoding='utf8')
    origin = 'return P.Join(p.homeDir, "cache.db")'
    if cache.count(origin) != 1:
        raise ValueError('Review the Core cache path')
    isolated = BUILD / 'path.go'
    isolated.write_text(cache.replace(origin,
        'if os.Getenv("HM_VPN_CORE") == "1" { return P.Join(p.homeDir, "vpn-cache.db") }\n\t' + origin),
        encoding='utf8')
    (BUILD / 'go-overlay.json').write_text(json.dumps({
        'Replace': {str(dns / 'system_common.go'): str(dest), str(path): str(isolated),
                    **process_overlay(BUILD), **runtime_overlay()}
    }), encoding='utf8')


def process_overlay(output):
    tunnel = ROOT / 'core/Clash.Meta/tunnel/tunnel.go'
    code = tunnel.read_text(encoding='utf8')
    if code.count('if !features.Android {') != 1:
        raise ValueError('Review upstream process resolver')
    resolver = output / 'tunnel.go'
    resolver.write_text(code.replace('if !features.Android {',
        'if !features.Android && process.DefaultPackageNameResolver == nil {'), encoding='utf8')
    return {str(tunnel): str(resolver)}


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
    prepare_dns()
    prepare_ui()
