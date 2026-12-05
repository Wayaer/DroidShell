// 所有落盘位置的唯一来源。
//
//   macOS:   ~/Library/Application Support/DroidShell/
//   Windows: %APPDATA%\DroidShell\
//
// 目录结构与旧 macOS 应用保持一致：adbkey、status.json、apps.json、icons/、
// rom/<name>/、vm/、downloads/。
//
// 注意 runtime 目录在系统临时目录下，用来放 qemu-img 转换时的中转文件，
// 可以随时被清掉，不存在持久化语义。

import 'dart:io';

import 'package:path/path.dart' as p;

import 'package:droidshell/core/host/config.dart';

class DroidShellPaths {
  static Directory get support {
    final base = _baseDirectory();
    return _ensure(p.join(base, AppConfig.supportFolderName));
  }

  static String _baseDirectory() {
    final env = Platform.environment;
    if (AppConfig.isWindows) {
      return env['APPDATA'] ?? p.join(env['USERPROFILE'] ?? '.', 'AppData', 'Roaming');
    }
    return p.join(env['HOME'] ?? '.', 'Library', 'Application Support');
  }

  static File get adbKey => File(p.join(support.path, 'adbkey'));
  static File get status => File(p.join(support.path, 'status.json'));
  static File get apps => File(p.join(support.path, 'apps.json'));
  static Directory get icons => _ensure(p.join(support.path, 'icons'));
  static Directory get rom => _ensure(p.join(support.path, 'rom'));
  static Directory get vm => _ensure(p.join(support.path, 'vm'));
  /// emulator 的 AVD 配置（`<name>.ini` + `<name>.avd/config.ini`）。
  static Directory get avd => _ensure(p.join(support.path, 'avd'));
  static Directory get downloads => _ensure(p.join(support.path, 'downloads'));
  static Directory get runtime => _ensure(p.join(Directory.systemTemp.path, 'droidshell'));

  static File icon(String package) => File(p.join(icons.path, '$package.png'));

  /// 每次访问都确保目录存在：调用方可以放心直接写文件。
  static Directory _ensure(String path) {
    final directory = Directory(path);
    if (!directory.existsSync()) {
      directory.createSync(recursive: true);
    }
    return directory;
  }
}
