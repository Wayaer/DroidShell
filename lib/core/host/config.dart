// 各平台共用的编译期配置。
//
// 旧的 macOS 应用从 Info.plist 读这些值；Flutter 版本把它们固定写在这里，
// 让同一次 `flutter build` 在 macOS 与 Windows 上产出一致的产品。

import 'dart:ffi';
import 'dart:io';

class AppConfig {
  static const String displayName = 'DroidShell';
  static const String shortName = 'DS';
  static const String bundleID = 'com.droidshell.app';
  static const String urlScheme = 'droidshell';
  static const String supportFolderName = 'DroidShell';
  static const String version = '1.0.0';
  static const int adbPort = 58526;
  // bridge app 的包名，同时用于它的 ContentProvider（apps.json / notifications.json）。
  static const String bridgePackage = 'com.droidshell.bridge';
  static const String bridgeVersion = '1';

  /// 系统镜像发布在 GitHub Releases 上，由应用在首次启动时下载。
  /// 资源名以 [imageAssetPrefix] 开头，后接 Android 版本与日期。
  static const String imageRepository = 'Wayaer/DroidShell';
  static const String imageAssetPrefix = 'droidshell-android-';

  /// 应用内默认下载的 Android 版本（15）。仓库里还有 16 / 17，可在下载前切换。
  static const String preferredImageVersion = '15';

  /// 可供选择的 Android 版本，对应 Release 里的 15 / 16 / 17 镜像。
  static const List<String> imageVersions = ['15', '16', '17'];

  /// 当前宿主机能原生运行的镜像架构，与发布文件名里的架构后缀一致。
  /// x86_64 的 Windows 必须用 x86_64 镜像，否则 emulator 只能软件模拟 ARM。
  static String get hostImageArch {
    final abi = Abi.current();
    if (abi == Abi.macosArm64 ||
        abi == Abi.windowsArm64 ||
        abi == Abi.linuxArm64 ||
        abi == Abi.iosArm64) {
      return 'arm64';
    }
    return 'x86_64';
  }

  /// Android 报告的厂商 / 机型名。
  static String get deviceName => '$displayName ($shortName)';

  static bool get isMacOS => Platform.isMacOS;
  static bool get isWindows => Platform.isWindows;
  static bool get isLinux => Platform.isLinux;
}
