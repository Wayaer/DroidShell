#!/usr/bin/env python3
"""Repair literals that a bad rewrite left as `t('key'Original text')`.

The corrupted span is deterministic: the key was inserted in single quotes and
the original body plus its closing quote was left behind. Using the pre-rewrite
backup we can rebuild that exact span and drop the leftover text.
"""

import pathlib
import re
import sys

ROOT = pathlib.Path('/Users/vkey/code/github/DroidShell')
BACKUP = pathlib.Path('/tmp/lib_backup')

CALL = re.compile(
    r"(?<![A-Za-z0-9_.])(tr|trf|t|t\.format)\(\s*"
    r"(?P<q>'''|\"\"\"|'|\")(?P<body>(?:\\.|(?!\2).)*?)(?P=q)",
    re.S,
)

fixed_total = 0
for original in sorted(BACKUP.rglob('*.dart')):
    if 'l10n' in original.parts:
        continue
    rel = original.relative_to(BACKUP)
    target = ROOT / 'lib' / rel
    if not target.exists():
        continue
    src = target.read_text()
    fixed = 0
    for m in CALL.finditer(original.read_text()):
        body, quote_char = m.group('body'), m.group('q')
        pattern = re.compile(r"'([a-z0-9_]+)'" + re.escape(body) + re.escape(quote_char))
        src, n = pattern.subn(lambda mm: "'" + mm.group(1) + "'", src, count=1)
        fixed += n
    if fixed:
        target.write_text(src)
        fixed_total += fixed
        print(f'{rel}: {fixed}')

print('total fixed:', fixed_total)

# any leftover `'key'Text` shapes are corruption we failed to match
leftover = []
for p in (ROOT / 'lib').rglob('*.dart'):
    if 'l10n' in p.parts:
        continue
    for i, line in enumerate(p.read_text().splitlines(), 1):
        if re.search(r"'[a-z0-9_]{4,}'[A-Za-z]", line):
            leftover.append(f'{p}:{i}')
print('leftover suspicious lines:', len(leftover))
for item in leftover[:10]:
    print('  ', item)
sys.exit(0)
