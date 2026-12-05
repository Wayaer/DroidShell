// 统计 Android 占用了多少磁盘，并清理残留文件。
//
// 三段占用：rom/（镜像本体）、vm/（覆盖层与日志）、downloads/ 与 icons/（其他）。

import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/core/host/paths.dart';

class StorageUsage {
  const StorageUsage(this.image, this.androidData, this.other);

  final int image;
  final int androidData;
  final int other;

  int get total => image + androidData + other;
}

class StorageJanitor extends ChangeNotifier {
  StorageJanitor._();

  static final StorageJanitor instance = StorageJanitor._();

  StorageUsage usage = const StorageUsage(0, 0, 0);
  bool isWorking = false;
  String? lastReport;

  Future<void> refreshUsage() async {
    var image = 0;
    var data = 0;
    var other = 0;
    // 逐段累加文件大小；任何一段读失败都不影响其他段，界面显示 0 即可。
    try {
      for (final entity in DroidShellPaths.rom.listSync(recursive: true)) {
        if (entity is File) image += await entity.length();
      }
    } catch (_) {}
    try {
      for (final entity in DroidShellPaths.vm.listSync(recursive: true)) {
        if (entity is File) data += await entity.length();
      }
    } catch (_) {}
    try {
      for (final entity in DroidShellPaths.downloads.listSync(recursive: true)) {
        if (entity is File) other += await entity.length();
      }
      for (final entity in DroidShellPaths.icons.listSync()) {
        if (entity is File) other += await entity.length();
      }
    } catch (_) {}
    usage = StorageUsage(image, data, other);
    notifyListeners();
  }

  /// 立即清理：只删 downloads/ 与 vm/droidshell.log，绝不碰镜像与覆盖层，
  /// 否则会连带把用户装好的 Android 数据删掉。
  Future<void> cleanNow() async {
    if (isWorking) return;
    isWorking = true;
    notifyListeners();
    var removed = 0;
    try {
      for (final entity in DroidShellPaths.downloads.listSync()) {
        try {
          final size = entity is File ? await entity.length() : 0;
          await entity.delete(recursive: true);
          removed += size;
        } catch (_) {}
      }
      final log = File(p.join(DroidShellPaths.vm.path, 'droidshell.log'));
      if (log.existsSync()) {
        removed += await log.length();
        await log.delete();
      }
      lastReport = trf('removed', [_format(removed)]);
    } catch (_) {
      lastReport = tr('nothing_needed_cleaning');
    } finally {
      isWorking = false;
      await refreshUsage();
      notifyListeners();
    }
  }

  static String formatBytes(int bytes) => _format(bytes);

  static String _format(int bytes) {
    if (bytes < 1024) return '$bytes B';
    const units = ['KB', 'MB', 'GB', 'TB'];
    var value = bytes / 1024;
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(value >= 10 ? 0 : 1)} ${units[unit]}';
  }
}
