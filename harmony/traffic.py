"""Check one complete, isolated device VPN trial from filtered hilog output."""
import argparse
from pathlib import Path
import re

from release import LOCK


def verify_trial(text, policy):
    if policy not in {'DIRECT', 'REJECT'}:
        raise ValueError('Unknown policy')
    bundle = re.escape(LOCK['bundle'])
    matcher = re.compile(rf'\s(\d+)\s+\d+\s+[A-Z]\s+\w+/{bundle}(:vpn)?/HMClash: (.+)')
    active = False
    closed = False
    for line in text.splitlines():
        match = matcher.search(line)
        if not match:
            continue
        pid, extension, event = match.groups()
        if extension and event in ('VPN extension created', 'VPN interface created'):
            end = 'VPN interface released' if event == 'VPN interface created' else 'VPN extension destroyed'
            active, closed, ready = True, False, False
            vpn_pid = pid
            routes, responses, clients = [], {}, set()
        elif active and extension and pid == vpn_pid:
            if event == end:
                closed, active = True, False
            elif event == 'VPN Core ready':
                ready = True
            elif event.startswith('Probe route '):
                route = event.split()[-1]
                routes.append({'112': 'DIRECT', '111': 'REJECT'}.get(route, route))
            elif 'failed' in event.lower():
                raise ValueError('Extension reported a failure')
        elif active and not extension and event.startswith('HTTPS probe '):
            _, _, source, result = event.split(' ', 3)
            if source in responses:
                raise ValueError('Duplicate probe')
            clients.add(pid)
            responses[source] = result
    if not closed or not ready:
        raise ValueError('No complete VPN lifecycle')
    if vpn_pid in clients or len(clients) != 1:
        raise ValueError('Expected one UI process and a distinct VPN process')
    expected = 'HTTP 200' if policy == 'DIRECT' else 'TLS interrupted'
    if routes != [policy, policy] or responses != {'mixed': expected, 'system': expected}:
        raise ValueError('Expected two matching routes and two corresponding HTTPS results')


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    parser.add_argument('policy', choices=['DIRECT', 'REJECT'])
    parser.add_argument('log', type=Path)
    args = parser.parse_args()
    verify_trial(args.log.read_text(encoding='utf-8-sig'), args.policy)
    print('Verified VPN lifecycle, two routes and both HTTPS probes', args.policy)
