"""Guard the platform boundaries most likely to change during an upstream merge."""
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


def check_source(path, source):
    source = re.sub(r'(?m)^\s*//[^\n]*|/\*.*?\*/', '', source, flags=re.S)
    file = PurePosixPath(path)
    if file.name.startswith('harmony_') or file.name in {'harmony.dart', 'tile_manager.dart'}:
        if ANDROID_USE.search(source):
            raise ValueError(f'Android binding in HarmonyOS source: {path}')
    if path not in {'lib/plugins/service.dart', 'lib/plugins/mobile_platform.dart'}:
        if re.search(r'\bService\s*\(', source):
            raise ValueError(f'Android service constructed outside its platform selector: {path}')


def check_isolation(root):
    for path in (root / 'lib').rglob('*.dart'):
        if path.name.endswith(('.g.dart', '.freezed.dart')):
            continue
        check_source(path.relative_to(root).as_posix(), path.read_text(encoding='utf8'))


def check_payload(names, permissions):
    for name in names:
        path = PurePosixPath(name.lower())
        if path.name == 'androidmanifest.xml' or path.suffix in {'.apk', '.dex', '.aab', '.aar', '.class'}:
            raise ValueError(f'Android artifact in HAP: {name}')
    if any(item['name'].startswith('android.permission.') for item in permissions):
        raise ValueError('Android permission in HAP')
