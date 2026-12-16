"""Transfer a short-lived app catalog on the phone using official bm and aa tools."""
import argparse
from pathlib import Path
import re
import secrets
import tempfile
import time

from device import BUNDLE, hdc


SCRIPT = r'''#!/bin/sh
set -eu
umask 077
stage=owner
tmp=''
cleanup() {
  [ "$stage" = sent ] || echo "failed:$stage" >&2
  if [ -n "$tmp" ]; then
    rm -f "$tmp" "$tmp.names" "$tmp.rows"
  fi
}
trap cleanup EXIT
field() {
  bm dump -n "$1" | sed -n 's/^    "'"$2"'": \([0-9][0-9]*\),*$/\1/p' | head -n 1
}
owner=$(field @SELF@ uid)
stamp=$(field @SELF@ installTime)
[ -n "$owner" ] && [ -n "$stamp" ] || exit 1
stage=list
tmp=$(mktemp /data/local/tmp/hmc-catalog.XXXXXX)
mode=@MODE@
@LIST@ > "$tmp.names"
[ -s "$tmp.names" ] || exit 1
if [ "$mode" = full ]; then
  grep -Fxq '@SELF@' "$tmp.names" || exit 1
fi
stage=metadata
while read -r name || [ -n "$name" ]; do
  [ -n "$name" ] || continue
  printf '%s\n' "$name" | grep -Eq '^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z0-9_]+)+$' || exit 1
  if [ "$mode" = remove ]; then
    printf '%s\n' "$name"
    continue
  fi
  uid=$(field "$name" uid)
  [ -n "$uid" ] && [ "$uid" -gt 0 ] || exit 1
  label=$(bm dump -n "$name" -l | head -n 1 | sed 's/[[:cntrl:]]/ /g')
  [ -n "$label" ] || label="$name"
  if [ "$mode" = manual ]; then
    printf '%s\t%s\t%s\n' "$uid" "$name" "$label"
  else
    installed=$(field "$name" installTime)
    printf '%s\n' "$installed" | grep -Eq '^[1-9][0-9]*$' || exit 1
    printf '%s\t%s\t%s\t%s\n' "$uid" "$name" "$label" "$installed"
  fi
done < "$tmp.names" > "$tmp.rows"
stage=encode
if [ "$mode" = manual ]; then
  printf 'HMClash-apps-v1\t%s-%s\n' "$owner" "$stamp" > "$tmp"
else
  printf 'HMClash-sync-v2\t%s-%s\t%s\t%s\n' "$owner" "$stamp" "$(date +%s)" "$mode" > "$tmp"
fi
cat "$tmp.rows" >> "$tmp"
count=$(wc -l < "$tmp")
[ "$count" -gt 1 ] && [ "$(wc -c < "$tmp")" -le 94500 ] || exit 1
payload=$(base64 -w 0 "$tmp")
stage=launch
result=$(aa start -a EntryAbility -b @SELF@ --ps hmCatalog "$payload" @SYNC@ 2>&1)
case "$result" in
  *10106102*) stage=locked; exit 1 ;;
  *failed*|*error:*) exit 1 ;;
esac
stage=sent
echo "sent:$((count - 1))"
'''


def script(names, *, include_all=False, sync_id=None, remove=False):
    if bool(names) == include_all:
        raise ValueError('Specify bundle names or explicitly request all packages')
    if not all(re.fullmatch(r'[A-Za-z][A-Za-z0-9_]*(?:\.[A-Za-z0-9_]+)+', s) and
               len(s) <= 128 for s in names):
        raise ValueError('Invalid bundle name')
    if sync_id is not None and not re.fullmatch('[a-f0-9]{16}', sync_id):
        raise ValueError('Invalid request ID')
    if remove and (include_all or not sync_id):
        raise ValueError('Removal requires explicit bundle names and --sync')
    source = "printf '%s\\n' " + ' '.join(dict.fromkeys(names)) if names else 'bm dump -a'
    mode = 'manual'
    if sync_id:
        mode = 'remove' if remove else 'full' if include_all else 'merge'
    return (SCRIPT.replace('@SELF@', BUNDLE).replace('@LIST@', source)
            .replace('@MODE@', mode).replace('@SYNC@', f'--ps hmSync {sync_id}' if sync_id else ''))


def wait_for_sync(sync_id):
    pattern = re.compile(r'CatalogSync ' + re.escape(sync_id) + r':(failed|(?:ok|reload)(?::\d+){4})\b')
    for _ in range(35):
        reply = hdc('shell', f'hilog -x -T HMClash | grep -F "CatalogSync {sync_id}:" | tail -n 1')
        match = pattern.search(reply)
        if match:
            if match[1] == 'failed':
                raise RuntimeError('HMClash rejected the sync. The previous catalog is unchanged.')
            status, added, changed, removed, invalid = match[1].split(':')
            print(f'Synced. Added {added}, changed {changed}, removed {removed}, disabled mappings {invalid}.')
            if status == 'reload':
                raise RuntimeError('Catalog saved. Restart the active VPN to reload it.')
            return
        time.sleep(0.5)
    raise RuntimeError('No confirmation received. Check the installed version and the local catalog on the phone.')


def main():
    parser = argparse.ArgumentParser()
    group = parser.add_mutually_exclusive_group(required=True)
    group.add_argument('--bundles', nargs='+', help='Only the specified bundle names')
    group.add_argument('--all', action='store_true', help='Include all packages listed by bm on this phone')
    group.add_argument('--remove', nargs='+', help='Remove only the named local entries with --sync')
    parser.add_argument('--sync', action='store_true',
                        help='Apply immediately. --bundles merges entries, --all replaces the full local catalog.')
    args = parser.parse_args()
    if args.remove and not args.sync:
        parser.error('--remove requires --sync')
    targets = hdc('list', 'targets').splitlines()
    if len(targets) != 1 or targets[0] == '[Empty]':
        parser.error('Connect exactly one HarmonyOS phone')
    suffix = secrets.token_hex(4)
    sync_id = secrets.token_hex(8) if args.sync else None
    content = script(args.bundles or args.remove or [], include_all=args.all,
                     sync_id=sync_id, remove=bool(args.remove))
    remote = f'/data/local/tmp/hmc-apps-{suffix}.sh'
    with tempfile.TemporaryDirectory() as temp:
        local = Path(temp) / 'apps.sh'
        local.write_bytes(content.encode())
        try:
            transferred = hdc('file', 'send', str(local), remote)
            if '[Fail]' in transferred:
                raise RuntimeError('HDC could not copy the temporary app catalog script.')
            result = hdc('shell', f'sh {remote} 2>&1')
        finally:
            hdc('shell', f'rm -f {remote}')
    failure = re.search(r'failed:(owner|list|metadata|encode|locked|launch)\b', result)
    if failure:
        raise RuntimeError(f'Sync stopped at {failure[1]}. Check the device and requested scope.')
    if not re.fullmatch(r'sent:\d+', result):
        raise RuntimeError('Check bm and aa, or retry with fewer bundle names.')
    if sync_id:
        wait_for_sync(sync_id)
    else:
        print(f'{result}. Open the app picker and tap Import file within three minutes.')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, RuntimeError) as error:
        raise SystemExit(str(error)) from None
