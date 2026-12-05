#!/usr/bin/env python3
"""Split lib/core into domain folders and rewrite the relative imports."""

import pathlib
import posixpath
import re

LIB = pathlib.Path('lib')

MOVES = {
    'core/vm_profile.dart': 'core/vm/vm_profile.dart',
    'core/qmp_client.dart': 'core/vm/qmp_client.dart',
    'core/android_image.dart': 'core/vm/android_image.dart',
    'core/grub_environment.dart': 'core/vm/grub_environment.dart',
    'core/downloader.dart': 'core/vm/downloader.dart',
    'core/zip_extractor.dart': 'core/vm/zip_extractor.dart',
    'core/android_setup.dart': 'core/device/android_setup.dart',
    'core/package_installer.dart': 'core/device/package_installer.dart',
    'core/notification_relay.dart': 'core/device/notification_relay.dart',
    'core/permissions.dart': 'core/device/permissions.dart',
    'core/performance.dart': 'core/device/performance.dart',
    'core/storage_janitor.dart': 'core/device/storage_janitor.dart',
    'core/android_app.dart': 'core/app/android_app.dart',
    'core/app_catalog.dart': 'core/app/app_catalog.dart',
    'core/config.dart': 'core/host/config.dart',
    'core/paths.dart': 'core/host/paths.dart',
}

PATTERN = re.compile(r"""(?P<pre>\b(?:import|export|part)\s+')(?P<path>\.{1,2}/[^']+)(?P<post>')""")

old_to_new = {}
for path in LIB.rglob('*.dart'):
    rel = path.relative_to(LIB).as_posix()
    old_to_new[rel] = MOVES.get(rel, rel)
new_to_old = {new: old for old, new in old_to_new.items()}

for old, new in MOVES.items():
    source, target = LIB / old, LIB / new
    target.parent.mkdir(parents=True, exist_ok=True)
    source.rename(target)


def rewrite(path: pathlib.Path, rel_new: str, rel_old: str) -> int:
    text = path.read_text()

    def fix(match):
        target_old = posixpath.normpath(posixpath.join(posixpath.dirname(rel_old), match.group('path')))
        target_new = old_to_new.get(target_old, target_old)
        new_rel = posixpath.relpath(target_new, posixpath.dirname(rel_new))
        return match.group('pre') + new_rel + match.group('post')

    updated = PATTERN.sub(fix, text)
    if updated != text:
        path.write_text(updated)
        return 1
    return 0


changed = 0
for path in LIB.rglob('*.dart'):
    rel_new = path.relative_to(LIB).as_posix()
    changed += rewrite(path, rel_new, new_to_old[rel_new])

for path in pathlib.Path('test').rglob('*.dart'):
    rel = path.relative_to(pathlib.Path('.')).as_posix()
    changed += rewrite(path, rel, rel)

print(f'moved {len(MOVES)} files, rewrote imports in {changed} files')
