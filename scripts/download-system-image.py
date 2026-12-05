#!/usr/bin/env python3
"""直接从 Google 仓库下载 Android 系统镜像并解包，绕过 sdkmanager。

用法:
    scripts/download-system-image.py <api> <tag> <abi> <dest-dir> [--print-url]

例:
    scripts/download-system-image.py 35 default arm64-v8a build/images

sdkmanager 在新版仓库元数据上会报 "Tag mismatch!"，因此这里自己解析
sys-img2-3.xml，拿到 zip 直链后下载、校验 SHA-1、解包，并补上
source.properties（应用靠它识别 API level / tag / ABI）。

最后一行输出解包后的镜像目录，方便 CI 直接取用。
"""
import argparse
import hashlib
import os
import shutil
import sys
import urllib.request
import xml.etree.ElementTree as ET
import zipfile

BASE = 'https://dl.google.com/android/repository/'
# 不同 tag 在仓库里的目录名不同：default 落在 sys-img/android/ 下。
REPO_DIR = {
    'default': 'android',
    'google_apis': 'google_apis',
    'google_apis_playstore': 'google_apis_playstore',
}


def find_archive(api: str, tag: str, abi: str):
    repo = REPO_DIR.get(tag, tag)
    url = f'{BASE}sys-img/{repo}/sys-img2-3.xml'
    with urllib.request.urlopen(url, timeout=60) as response:
        root = ET.fromstring(response.read())
    want = f'system-images;android-{api};{tag};{abi}'
    for package in root.iter('remotePackage'):
        if package.get('path') != want:
            continue
        revision = package.findtext('revision/major') or '1'
        for archive in package.iter('archive'):
            name = archive.findtext('complete/url')
            if not name:
                continue
            return (
                f'{BASE}sys-img/{repo}/{name}',
                int(archive.findtext('complete/size') or 0),
                (archive.findtext('complete/checksum') or '').strip(),
                revision,
            )
    raise SystemExit(f'package not found: {want}')


def download(url: str, dest: str, size: int) -> None:
    for attempt in range(1, 4):
        try:
            request = urllib.request.Request(url, headers={'User-Agent': 'droidshell/1.0'})
            with urllib.request.urlopen(request, timeout=180) as response, open(dest, 'wb') as out:
                shutil.copyfileobj(response, out, 1 << 20)
            actual = os.path.getsize(dest)
            if size and actual != size:
                raise IOError(f'size mismatch: got {actual}, want {size}')
            return
        except Exception as error:  # noqa: BLE001 - 重试后仍失败才抛出
            if attempt == 3:
                raise
            print(f'download retry {attempt}: {error}', file=sys.stderr)


def sha1_of(path: str) -> str:
    digest = hashlib.sha1()
    with open(path, 'rb') as handle:
        for chunk in iter(lambda: handle.read(1 << 20), b''):
            digest.update(chunk)
    return digest.hexdigest()


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('api')
    parser.add_argument('tag')
    parser.add_argument('abi')
    parser.add_argument('dest')
    parser.add_argument('--print-url', action='store_true')
    args = parser.parse_args()

    url, size, checksum, revision = find_archive(args.api, args.tag, args.abi)
    print(f'{url} ({size / 1e6:.0f} MB)', file=sys.stderr)
    if args.print_url:
        print(url)
        return 0

    os.makedirs(args.dest, exist_ok=True)
    zip_path = os.path.join(args.dest, f'{args.tag}-{args.abi}-{args.api}.zip')
    download(url, zip_path, size)
    if checksum and sha1_of(zip_path).lower() != checksum.lower():
        raise SystemExit(f'checksum mismatch for {zip_path}')

    with zipfile.ZipFile(zip_path) as archive:
        archive.extractall(args.dest)
    os.remove(zip_path)

    image_dir = None
    for entry in os.scandir(args.dest):
        if entry.is_dir() and os.path.isfile(os.path.join(entry.path, 'system.img')):
            image_dir = entry.path
            break
    if image_dir is None:
        raise SystemExit(f'system.img not found under {args.dest}')

    # 应用通过 source.properties 识别 API level / tag / ABI。
    with open(os.path.join(image_dir, 'source.properties'), 'w', encoding='utf-8') as props:
        props.write(
            f'Pkg.Path=system-images;android-{args.api};{args.tag};{args.abi}\n'
            f'Pkg.Revision={revision}\n'
        )
    print(image_dir)
    return 0


if __name__ == '__main__':
    sys.exit(main())
