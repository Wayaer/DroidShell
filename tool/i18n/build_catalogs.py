import json, re, pathlib, sys

ROOT = pathlib.Path('/Users/vkey/code/github/DroidShell')
BACKUP = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else '/tmp/lib_backup')

CALL = re.compile(
    r"(?<![A-Za-z0-9_.])(tr|trf|t|t\.format)\(\s*"
    r"(?P<q>'''|\"\"\"|'|\")(?P<body>(?:\\.|(?!\2).)*?)(?P=q)",
    re.S,
)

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

ZH_EXTRA = {
    'android_apps_on_your_computer_droidshell_runs': '电脑上的 Android 应用：DroidShell 在虚拟机中运行，单窗口显示，指针即手指，电脑键盘即 Android 键盘。',
    'android_couldn_t_start': 'Android 无法启动。',
    'how_much_of_your_computer_android_may_use': 'Android 最多可以使用你电脑的多少资源。',
    'let_android_use_this_computer_s_microphone': '允许 Android 使用此电脑的麦克风',
    'share_files_between_your_computer_and_android': '在你的电脑与 Android 之间共享文件。',
    'space_android_uses_and_automatic_clean_up': 'Android 占用的空间，以及自动清理。',
    'your_android_apps_and_installing_apps': '你的 Android 应用，以及安装应用。',
    'android_didn_t_change_1_for_2_3': '未能更改 %2$@ 的 %1$@ 权限：%3$@',
}


def unescape(body: str) -> str:
    return (body.replace("\\'", "'").replace('\\"', '"')
            .replace('\\$', '$').replace('\\\\', '\\'))


def literal(text: str) -> str:
    """Render [text] as a single-quoted Dart string literal."""
    out = text.replace('\\', '\\\\').replace("'", "\\'").replace('$', '\\$')
    return "'" + out + "'"


def slug(text: str) -> str:
    words = re.findall(r'[A-Za-z0-9]+', text.lower())
    out = []
    for word in words[:8]:
        if out and len('_'.join(out + [word])) > 46:
            break
        out.append(word)
    return '_'.join(out) or 'text'


# key -> (english raw literal body, english text)
entries, order = {}, []
for p in sorted(BACKUP.rglob('*.dart')):
    if 'l10n' in p.parts:
        continue
    for m in CALL.finditer(p.read_text()):
        text = unescape(m.group('body'))
        if text not in entries:
            entries[text] = unescape(m.group('body'))
            order.append(text)
for text in EXTRA:
    if text not in entries:
        entries[text] = text
        order.append(text)

used = set()
key_of = {}
for text in order:
    base = slug(text)
    key, n = base, 2
    while key in used:
        key, n = f'{base}_{n}', n + 1
    used.add(key)
    key_of[text] = key

old = {}
raw = (BACKUP / 'l10n' / 'strings_zh.dart').read_text()
for m in re.finditer(r"^  '((?:[^'\\]|\\.)*)':\s*'((?:[^'\\]|\\.)*)',$", raw, re.M):
    old[m.group(1).replace("\\'", "'")] = m.group(2)

pairs = sorted(((key_of[t], t) for t in order), key=lambda kv: kv[0])
(ROOT / 'lib/l10n/strings_en.dart').write_text(
    '// English catalogue, keyed by the symbolic keys used in code.\n\n'
    'const Map<String, String> enStrings = {\n'
    + '\n'.join(f"  '{k}': {literal(entries[t])}," for k, t in pairs)
    + '\n};\n')

zh_lines, missing = [], []
for key, text in pairs:
    value = old.get(text)
    if value is None:
        value = ZH_EXTRA.get(key)
    if value is None:
        missing.append((key, text))
        continue
    zh_lines.append(f"  '{key}': {literal(unescape(value))},")
(ROOT / 'lib/l10n/strings_zh.dart').write_text(
    '// Simplified Chinese catalogue, keyed by the symbolic keys used in code.\n\n'
    'const Map<String, String> zhStrings = {\n' + '\n'.join(zh_lines) + '\n};\n')

print(f'keys {len(pairs)}, translated {len(zh_lines)}, missing {len(missing)}')
for key, text in missing:
    print('  missing', key, '|', text[:60])
(ROOT / 'build/l10n_missing.json').write_text(json.dumps(missing, ensure_ascii=False, indent=1))
