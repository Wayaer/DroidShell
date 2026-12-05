#!/usr/bin/env python3
"""Rewrite every relative import/export in lib/ to a package: URI."""

import pathlib
import posixpath
import re

LIB = pathlib.Path('lib')
PACKAGE = 'package:droidshell/'

PATTERN = re.compile(r"""(?P<pre>\b(?:import|export|part)\s+')(?P<path>[^']+)(?P<post>')""")


def rewrite(path: pathlib.Path, text: str) -> tuple[str, int]:
    rel = path.relative_to(LIB).as_posix()

    def fix(match):
        imported = match.group('path')
        if imported.startswith(('dart:', 'package:', '/')):
            return match.group(0)
        target = posixpath.normpath(posixpath.join(posixpath.dirname(rel), imported))
        return match.group('pre') + PACKAGE + target + match.group('post')

    updated = PATTERN.sub(fix, text)
    return updated, sum(1 for _ in PATTERN.finditer(text))


changed = 0
sites = 0
for path in LIB.rglob('*.dart'):
    text = path.read_text()
    updated, count = rewrite(path, text)
    if updated != text:
        path.write_text(updated)
        changed += 1
        sites += count

print(f'files rewritten: {changed}')
