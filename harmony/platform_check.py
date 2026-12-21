"""Guard the platform boundaries most likely to change during an upstream merge."""
import posixpath
import re
from pathlib import PurePosixPath


ANDROID_USE = re.compile(
    r"""(?:import|export)\s+['"](?:[^'"]*/)?(?:android_manager|service|battery)\.dart['"]"""
    r'|\b(?:AndroidManager|androidServiceViewProvider|AndroidWifiSsidHost|AndroidAutostartEntry)\b'
    r'|\b(?:Service|App)\s*\(|\bapp\s*[?!]?\.\s*(?:getPackages|getChinaPackageNames|'
    r'getPackageLabel|loadIconFile|isInstalledAppsPermissionGranted|requestInstalledAppsPermission|'
    r'requestLocalNetworkPermission|initShortcuts|updateExcludeFromRecents|hasRootAccess|'
    r'isBootRestoreEnabled|setBootRestore|installPackage)\b'
    r"""|\b(?:MethodChannel|EventChannel)\s*\(\s*['"][^'"]*/(?:app|service|battery|wifi_ssid)(?:/|['"])"""
)


CONTRACTS = 'lib/platform/contracts/'
BRIDGE = 'lib/platform/harmony/bridge/'
SHARED_PROVIDERS = (
    'lib/providers/app.dart', 'lib/providers/state.dart', 'lib/providers/state/proxies.dart',
    'lib/providers/state/system.dart', 'lib/providers/usage.dart',
)
DIRECTIVE = re.compile(r"""\b(?:import|export|part(?!\s+of\b))\s+(['"][^;]+;)""")


def dependencies(path, source):
    for directive in DIRECTIVE.findall(source):
        for uri in re.findall(r"""['"]([^'"]+\.dart)['"]""", directive):
            if uri.startswith('package:fl_clash/'):
                yield posixpath.normpath('lib/' + uri.split('/', 1)[1])
            elif ':' not in uri:
                yield posixpath.normpath(posixpath.join(posixpath.dirname(path), uri))


def check_source(path, source):
    source = re.sub(r'(?m)^\s*//[^\n]*|/\*.*?\*/', '', source, flags=re.S)
    file = PurePosixPath(path)
    deps = set(dependencies(path, source))
    if path == 'lib/bootstrap.dart' and (
            'lib/platform/harmony/providers.dart' not in deps or
            not re.search(r'\bif\s*\(\s*system\.isHarmony\s*\)\s*\.\.\.harmonyOverrides\s*\(', source)):
        raise ValueError('Review HarmonyOS provider registration in bootstrap')
    if path in SHARED_PROVIDERS:
        if any(dep.startswith(('lib/platform/harmony/', 'lib/plugins/harmony')) for dep in deps) or re.search(
                r'\b(?:isHarmony|Harmony[A-Z]\w*|harmony[A-Z]\w*)\b', source):
            raise ValueError(f'HarmonyOS binding in shared provider: {path}')
    harmony = (path.startswith('lib/platform/harmony/') or file.name.startswith('harmony_')
               or file.name in {'harmony.dart', 'tile_manager.dart'})
    if harmony:
        if ANDROID_USE.search(source) or any(p.startswith('lib/platform/android/') or
                                             p == 'lib/plugins/app.dart' for p in deps):
            raise ValueError(f'Android binding in HarmonyOS source: {path}')
        if re.search(r'\bextends\s+_(?:Desktop|Android)Run\b', source):
            raise ValueError(f'Platform-specific run inheritance: {path}')
    if path in {'lib/core/lib.dart', 'lib/core/controller.dart'}:
        if deps.intersection({'lib/plugins/service.dart', 'lib/plugins/app.dart', 'lib/plugins/harmony_service.dart',
                              'lib/plugins/harmony_vpn.dart', 'lib/plugins/harmony_library.dart'}) or any(
                p.startswith(('lib/platform/android/', 'lib/platform/harmony/')) for p in deps):
            raise ValueError(f'Concrete mobile service in shared core: {path}')
    if path.startswith((CONTRACTS, BRIDGE)):
        for dep in deps:
            if dep.startswith(CONTRACTS) or dep == 'lib/core/api/frame_channel.dart':
                continue
            if path.startswith(BRIDGE) and (dep.startswith(BRIDGE) or dep == 'lib/common/boot_record.dart'):
                continue
            raise ValueError(f'Invalid platform dependency: {path} -> {dep}')
    if path not in {'lib/plugins/service.dart', 'lib/plugins/mobile_platform.dart'}:
        if re.search(r'\bService\s*\(', source):
            raise ValueError(f'Android service constructed outside its platform selector: {path}')
    return deps


def check_isolation(root):
    graph = {}
    for path in (root / 'lib').rglob('*.dart'):
        if path.name.endswith(('.g.dart', '.freezed.dart')):
            continue
        name = path.relative_to(root).as_posix()
        graph[name] = check_source(name, path.read_text(encoding='utf8'))

    visited = set()

    def walk(name, chain):
        if name in chain:
            raise ValueError('Platform cycle: ' + ' -> '.join([*chain, name]))
        if name in visited:
            return
        if name.startswith(('lib/plugins/', 'lib/providers/', 'lib/manager/', 'lib/platform/android/')):
            raise ValueError('Platform dependency: ' + ' -> '.join([*chain, name]))
        for dep in sorted(graph.get(name, ())):
            walk(dep, [*chain, name])
        visited.add(name)

    for name in graph:
        if name.startswith((BRIDGE, CONTRACTS)):
            walk(name, [])


def check_payload(names, permissions):
    for name in names:
        path = PurePosixPath(name.lower())
        if path.name == 'androidmanifest.xml' or path.suffix in {'.apk', '.dex', '.aab', '.aar', '.class'}:
            raise ValueError(f'Android artifact in HAP: {name}')
    if any(item['name'].startswith('android.permission.') for item in permissions):
        raise ValueError('Android permission in HAP')
