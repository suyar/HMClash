"""Check the signed app's mobile navigation without touching network controls."""
import argparse
import json
import re
import time
import uuid

from device import BUNDLE, hdc
from release import LOCK, ROOT


def shell(command):
    return hdc('shell', command)


def layout():
    path = '/data/local/tmp/hmc-ui-' + uuid.uuid4().hex + '.json'
    try:
        shell('uitest dumpLayout -p ' + path)
        tree = json.loads(shell('cat ' + path))
    finally:
        shell('rm -f ' + path)

    def walk(node):
        yield node.get('attributes', {})
        for child in node.get('children', []):
            yield from walk(child)

    nodes = list(walk(tree))
    if not any(n.get('bundleName') == BUNDLE for n in nodes):
        raise RuntimeError('Expected HMClash in the foreground')
    return nodes


def center(node):
    x1, y1, x2, y2 = map(int, re.findall(r'-?\d+', node['bounds']))
    return (x1 + x2) // 2, (y1 + y2) // 2


def check(rounds):
    targets = hdc('list', 'targets').splitlines()
    if LOCK['bundle'] != BUNDLE or len(targets) != 1 or targets == ['[Empty]']:
        raise RuntimeError('Expected one connected device and the locked bundle')
    pid = shell('pidof ' + BUNDLE)
    vpn = shell('pidof ' + BUNDLE + ':vpn')
    if not pid.isdigit():
        raise RuntimeError('Open the dashboard before testing')
    nodes = layout()
    labels = next((data for file in (ROOT / 'arb').glob('intl_*.arb')
                   if (data := json.loads(file.read_text(encoding='utf8')))
                   and any(n.get('type') == 'Header' and n.get('text') == data['dashboard']
                           for n in nodes)), None)
    if not labels:
        raise RuntimeError('Start on the dashboard with the mobile dock visible')

    def selected(key):
        return any(n.get('type') == 'Button' and n.get('selected') == 'true'
                   and n.get('text') == labels[key] for n in nodes)

    def go(key):
        nonlocal nodes
        if shell('pidof ' + BUNDLE) != pid or not any(selected(k) for k in ('dashboard', 'tools', 'profiles', 'proxies')):
            raise RuntimeError('App restarted or mobile dock disappeared')
        candidates = [n for n in nodes if n.get('type') == 'Button'
                      and n.get('text') == labels[key] and n.get('enabled') == 'true']
        if len(candidates) != 1:
            raise RuntimeError('Expected a unique dock target for ' + key)
        x, y = center(candidates[0])
        if not any(abs(center(n)[1] - y) < 5 for n in nodes
                   if n.get('type') == 'Button' and n.get('text') == labels['dashboard']):
            raise RuntimeError('Target is outside the mobile dock')
        shell(f'uitest uiInput click {x} {y}')
        time.sleep(0.7)
        nodes = layout()
        if not selected(key):
            raise RuntimeError('Tab did not become active: ' + key)

    tabs = ['profiles', 'tools', 'dashboard']
    if any(n.get('text') == labels['proxies'] and n.get('type') == 'Button' for n in nodes):
        tabs.insert(0, 'proxies')
    for index in range(rounds):
        for tab in tabs:
            go(tab)
        if shell('pidof ' + BUNDLE) != pid or shell('pidof ' + BUNDLE + ':vpn') != vpn:
            raise RuntimeError('App or VPN process changed')
        memory = re.search(r'(?m)^\s*Total\s+(\d+)\s+', shell('hidumper --mem ' + pid))
        pss = memory[1] if memory else 'unavailable'
        print(f'Round {index + 1}: {len(tabs)} tabs, stable processes, PSS (KiB) {pss}', flush=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('--rounds', type=int, default=1, choices=range(1, 11))
    check(parser.parse_args().rounds)
