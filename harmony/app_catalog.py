"""Build the standalone public app catalog. Does not read device data or push."""
import argparse
import hashlib
import json
import re
from pathlib import Path


def encode(value):
    return json.dumps(value, ensure_ascii=False, separators=(',', ':')).encode('utf8')


def package(rows, version):
    if type(version) is not int or not 1 <= version <= 0x7fffffff:
        raise ValueError('Invalid catalog version')
    if not isinstance(rows, list) or not 1 <= len(rows) <= 1000:
        raise ValueError('Expected 1 to 1000 apps')
    seen = set()
    for row in rows:
        if not isinstance(row, dict) or set(row) != {'bundle', 'zh', 'en', 'aliases', 'category'}:
            raise ValueError('Unexpected app fields')
        for field, value in row.items():
            if (not isinstance(value, str) or not value or value != value.strip()
                    or len(value.encode('utf-16-le')) > (512 if field == 'aliases' else 256)
                    or re.search(r'[\x00-\x1f\x7f\u202a-\u202e\u2066-\u2069]', value)):
                raise ValueError('Invalid app field')
        bundle = row['bundle']
        if bundle in seen or not re.fullmatch(r'[a-zA-Z][a-zA-Z0-9_]*(\.[a-zA-Z0-9_]+)+', bundle):
            raise ValueError('Invalid or duplicate bundle ID')
        seen.add(bundle)
        if row['category'] not in {'social', 'browser', 'media', 'travel', 'shopping',
                                   'finance', 'work', 'games', 'tools'}:
            raise ValueError('Unknown category')
    digest = hashlib.sha256(encode([1, version, rows])).hexdigest()
    header = encode(dict(schema=1, version=version, sha256=digest))[:-1]
    data = header + b',\n"apps":[\n' + b',\n'.join(map(encode, rows)) + b'\n]}\n'
    if len(data) > 384 * 1024:
        raise ValueError('Catalog exceeds 384 KiB')
    return data


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('source', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--version', required=True, type=int)
    args = parser.parse_args()
    source = json.loads(args.source.read_text(encoding='utf8'))
    if isinstance(source, dict):
        if source.get('schema') != 1 or args.version <= source['version']:
            parser.error('Use schema 1 and a higher version')
        source = source['apps']
    content = package(source, args.version)
    args.output.write_bytes(content)
    print(f'Catalog v{args.version}, {len(source)} apps, {len(content)} bytes')
