"""Verify, index, compare or simulate an upgrade from the locked release."""
import argparse
import csv
from collections import Counter
import hashlib
import json
from pathlib import Path
import re
import subprocess

from prepare import ROOT, BUILD
from platform_check import check_isolation
from upgrade import plan, write_report

LOCK = json.loads((ROOT / 'harmony/release.json').read_text(encoding='utf8'))


def git(*args, repo=ROOT):
    return subprocess.check_output(['git', *args], cwd=repo)


def verify():
    check_isolation(ROOT)
    tag = LOCK['tag']
    if not re.fullmatch(r'hmclash/' + re.escape(tag) + r'(?:\+\d+(?:-[a-zA-Z0-9.-]+)?)?', LOCK['releaseTag']):
        raise ValueError('HMClash releaseTag does not match the FlClash baseline')
    if git('rev-parse', f'refs/tags/{tag}^{{commit}}').decode().strip() != LOCK['commit']:
        raise ValueError('FlClash tag changed')
    for path, commit in LOCK['submodules'].items():
        pinned = git('rev-parse', f'{tag}:{path}').decode().strip()
        actual = git('rev-parse', 'HEAD', repo=ROOT / path).decode().strip()
        if pinned != commit or actual != commit:
            raise ValueError(f'Unexpected revision for {path}')
    print('Verified', tag, LOCK['commit'])


def review_queue(rows, reviewed):
    missing = set(reviewed)
    result = []
    for row in rows:
        path = row['path']
        missing.discard(path)
        note = reviewed.get(path)
        if note is None:
            status = 'pending'
        elif not note['summary'].strip() or not note['remaining'].strip():
            raise ValueError(f'Incomplete source review for {path}')
        else:
            status = 'reviewed' if row['sha256'] == note['sha256'] else 'changed'
        result.append([path, status, row['sha256'], len(row.get('platform', [])),
                       len(row.get('interactions', []))])
    for path in sorted(missing):
        result.append([path, 'removed', reviewed[path]['sha256'], 0, 0])
    return result


def index():
    verify()
    BUILD.mkdir(exist_ok=True)
    rows = []
    candidates = []
    for prefix, rev in {'': LOCK['commit'], **LOCK['submodules']}.items():
        repo = ROOT / prefix
        tree = git('ls-tree', '-rz', rev, repo=repo)
        with subprocess.Popen(['git', 'cat-file', '--batch'], cwd=repo,
                              stdin=subprocess.PIPE, stdout=subprocess.PIPE) as reader:
            for item in tree.split(b'\0'):
                if not item:
                    continue
                meta, path = item.split(b'\t', 1)
                _, kind, oid = meta.split()
                if kind != b'blob':
                    continue
                reader.stdin.write(oid + b'\n')
                reader.stdin.flush()
                header = reader.stdout.readline().split()
                size = int(header[-1])
                data = reader.stdout.read(size)
                if len(data) != size or reader.stdout.read(1) != b'\n':
                    raise ValueError(path)
                name = (Path(prefix) / path.decode()).as_posix()
                row = dict(path=name, bytes=size, sha256=hashlib.sha256(data).hexdigest())
                if b'\0' not in data:
                    source = data.decode('utf8', errors='replace')
                    row['lines'] = len(source.splitlines())
                    row['platform'] = [i for i, line in enumerate(source.splitlines(), 1)
                                       if re.search(r'Platform\.|system\.is[A-Z]|GOOS|go:build|target_os', line)]
                    row['interactions'] = [i for i, line in enumerate(source.splitlines(), 1)
                                           if re.search(r'\bon(Tap|Pressed|LongPress|Changed|Dismissed|Selected|Drag\w*)\s*:', line)]
                    lines = source.splitlines()
                    for category in ['platform', 'interactions']:
                        for number in row[category]:
                            excerpt = lines[number - 1].strip()[:220]
                            if excerpt.startswith(('=', '+', '-', '@')):
                                excerpt = "'" + excerpt
                            candidates.append([name, number, category, excerpt, row['sha256']])
                rows.append(row)
            reader.stdin.close()
            if reader.wait():
                raise RuntimeError('git cat-file failed')
    (BUILD / 'inventory.json').write_text(json.dumps(rows, indent=2, ensure_ascii=False), encoding='utf8')
    notes = json.loads((ROOT / 'harmony/reviews.json').read_text(encoding='utf8'))
    queue = review_queue(rows, notes)
    with (BUILD / 'review.csv').open('w', encoding='utf-8-sig', newline='') as out:
        writer = csv.writer(out)
        writer.writerow(['source', 'status', 'sha256', 'platform', 'interactions'])
        writer.writerows(queue)
    print('Review records', dict(Counter(item[1] for item in queue)))
    with (BUILD / 'candidates.csv').open('w', encoding='utf-8-sig', newline='') as out:
        writer = csv.writer(out)
        writer.writerow(['source', 'line', 'kind', 'excerpt', 'sha256'])
        writer.writerows(candidates)
    print(len(rows), 'blobs,', sum(row['bytes'] for row in rows), 'bytes')
    print(Counter(row['path'].split('/')[0] for row in rows))
    print('Platform references', sum(len(r.get('platform', [])) for r in rows))
    print('Interaction candidates', sum(len(r.get('interactions', [])) for r in rows))


def compare():
    verify()
    current = json.loads(subprocess.check_output(['gh', 'api', f"repos/{LOCK['upstream']}/releases/latest"]))
    tag = current['tag_name']
    if current['draft'] or current['prerelease'] or not re.fullmatch(r'v\d+\.\d+\.\d+', tag):
        raise ValueError('Review unexpected release metadata')
    ref = 'refs/harmony/releases/' + tag
    git('fetch', '--no-tags', '--no-write-fetch-head', '--no-recurse-submodules',
        'https://github.com/' + LOCK['upstream'] + '.git',
        'refs/tags/' + tag + ':' + ref)
    commit = git('rev-parse', ref + '^{commit}').decode().strip()
    if tag == LOCK['tag'] and commit != LOCK['commit']:
        raise ValueError('Upstream tag has moved')
    BUILD.mkdir(exist_ok=True)
    diff = git('diff', '--name-status', '--find-renames', LOCK['commit'], commit)
    (BUILD / 'upstream.diffstat').write_bytes(diff)
    print(tag, commit, len(diff.splitlines()), 'changes')
    print(git('diff', LOCK['commit'], commit, '--', '.gitmodules', 'pubspec.yaml',
              'build_config.yaml', *LOCK['submodules']).decode())
    return tag, commit


def upgrade_plan():
    try:
        tag, target = compare()
        report = plan(ROOT, LOCK['commit'], target, tag)
        write_report(report, BUILD)
    except (OSError, subprocess.CalledProcessError, ValueError, KeyError, RuntimeError) as error:
        print('Upgrade simulation failed. Disregard previous reports.', error)
        raise SystemExit(3) from error
    print('Simulated HEAD:', report['head'], 'target:', tag,
          'overlaps:', report['overlap_count'], 'conflict paths:', len(report['conflicts']),
          'risk:', report['risk_counts'])
    print('See .build/upgrade.md and .build/upgrade.json')
    if report['has_conflicts']:
        raise SystemExit(1)
    if report['blockers']:
        print('Review outstanding prerequisites in the report. No merge performed.')
        raise SystemExit(2)


if __name__ == '__main__':
    parser = argparse.ArgumentParser()
    actions = {'verify': verify, 'index': index, 'compare': compare, 'plan': upgrade_plan}
    parser.add_argument('action', choices=actions)
    actions[parser.parse_args().action]()
