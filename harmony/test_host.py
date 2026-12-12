"""Run upstream host tests using the same Prism sources as the OHOS build."""
import sys
from prepare import BUILD, ROOT, prepare_ui
from build import setup, run

if __name__ == '__main__':
    setup()
    prepare_ui(BUILD / 'host_prism_ui')
    overrides = ROOT / 'pubspec_overrides.yaml'
    lock = ROOT / 'pubspec.lock'
    before = lock.read_bytes()
    content = b'dependency_overrides:\n  prism_ui:\n    path: .build/host_prism_ui\n'
    with overrides.open('xb') as f:
        f.write(content)
    try:
        run('flutter.bat', 'pub', 'get', '--offline')
        updated = lock.read_bytes()
        run('flutter.bat', 'analyze', '--no-fatal-infos', '--no-pub')
        if sys.argv[1:]:
            run('flutter.bat', 'test', '--no-pub', *sys.argv[1:])
        else:
            run('dart.bat', 'run', 'tool/test.dart')
    finally:
        if overrides.read_bytes() == content:
            overrides.unlink()
            if 'updated' in locals() and lock.read_bytes() == updated:
                lock.write_bytes(before)
            run('flutter.bat', 'pub', 'get', '--offline')
