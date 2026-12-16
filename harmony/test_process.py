"""Run the HarmonyOS process-rule overlay against the pinned Core on the host."""
import json
import os
import subprocess
import tempfile
from pathlib import Path

from prepare import ROOT, process_overlay


def main():
    core = ROOT / 'core'
    subprocess.run(['go', 'test', '-count=1', '-v', '../harmony/native/catalog.go',
                    '../harmony/native/catalog_test.go', '../harmony/native/resolvers.go',
                    '../harmony/native/resolvers_test.go'], cwd=core, check=True)
    with tempfile.TemporaryDirectory() as temp:
        output = Path(temp)
        mapping = process_overlay(output)
        test = core / 'Clash.Meta/tunnel/harmony_owner_test.go'
        mapping[str(test)] = str(ROOT / 'harmony/tests/owner_test.go')
        overlay = output / 'overlay.json'
        overlay.write_text(json.dumps({'Replace': mapping}), encoding='utf8')
        subprocess.run([
            'go', 'test', '-count=1', '-v', '-overlay', str(overlay),
            '-run', '^TestHarmonyOwner$', 'github.com/metacubex/mihomo/tunnel',
        ], cwd=core, env={**os.environ, 'CGO_ENABLED': '0'}, check=True)


if __name__ == '__main__':
    main()
