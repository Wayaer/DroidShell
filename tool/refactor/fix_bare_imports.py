#!/usr/bin/env python3
"""Second pass: rewrite bare relative imports (no leading ./) after the split."""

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

inverse = {new: old for old, new in MOVES.items()}
PATTERN = re.compile(r"""(?P<pre>\b(?:import|export|part)\s+')(?P<path>[^']+)(?P<post>')""")

changed = 0
for path in LIB.rglob('*.dart'):
    rel_new = path.relative_to(LIB).as_posix()
    rel_old = inverse.get(rel_new, rel_new)
    text = path.read_text()

    def fix(match):
        imported = match.group('path')
        if imported.startswith(('dart:', 'package:', '.', '/')):
            return match.group(0)
        target_old = posixpath.normpath(posixpath.join(posixpath.dirname(rel_old), imported))
        target_new = MOVES.get(target_old, target_old)
        new_rel = posixpath.relpath(target_new, posixpath.dirname(rel_new))
        return match.group('pre') + new_rel + match.group('post')

    updated = PATTERN.sub(fix, text)
    if updated != text:
        path.write_text(updated)
        changed += 1

print('bare imports fixed in', changed, 'files')
