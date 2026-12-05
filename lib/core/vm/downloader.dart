// 下载 Android 镜像并汇报进度。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'package:droidshell/core/host/config.dart';

/// 下载取消令牌：UI 点“取消”后，[Downloader.download] 会中断并把半成品删掉。
class CancelToken {
  bool _cancelled = false;

  bool get isCancelled => _cancelled;

  void cancel() => _cancelled = true;
}

/// 用户主动取消下载。与真正的下载失败区分开，避免弹出错误提示。
class DownloadCancelled implements Exception {
  const DownloadCancelled();

  @override
  String toString() => 'Download cancelled';
}

class Downloader {
  /// 把 [url] 下载到 [destination]，自动跟随重定向，可选校验 SHA-256 摘要
  /// （GitHub release 里形如 "sha256:..."）。
  static Future<File> download(
    Uri url,
    File destination, {
    String? sha256Digest,
    void Function(double progress, int received, int total)? progress,
    CancelToken? cancelToken,
  }) async {
    final client = await _createClient();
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
      var cancelled = false;

      try {
        await for (final chunk in response) {
          // 每收一块检查一次，取消后跳出循环即可断开连接。
          if (cancelToken?.isCancelled ?? false) {
            cancelled = true;
            break;
          }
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

      if (cancelled) {
        // 半成品留着会被下次误当成完整镜像，取消时顺手删掉。
        await destination.delete();
        throw const DownloadCancelled();
      }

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

  /// 创建一个走代理的 HttpClient。
  /// Dart 默认直连、不读系统代理，国内访问 GitHub 的 release 资源域名经常直接超时，
  /// 所以按「环境变量 → macOS 系统代理 → 直连」的顺序取一个 HTTP 代理。
  static Future<HttpClient> _createClient() async {
    final client = HttpClient();
    final proxy = await _proxy();
    if (proxy != null) client.findProxy = (_) => 'PROXY $proxy';
    return client;
  }

  static Future<String?> _proxy() async {
    final fromEnv = _envProxy();
    if (fromEnv != null) return fromEnv;
    if (!Platform.isMacOS) return null;
    return _macProxy();
  }

  /// 环境变量里常见写法是 http://127.0.0.1:7890；
  /// HttpClient 只认 host:port，且不支持 SOCKS，所以先归一化。
  static String? _envProxy() {
    for (final name in [
      'HTTPS_PROXY',
      'https_proxy',
      'HTTP_PROXY',
      'http_proxy',
      'ALL_PROXY',
      'all_proxy',
    ]) {
      final proxy = _normalizeProxy(Platform.environment[name]);
      if (proxy != null) return proxy;
    }
    return null;
  }

  static String? _normalizeProxy(String? value) {
    var proxy = value?.trim() ?? '';
    if (proxy.isEmpty) return null;
    final schemeEnd = proxy.indexOf('://');
    if (schemeEnd >= 0) {
      final scheme = proxy.substring(0, schemeEnd).toLowerCase();
      if (scheme != 'http' && scheme != 'https') return null;
      proxy = proxy.substring(schemeEnd + 3);
    }
    proxy = proxy.split('/').first;
    // user:pass@host:port 的认证部分 HttpClient 用不上，去掉免得端口解析失败。
    final at = proxy.lastIndexOf('@');
    if (at >= 0) proxy = proxy.substring(at + 1);
    final colon = proxy.lastIndexOf(':');
    if (colon <= 0) return null;
    if (int.tryParse(proxy.substring(colon + 1)) == null) return null;
    return proxy;
  }

  /// macOS 的系统代理存在 SystemConfiguration 里，`scutil --proxy` 能直接读出来。
  /// 读不到就返回 null 走直连，不影响没开代理的用户。
  static Future<String?> _macProxy() async {
    try {
      final result = await Process.run('scutil', ['--proxy']);
      if (result.exitCode != 0) return null;
      final values = <String, String>{};
      for (final line in (result.stdout as String).split('\n')) {
        final colon = line.indexOf(':');
        if (colon <= 0) continue;
        values[line.substring(0, colon).trim()] = line.substring(colon + 1).trim();
      }
      for (final scheme in ['HTTPS', 'HTTP']) {
        if (values['${scheme}Enable'] != '1') continue;
        final host = values['${scheme}Proxy'];
        final port = values['${scheme}Port'];
        if (host == null || port == null || host.isEmpty) continue;
        return '$host:$port';
      }
    } catch (_) {
      // 没有 scutil 或被沙箱挡住时静默回退到直连。
    }
    return null;
  }

  /// 从配置的仓库里挑 Android 系统镜像 zip。
  /// [version] 不传时用 [AppConfig.preferredImageVersion]；架构始终按本机自动匹配。
  static Future<ImageRelease?> latestImage({String? version}) async {
    final client = await _createClient();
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
