// Android 系统镜像（Google 官方 emulator 格式）。
//
// 一个镜像就是一个目录，里面至少要有：
//
//   system.img      系统分区
//   vendor.img      虚拟硬件 HAL（含 gfxstream 的 GPU 驱动）
//   kernel-ranchu   内核（老镜像可能叫 kernel-qemu 或 kernel）
//   ramdisk.img     引导 ramdisk
//
// emulator 通过 AVD 的 config.ini 把 image.sysdir.1 指到这个目录，不再需要
// qcow2 覆盖层或 UEFI 变量文件；“恢复出厂”只要删掉运行时数据目录。
//
//   rom/current.json        当前安装的是哪个镜像
//   rom/<name>/...          镜像目录本体（只读使用）
//   vm/...                  emulator 的 userdata / cache（可写，可随时清空）

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/core/host/paths.dart';
import 'package:droidshell/core/vm/zip_extractor.dart';

class AndroidImage {
  AndroidImage({required this.name, required this.directory, required this.installed});

  final String name;
  final Directory directory;
  final DateTime installed;

  /// 交给 AVD 的 image.sysdir.1。
  Directory get systemDir => directory;

  /// 目录名形如 `droidshell-android-15-20260101`，解析成更友好的展示名；
  /// 不符合约定就原样返回目录名。
  String get displayName {
    final parts = name.split('-');
    if (parts.length >= 3 && parts[0] == 'droidshell') {
      final date = parts.last;
      if (date.length == 8) {
        return 'Android ${parts[2]} (${date.substring(0, 4)}-${date.substring(4, 6)}-${date.substring(6, 8)})';
      }
      return 'Android ${parts[2]}';
    }
    return name;
  }

  static File get _manifest => File(p.join(DroidShellPaths.rom.path, 'current.json'));

  /// 首次启动必需、但旧打包脚本会漏掉的文件：userdata 初始化开关、metadata
  /// 分区密钥和动态分区特性开关。
  static const List<String> _bootCriticalFiles = [
    'data/empty_data_disk',
    'encryptionkey.img',
    'advancedFeatures.ini',
  ];

  static AndroidImage? current() {
    try {
      if (!_manifest.existsSync()) return null;
      final json = jsonDecode(_manifest.readAsStringSync()) as Map<String, dynamic>;
      final image = AndroidImage.fromJson(json);
      if (!image.directory.existsSync()) return null;
      return image;
    } catch (_) {
      return null;
    }
  }

  factory AndroidImage.fromJson(Map<String, dynamic> json) {
    final rawInstalled = json['installed'];
    DateTime installed;
    if (rawInstalled is num) {
      // JSONEncoder 会把 Date 写成“自 2001-01-01 起的秒数”（978307200 是它与 Unix 纪元的差）。
      installed = DateTime.fromMillisecondsSinceEpoch(((rawInstalled + 978307200) * 1000).round(), isUtc: true);
    } else {
      installed = DateTime.tryParse(rawInstalled as String? ?? '') ?? DateTime.now();
    }
    return AndroidImage(
      name: json['name'] as String? ?? '',
      directory: Directory(json['directory'] as String? ?? ''),
      installed: installed,
    );
  }

  Map<String, dynamic> toJson() => {
        'name': name,
        'directory': directory.path,
        'installed': installed.millisecondsSinceEpoch / 1000 - 978307200,
      };

  void makeCurrent() {
    _manifest.writeAsStringSync(jsonEncode(toJson()), flush: true);
  }

  /// 抹掉 Android 存下来的一切（应用、数据、设置），只保留镜像本体。
  ///
  /// userdata 不在 vm/ 里：emulator 把 userdata-qemu.img、cache.img 这些运行时
  /// 镜像放在 AVD 目录下，重装镜像后必须一起清掉。留下的旧 userdata 如果没被
  /// 正常格式化，开机就会卡在挂载 /data，表现是一直"启动中"直到超时。
  /// AVD 的 ini / config.ini 每次启动都会重写，删掉也能重新生成。
  static void resetRuntime() {
    _clearDirectory(DroidShellPaths.vm);
    _clearDirectory(DroidShellPaths.avd);
  }

  static void _clearDirectory(Directory directory) {
    try {
      for (final entity in directory.listSync()) {
        try {
          entity.deleteSync(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 彻底删除已安装的镜像，让应用回到“还没有镜像”的初始状态。
  static Future<void> deleteInstalled() async {
    resetRuntime();
    try {
      for (final entity in DroidShellPaths.rom.listSync()) {
        try {
          await entity.delete(recursive: true);
        } catch (_) {}
      }
    } catch (_) {}
  }

  /// 从 zip 安装：先解压到 `rom/.staging-<时间戳>`，找到含 system.img 的目录后
  /// 整体搬到 `rom/<name>/`，中途失败不会留下半套镜像。
  static Future<AndroidImage> install(File source, {void Function(double)? progress}) async {
    if (!source.existsSync()) throw const FileSystemException('The image file is missing.');
    var name = p.basename(source.path);
    if (name.toLowerCase().endsWith('.zip')) name = name.substring(0, name.length - 4);

    final staging = await _staging();
    try {
      await ZipExtractor.extract(source, staging, progress: progress);
      return await _installStaged(staging, name);
    } finally {
      await _removeStaging(staging);
    }
  }

  static Future<AndroidImage> installDirectory(Directory source, {void Function(double)? progress}) async {
    if (!source.existsSync()) throw const FileSystemException('The image folder is missing.');
    final staging = await _staging();
    try {
      await _copyDirectory(source, staging, progress: progress);
      return await _installStaged(staging, p.basename(source.path));
    } finally {
      await _removeStaging(staging);
    }
  }

  static Future<Directory> _staging() async {
    final staging = Directory(p.join(DroidShellPaths.rom.path, '.staging-${DateTime.now().microsecondsSinceEpoch}'));
    await staging.create(recursive: true);
    return staging;
  }

  static Future<void> _removeStaging(Directory staging) async {
    try {
      await staging.delete(recursive: true);
    } catch (_) {}
  }

  static Future<void> _copyDirectory(Directory source, Directory destination,
      {void Function(double)? progress}) async {
    final entities = source.listSync(recursive: true);
    var done = 0;
    for (final entity in entities) {
      final relative = p.relative(entity.path, from: source.path);
      final target = p.join(destination.path, relative);
      if (entity is Directory) {
        await Directory(target).create(recursive: true);
      } else if (entity is File) {
        await File(target).parent.create(recursive: true);
        await entity.copy(target);
      }
      done++;
      progress?.call(entities.isEmpty ? 1 : done / entities.length);
    }
  }

  static Future<AndroidImage> _installStaged(Directory staging, String name) async {
    final root = _locateImageRoot(staging);
    if (root == null) {
      throw tr('this_file_doesn_t_contain_a_droidshell_virtual');
    }
    // 缺这几个文件时 emulator 要么起不来，要么首次启动卡在挂载 /data 直到超时；
    // 在装的时候直接报错，别让用户对着"启动中"等三分钟。
    for (final fileName in _bootCriticalFiles) {
      if (!File(p.join(root.path, fileName)).existsSync()) {
        throw tr('this_image_is_missing_files_needed_to_boot_download_it_again');
      }
    }

    final target = Directory(p.join(DroidShellPaths.rom.path, name));
    if (target.existsSync()) await target.delete(recursive: true);
    await target.create(recursive: true);

    if (p.equals(root.path, staging.path)) {
      // 压缩包里直接就是镜像文件，把 staging 里的条目逐个搬到目标目录。
      for (final entity in staging.listSync()) {
        await entity.rename(p.join(target.path, p.basename(entity.path)));
      }
    } else {
      // 用 rename 移动，避免把几 GB 的镜像再复制一遍。
      await root.rename(target.path);
    }

    // 只保留刚装好的这一套镜像，其余（旧版本、残留 staging）一并清掉，省磁盘。
    for (final entity in DroidShellPaths.rom.listSync()) {
      final entry = p.basename(entity.path);
      if (entry == name || entry == 'current.json' || entry.startsWith('.staging-')) continue;
      try {
        await entity.delete(recursive: true);
      } catch (_) {}
    }

    resetRuntime();
    final image = AndroidImage(name: name, directory: target, installed: DateTime.now());
    image.makeCurrent();
    return image;
  }

  /// 在解压结果里找“最浅的、看起来完整”的镜像目录。
  static Directory? _locateImageRoot(Directory root) {
    if (_isCompleteImage(root)) return root;
    final queue = <Directory>[root];
    while (queue.isNotEmpty) {
      final current = queue.removeAt(0);
      List<FileSystemEntity> entries;
      try {
        entries = current.listSync();
      } catch (_) {
        continue;
      }
      for (final entry in entries) {
        if (entry is Directory) {
          if (_isCompleteImage(entry)) return entry;
          queue.add(entry);
        }
      }
    }
    return null;
  }

  static bool _isCompleteImage(Directory dir) {
    bool has(String fileName) => File(p.join(dir.path, fileName)).existsSync();
    final kernel = has('kernel-ranchu') || has('kernel-qemu') || has('kernel');
    return has('system.img') && has('vendor.img') && has('ramdisk.img') && kernel;
  }
}
