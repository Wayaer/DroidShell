#!/usr/bin/env python3
"""Finish the Swift merge: drop merged files and update the Xcode project."""

import pathlib

RUNNER = pathlib.Path('macos/Runner')
PROJECT = pathlib.Path('macos/Runner.xcodeproj/project.pbxproj')

MERGED_AWAY = ['HostFfi.swift', 'Shell.swift', 'WindowChrome.swift', 'Dialogs.swift']
RENAMED = ('Dialogs.swift', 'FileActions.swift')

for name in MERGED_AWAY:
    path = RUNNER / name
    if path.exists():
        path.unlink()
        print('removed', name)

text = PROJECT.read_text()
kept = [line for line in text.splitlines(keepends=True)
        if not any(name in line for name in MERGED_AWAY)]
print('project lines dropped:', len(text.splitlines()) - len(kept))
text = ''.join(kept).replace(RENAMED[0], RENAMED[1])
PROJECT.write_text(text)
print('project updated')
