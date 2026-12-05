// 从电脑上安装 Android 应用。
//
//   .apk            直接流式写入 `cmd package install -S <size>`
//   .apks / .apkm   分片 APK 的 zip：合并成一个 install session 提交
//   .xapk           同样是分片 APK 的 zip（其中的 OBB 数据尚未支持）
//
// 分片包必须走 install-create / install-write / install-commit 三步，
// 否则 Android 会因为缺少 base 或 split 校验失败而拒绝安装。

import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/core/adb/adb_connection.dart';
import 'package:droidshell/core/vm/zip_extractor.dart';

class PackageInstaller {
  static const List<String> fileExtensions = ['apk', 'apks', 'apkm', 'xapk'];

  static bool canInstall(File file) =>
      fileExtensions.contains(p.extension(file.path).replaceFirst('.', '').toLowerCase());

  static Future<void> install(File file, AdbConnection adb, {void Function(double)? progress}) async {
    final extension = p.extension(file.path).replaceFirst('.', '').toLowerCase();
    switch (extension) {
      case 'apk':
        final output = await adb.execWithFile(
          'cmd package install -r -S ${await file.length()}',
          file,
          progress: progress,
        );
        if (!output.contains('Success')) throw AdbError(_explain(output));
      case 'apks':
      case 'apkm':
      case 'xapk':
        await _installBundle(file, adb, progress: progress);
      default:
        throw AdbError(tr('this_file_type_cannot_be_installed_use_apk'));
    }
  }

  static Future<void> _installBundle(File file, AdbConnection adb, {void Function(double)? progress}) async {
    final folder = await Directory.systemTemp.createTemp('droidshell-install-');
    try {
      // 解压占整体进度的前 30%，后面 70% 留给逐个分片写入。
      final extracted = await ZipExtractor.extract(file, folder, progress: (value) => progress?.call(value * 0.3));
      final apks = extracted
          .where((entry) => entry.path.toLowerCase().endsWith('.apk'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
      if (apks.isEmpty) throw AdbError(tr('there_are_no_apk_files_in_this_archive'));

      var total = 0;
      for (final apk in apks) {
        total += await apk.length();
      }
      // 先按总大小开一个 session，命令输出里的 [123] 就是 session id。
      final created = await adb.execString('cmd package install-create -r -S $total');
      final session = RegExp(r'\[(\d+)\]').firstMatch(created)?.group(1);
      if (session == null) throw AdbError(_explain(created));

      var written = 0;
      for (var index = 0; index < apks.length; index++) {
        final apk = apks[index];
        final size = await apk.length();
        final base = written;
        final output = await adb.execWithFile(
          'cmd package install-write -S $size $session ${index}_${p.basename(apk.path)} -',
          apk,
          progress: (value) => progress?.call(0.3 + 0.7 * (base + value * size) / total),
        );
        if (output.contains('Failure')) throw AdbError(_explain(output));
        written += size;
      }

      final committed = await adb.execString('cmd package install-commit $session');
      if (!committed.contains('Success')) throw AdbError(_explain(committed));
      progress?.call(1);
    } finally {
      try {
        await folder.delete(recursive: true);
      } catch (_) {}
    }
  }

  /// 把 pm 的英文错误码翻成用户能看懂的提示；认不出来的就原样带出。
  static String _explain(String output) {
    if (output.contains('INSTALL_FAILED_NO_MATCHING_ABIS')) {
      return tr('this_app_is_built_only_for_a_different');
    }
    if (output.contains('INSTALL_FAILED_OLDER_SDK')) return tr('this_app_needs_a_newer_version_of_android');
    if (output.contains('INSTALL_FAILED_UPDATE_INCOMPATIBLE')) {
      return tr('a_different_build_of_this_app_is_already');
    }
    if (output.contains('INSTALL_FAILED_INSUFFICIENT_STORAGE')) return tr('android_is_out_of_storage_space');
    return trf('android_couldn_t_install_the_app_n', [output]);
  }
}
