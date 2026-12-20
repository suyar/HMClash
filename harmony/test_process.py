"""Test local UID mapping and resolver selection used by the Concord host."""
import subprocess

from prepare import ROOT


def main():
    subprocess.run(['go', 'test', '-count=1', '-v', 'catalog.go', 'catalog_test.go',
                    'resolvers.go', 'resolvers_test.go', 'probe.go', 'probe_test.go',
                    'runtime.go', 'usage.go', 'runtime_test.go'], cwd=ROOT / 'harmony/native', check=True)


if __name__ == '__main__':
    main()
