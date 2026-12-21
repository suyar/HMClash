"""Plan a HarmonyOS upgrade using two commits. No checkout or real merge."""
from collections import Counter
import json
import os
import subprocess
import tempfile

from platform_check import SHARED_PROVIDERS


def git(repo, *args):
    return subprocess.check_output(['git', '--no-optional-locks', *args], cwd=repo).decode('utf8')


def gitlinks(repo, commit):
    return {entry.split('\t', 1)[1] for entry in git(repo, 'ls-tree', '-rz', commit).split('\0')
            if entry.startswith('160000 ')}


def changes(repo, base, end):
    fields = iter(git(repo, 'diff', '--name-status', '-z', '-M', base, end).split('\0'))
    for status in fields:
        if status:
            paths = [next(fields)]
            if status.startswith(('R', 'C')):
                paths.append(next(fields))
            yield status, paths


def simulate(repo, head, target):
    objects = git(repo, 'rev-parse', '--path-format=absolute', '--git-path', 'objects').strip()
    with tempfile.TemporaryDirectory() as tmp:
        env = dict(os.environ, GIT_OBJECT_DIRECTORY=tmp, GIT_ALTERNATE_OBJECT_DIRECTORIES=objects,
                   GIT_ATTR_SOURCE=head)
        result = subprocess.run(
            ['git', 'merge-tree', '--write-tree', '--name-only', '--messages', '-z', head, target],
            cwd=repo, env=env, stdout=subprocess.PIPE)
    if result.returncode not in (0, 1):
        result.check_returncode()
    tokens = result.stdout.decode('utf8').split('\0')
    boundary = tokens.index('')
    conflicts = tokens[1:boundary]
    details = []
    items = iter(tokens[boundary + 1:])
    for count in items:
        if not count:
            break
        paths = [next(items) for _ in range(int(count))]
        kind = next(items)
        next(items)  # Localized Git prose can contain paths and machine details.
        if kind.startswith('CONFLICT'):
            details.append(dict(kind=kind, paths=paths))
    return result.returncode == 1, conflicts, details


# Review both ends of a rename. A clean merge can still change a platform contract.
RULES = (
    ('high', '鸿蒙 Provider 适配', (*SHARED_PROVIDERS, 'lib/bootstrap.dart', 'lib/providers/service_view.dart'),
     '对照 lib/platform/harmony/providers.dart 检查启动注册、VPN 参数、暂停与运行快照、应用标签和图标，运行 test/providers/harmony_providers_test.dart。'),
    ('high', '核心和隧道', ('concord', 'lib/core/', 'lib/manager/core', 'lib/manager/vpn',
                       'lib/providers/actions/setup', 'lib/providers/actions/core', 'lib/plugins/service',
                       'android/service/', 'android/core/', 'ohos/', 'harmony/', 'lib/platform/',
                       'lib/providers/actions/harmony_run', 'lib/providers/app.dart'),
     '复核 RPC、ABI、配置应用及扩展生命周期，真机检查未开启 VPN、启停、后台重连和 DNS。'),
    ('high', '数据迁移', ('lib/database/', 'lib/models/', 'lib/providers/actions/backup'),
     '核对数据库及配置迁移，验证旧数据升级、备份及恢复。'),
    ('high', '构建与依赖', ('.gitmodules', 'pubspec.', 'build_config.', 'build.yaml', 'plugins/',
                         'assets/data/', '.fvm', 'rust-toolchain'),
     '核对子模块、SDK、资源和构建覆盖，重建原生库及 HAP。'),
    ('high', '启动与服务', ('lib/bootstrap.', 'lib/main.', 'lib/application.', 'lib/manager/',
                         'lib/common/boot', 'lib/plugins/', 'lib/providers/actions/usage'),
     '核对平台分派与权限，验证冷启动、后台返回、流量统计及异常恢复。'),
    ('medium', '共享逻辑和界面', ('lib/', 'arb/', 'assets/', 'android/'),
     '复核平台入口和生成代码，运行相关 Flutter 测试并在真机操作受影响的页面。'),
)
ORDER = {'high': 0, 'medium': 1, 'low': 2}


def assess(paths, overlap, conflict, submodule):
    reasons = []
    checks = []
    level = 'low'
    for risk, area, prefixes, check in RULES:
        if any(path.startswith(prefixes) for path in paths):
            level = min(level, risk, key=ORDER.get)
            reasons.append(area)
            checks.append(check)
    if submodule:
        reasons.append('子模块指针')
        checks.append('单独复核新旧子模块提交、路径和接口，更新依赖锁。')
        level = 'high'
    if overlap:
        reasons.append('双方修改')
        level = 'high'
    if conflict:
        reasons.append('合并冲突')
        level = 'high'
    return level, reasons, checks


def plan(repo, base, target, tag):
    head = git(repo, 'rev-parse', 'HEAD').strip()
    branch = git(repo, 'branch', '--show-current').strip()
    dirty = git(repo, 'status', '--porcelain=v1', '-z', '--untracked-files=all')
    return analyze(repo, base, head, target, tag, branch, bool(dirty))


def analyze(repo, base, head, target, tag, branch, dirty):
    for end in (head, target):
        if git(repo, 'merge-base', base, end).strip() != base:
            raise ValueError('The pinned baseline must be an ancestor of both commits')
    merge_base = git(repo, 'merge-base', head, target).strip()
    links = gitlinks(repo, merge_base) | gitlinks(repo, target)
    local = {p for _, paths in changes(repo, merge_base, head) for p in paths}
    failed, conflicts, details = simulate(repo, head, target)
    affected = set(conflicts).union(p for item in details for p in item['paths'])
    checks = set()
    rows = []
    for status, paths in changes(repo, merge_base, target):
        overlap = not local.isdisjoint(paths)
        conflict = not affected.isdisjoint(paths)
        submodule = not links.isdisjoint(paths)
        level, reasons, steps = assess(paths, overlap, conflict, submodule)
        checks.update(steps)
        rows.append(dict(status=status, paths=paths, risk=level, reasons=reasons, submodule=submodule,
                         overlap=overlap, conflict=conflict))
    rows.sort(key=lambda row: (ORDER[row['risk']], row['paths']))
    blockers = []
    if branch != 'ohos':
        blockers.append('当前分支不是 ohos')
    if dirty:
        blockers.append('工作区有未提交内容，模拟只包含 HEAD。单独审查、提交后重新演练')
    if failed:
        blockers.append('Git 报告合并冲突，需逐项核对双方语义')
    if merge_base != base:
        blockers.append('实际共同祖先与锁定基线不同，复核已合入的提交及版本锁')
    return dict(tag=tag, baseline=base, head=head, branch=branch, target=target,
                merge_base=merge_base, dirty=dirty, blockers=blockers,
                already_merged=merge_base == target, has_conflicts=failed, conflicts=conflicts,
                details=details, risk_counts=dict(Counter(row['risk'] for row in rows)),
                overlap_count=sum(row['overlap'] for row in rows), changes=rows, checks=sorted(checks))


def display(path):
    return ''.join(f'&#{ord(c)};' if c in '&<>|[]*_\\`\n\r' else c for c in path)


def write_report(report, output):
    output.mkdir(exist_ok=True, parents=True)
    counts = report['risk_counts']
    result = '存在冲突' if report['has_conflicts'] else (
        '目标已合入' if report['already_merged'] else 'Git 可自动合并')
    lines = [
        f"# HMClash 升级演练 · {report['tag']}", '',
        f"**{result}**。仅模拟已提交的代码，未执行合并、构建或真机验证。",
        '',
        f"- 分支 {display(report['branch'])}，提交 {report['head']}",
        f"- 锁定基线 {report['baseline']}",
        f"- 共同祖先 {report['merge_base']}",
        f"- 上游目标 {report['target']}",
        f"- 上游变更 {len(report['changes'])} 项，"
        f"双方修改 {report['overlap_count']} 项，冲突路径 {len(report['conflicts'])} 个",
        f"- 高风险 {counts.get('high', 0)} 项，中风险 {counts.get('medium', 0)} 项，"
        f"低风险 {counts.get('low', 0)} 项",
    ]
    sections = [('需要处理', report['blockers']), ('冲突路径', report['conflicts']),
                ('冲突类型', [item['kind'] + ' · ' + ' → '.join(item['paths']) for item in report['details']]),
                ('建议验证', report['checks'])]
    for heading, entries in sections:
        if entries:
            lines += ['', '## ' + heading, ''] + ['- ' + display(entry) for entry in entries]
    if report['changes']:
        lines += ['', '## 变更清单', '', '按路径与共同修改情况估计风险。子模块仅比较指针，需另审内部变更。',
                  '', '| 等级 | Git | 路径 | 依据 |', '| --- | --- | --- | --- |']
        for row in report['changes']:
            paths = ' → '.join(display(p) for p in row['paths'])
            lines.append(f"| {row['risk']} | {row['status']} | {paths} | {'、'.join(row['reasons']) or '其他路径'} |")
    (output / 'upgrade.md').write_text('\n'.join(lines) + '\n', encoding='utf8')
    (output / 'upgrade.json').write_text(json.dumps(report, ensure_ascii=False, indent=2) + '\n', encoding='utf8')
