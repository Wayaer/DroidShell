#!/usr/bin/env python3
"""Turn the privacy category labels into keys and add their catalogue entries."""

import pathlib
import re

ROOT = pathlib.Path('/Users/vkey/code/github/DroidShell')
EN = ROOT / 'lib/l10n/strings_en.dart'
ZH = ROOT / 'lib/l10n/strings_zh.dart'
PERMISSIONS = ROOT / 'lib/core/permissions.dart'

ENTRY = re.compile(r"^  '((?:\\.|[^'\\])*)': '((?:\\.|[^'\\])*)',$", re.M)


def slug(text):
    words = re.findall(r'[A-Za-z0-9]+', text.lower())
    out = []
    for word in words[:8]:
        if out and len('_'.join(out + [word])) > 46:
            break
        out.append(word)
    return '_'.join(out) or 'text'


def literal(text):
    return "'" + text.replace('\\', '\\\\').replace("'", "\\'").replace('$', '\\$') + "'"


def unescape(body):
    return (body.replace("\\'", "'").replace('\\"', '"')
            .replace('\\$', '$').replace('\\\\', '\\'))


en_raw, zh_raw = EN.read_text(), ZH.read_text()
en = {unescape(k): unescape(v) for k, v in ENTRY.findall(en_raw)}
zh = {unescape(k): unescape(v) for k, v in ENTRY.findall(zh_raw)}
old = {}
for k, v in ENTRY.findall((pathlib.Path('/tmp/lib_backup/l10n/strings_zh.dart')).read_text()):
    old[unescape(k)] = unescape(v)

src = PERMISSIONS.read_text()
rows = re.findall(r"^(\s+\w+\()'((?:\\.|[^'\\])*)', '([^']*)', '((?:\\.|[^'\\])*)',", src, re.M)

added_en, added_zh, replaced = [], [], 0
for _indent, title_raw, symbol, detail_raw in rows:
    for raw in (title_raw, detail_raw):
        text = unescape(raw)
        base = slug(text)
        key, n = base, 2
        while key in en and en[key] != text:
            key, n = f'{base}_{n}', n + 1
        if key not in en:
            en[key] = text
            added_en.append((key, text))
        if key not in zh:
            translation = old.get(text)
            if translation is None:
                translation = text
                print('  no translation for:', text)
            zh[key] = translation
            added_zh.append((key, translation))
        literal_old = "'" + raw + "'"
        if src.count(literal_old) >= 1:
            src = src.replace(literal_old, "'" + key + "'", 1)
            replaced += 1

PERMISSIONS.write_text(src)

if added_en:
    lines = ''.join(f"  '{k}': {literal(v)},\n" for k, v in added_en)
    EN.write_text(en_raw.replace('\n};\n', '\n' + lines + '};\n'))
if added_zh:
    lines = ''.join(f"  '{k}': {literal(v)},\n" for k, v in added_zh)
    ZH.write_text(zh_raw.replace('\n};\n', '\n' + lines + '};\n'))

print(f'replaced {replaced} literals, added {len(added_en)} en / {len(added_zh)} zh entries')
