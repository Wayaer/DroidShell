// 下载 Android 镜像并汇报进度。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:droidshell/core/host/config.dart';

class Downloader {
  /// 把 [url] 下载到 [destination]，自动跟随重定向，可选校验 SHA-256 摘要
  /// （GitHub release 里形如 "sha256:..."）。
  static Future<File> download(
    Uri url,
    File destination, {
    String? sha256Digest,
    void Function(double progress, int received, int total)? progress,
    void Function()? cancelled,
  }) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(url);
      request.followRedirects = true;
      request.headers.set(HttpHeaders.userAgentHeader, 'DroidShell');
      final response = await request.close();
      if (response.statusCode != HttpStatus.ok) {
        throw HttpException(
          'Download failed (${response.statusCode})',
          uri: url,
        );
      }

      final total = response.contentLength;
      final sink = destination.openWrite();
      // 边写盘边喂给 SHA-256，避免为了校验再把几 GB 的文件读一遍。
      final digestSink = _DigestSink();
      final sha = sha256.startChunkedConversion(digestSink);
      var received = 0;

      try {
        await for (final chunk in response) {
          sink.add(chunk);
          sha.add(chunk);
          received += chunk.length;
          progress?.call(total > 0 ? received / total : 0, received, total);
        }
        await sink.flush();
      } finally {
        await sink.close();
      }
      sha.close();

      if (sha256Digest != null && sha256Digest.startsWith('sha256:')) {
        final expected = sha256Digest.substring('sha256:'.length).toLowerCase();
        final actual = digestSink.value.toString().toLowerCase();
        // 校验失败立刻删文件，否则坏包会一直占着几 GB 空间。
        if (actual != expected) {
          await destination.delete();
          throw const HttpException(
            'The downloaded file is damaged (checksum mismatch).',
          );
        }
      }
      return destination;
    } finally {
      client.close(force: true);
    }
  }

  /// 从配置的仓库里挑 Android 系统镜像 zip。
  /// [version] 不传时用 [AppConfig.preferredImageVersion]；架构始终按本机自动匹配。
  static Future<ImageRelease?> latestImage({String? version}) async {
    final client = HttpClient();
    try {
      final request = await client.getUrl(
        Uri.parse(
          'https://api.github.com/repos/${AppConfig.imageRepository}/releases?per_page=20',
        ),
      );
      request.headers.set(HttpHeaders.userAgentHeader, AppConfig.displayName);
      final response = await request.close();
      if (response.statusCode == HttpStatus.ok) {
        final body = await response.transform(const Utf8Decoder()).join();
        // GitHub 的 releases 接口返回的是 JSON 数组文本，必须先解析；
        // 之前直接把它当 List 遍历，类型转换必然抛错，于是永远“找不到可下载镜像”。
        final releases = jsonDecode(body) as List<dynamic>;
        final found = <ImageRelease>[];
        for (final release in releases) {
          final assets =
              (release as Map<String, dynamic>)['assets'] as List<dynamic>? ??
              [];
          for (final asset in assets) {
            final map = asset as Map<String, dynamic>;
            final name = map['name'] as String? ?? '';
            if (!name.startsWith(AppConfig.imageAssetPrefix)) continue;
            if (!name.endsWith('.zip')) continue;
            found.add(
              ImageRelease(
                repository: AppConfig.imageRepository,
                tag: release['tag_name'] as String? ?? '',
                assetName: name,
                url: Uri.parse(map['browser_download_url'] as String),
                size: (map['size'] as num?)?.toInt() ?? 0,
                digest: map['digest'] as String?,
              ),
            );
          }
        }
        if (found.isEmpty) return null;
        // 仓库里同时有 15 / 16 / 17，以及 arm64 / x86_64 两种架构；
        // 优先「所选版本 + 本机架构」，再退到所选版本，最后任意一个。
        final wanted = version ?? AppConfig.preferredImageVersion;
        final versionPrefix = '${AppConfig.imageAssetPrefix}$wanted-';
        final exactPrefix = '$versionPrefix${AppConfig.hostImageArch}-';
        for (final release in found) {
          if (release.assetName.startsWith(exactPrefix)) return release;
        }
        for (final release in found) {
          if (release.assetName.startsWith(versionPrefix)) return release;
        }
        return found.first;
      }
    } catch (_) {
      return null;
    } finally {
      client.close(force: true);
    }
    return null;
  }
}

class ImageRelease {
  const ImageRelease({
    required this.repository,
    required this.tag,
    required this.assetName,
    required this.url,
    required this.size,
    this.digest,
  });

  final String repository;
  final String tag;
  final String assetName;
  final Uri url;
  final int size;
  final String? digest;
}

class _DigestSink implements Sink<Digest> {
  Digest? value;

  @override
  void add(Digest data) {
    value = data;
  }

  @override
  void close() {}
}
