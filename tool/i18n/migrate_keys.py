#!/usr/bin/env python3
"""Rewrite English-as-key localization calls into symbolic keys.

Usage:
  migrate_keys.py preview lib/ui/pages.dart   # show what would change
  migrate_keys.py apply                       # rewrite every lib/**.dart
  migrate_keys.py report                      # key map + untranslated texts

The key of a string is a readable slug of its English text, so the mapping is
stable: the same English text always produces the same key.
"""

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
LIB = ROOT / 'lib'
L10N = LIB / 'l10n'

CALL = re.compile(
    r"(?<![A-Za-z0-9_.])(tr|trf|t|t\.format)\(\s*"
    r"(?P<q>'''|\"\"\"|'|\")(?P<body>(?:\\.|(?!\2).)*?)(?P=q)",
    re.S,
)

# Strings that reach tr() through a model field rather than a literal argument.
EXTRA = [
    'Not set up', 'Off', 'Starting…', 'Running', 'Turning off…', 'Stopped with an error',
    'Power Saver', 'Smart', 'Standard', 'Performance',
    'Saving power', 'Balanced',
    'Automatic', 'As needed', 'Continuous',
    'Smart, Standard and Performance keep Android ready. Smart drops to Power Saver when idle. Power Saver turns Android off when no app is open.',
    'Android starts when you open an Android app and turns off after the minutes you set. The first open takes longer.',
    'Android stays ready in the background, so apps open quickly. Uses more memory and battery. Power Saver still turns it off when no app is open.',
    'System', 'Apps', 'Privacy', 'Files', 'Storage', 'Advanced', 'About', 'Resources',
    'Start Android, keep it ready in the background, and choose what happens when the last app closes.',
    'How much of your computer Android may use.',
    'Your Android apps and installing apps.',
    'Which Android apps may use the camera, microphone, location and more.',
    'Share files between your computer and Android.',
    'Space Android uses, and automatic clean-up.',
    'Developer mode, ADB, the Android image, logs and reset.',
    'Version, licences and acknowledgements.',
]

MODEL_FILES = ['core/status.dart', 'core/performance.dart', 'core/settings.dart', 'ui/settings_window.dart']


def unescape(body: str) -> str:
    return body.replace("\\'", "'").replace('\\"', '"').replace('\\\\', '\\')


def slug(text: str) -> str:
    words = re.findall(r'[A-Za-z0-9]+', text.lower())
    out = []
    for word in words[:8]:
        if out and len('_'.join(out + [word])) > 46:
            break
        out.append(word)
    return '_'.join(out) or 'text'


def dart_files():
    return [p for p in LIB.rglob('*.dart') if 'l10n' not in p.parts]


def build_map():
    texts, order = {}, []
    for p in dart_files():
        for m in CALL.finditer(p.read_text()):
            text = unescape(m.group('body'))
            if text not in texts:
                texts[text] = None
                order.append(text)
    for text in EXTRA:
        if text not in texts:
            texts[text] = None
            order.append(text)
    used = set()
    for text in order:
        base = slug(text)
        key, n = base, 2
        while key in used:
            key, n = f'{base}_{n}', n + 1
        used.add(key)
        texts[text] = key
    return texts, order


def rewrite(src: str, texts):
    out, last, hits = [], 0, []
    for m in CALL.finditer(src):
        text = unescape(m.group('body'))
        hits.append((m.group(1), text, texts[text]))
        out.append(src[last:m.start('q')])
        out.append("'" + texts[text] + "'")
        last = m.end('q')
    out.append(src[last:])
    return ''.join(out), hits


def preview(path: str):
    texts, _ = build_map()
    src = (ROOT / path).read_text()
    _, hits = rewrite(src, texts)
    for call, text, key in hits[:15]:
        print(f'{call}: {text[:60]!r} -> {key}')


def apply():
    texts, order = build_map()
    changed = 0
    for p in dart_files():
        src = p.read_text()
        new, hits = rewrite(src, texts)
        changed += len(hits)
        if new != src:
            p.write_text(new)
    for name in MODEL_FILES:
        path = LIB / name
        src = path.read_text()
        for text in EXTRA:
            literal = "'" + text.replace("'", "\\'") + "'"
            if literal in src:
                src = src.replace(literal, "'" + texts[text] + "'")
        path.write_text(src)
    (ROOT / 'build').mkdir(exist_ok=True)
    (ROOT / 'build' / 'l10n_map.json').write_text(json.dumps(texts, ensure_ascii=False, indent=1))
    print(f'keys: {len(texts)}, call sites rewritten: {changed}')


def report():
    texts, order = build_map()
    old = {}
    for m in re.finditer(r"^  '((?:[^'\\]|\\.)*)':\s*'((?:[^'\\]|\\.)*)',$", (L10N / 'strings_zh.dart').read_text(), re.M):
        old[m.group(1).replace("\\'", "'")] = m.group(2)
    missing = [t for t in order if t not in old]
    (ROOT / 'build').mkdir(exist_ok=True)
    (ROOT / 'build' / 'l10n_map.json').write_text(json.dumps(texts, ensure_ascii=False, indent=1))
    (ROOT / 'build' / 'l10n_missing.json').write_text(json.dumps(missing, ensure_ascii=False, indent=1))
    print(f'keys: {len(texts)}, untranslated: {len(missing)}')
    for t in missing:
        print(' -', t[:80])


if __name__ == '__main__':
    command = sys.argv[1] if len(sys.argv) > 1 else 'report'
    if command == 'preview':
        preview(sys.argv[2])
    elif command == 'apply':
        apply()
    else:
        report()
