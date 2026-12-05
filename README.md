# DroidShell for Mac and Windows

一个 Flutter 桌面应用：用 Google 官方的 Android Emulator 在虚拟机里跑 Android，
让 Android 应用在独立的 GPU 加速窗口里打开。macOS 与 Windows 共用同一份 Dart 代码。

本仓库就是完整工程——Dart 代码、各平台原生宿主、Android bridge 应用、打包脚本
与图标全在里面，不依赖仓库之外的任何东西。

## 环境要求

- Flutter 3.50（Dart 3.14），需要 macOS 或 Windows 桌面支持
- Apple 芯片上的 macOS 15 及以上；或启用了 Windows Hypervisor Platform 的
  Windows 10/11 x86_64
- 一份 Android 系统镜像（`droidshell-android-*.zip`），或联网让应用自动下载
- 打包用：Android SDK 里的 `emulator`（由 `macos/scripts/fetch-emulator.sh`
  从本机 SDK 复制到 `build/payload/emulator`）

## 运行

```bash
flutter pub get
flutter run -d macos          # 或：flutter run -d windows
```

首次启动会提示下载 Android 镜像，或手动选择一个镜像 zip / 目录。

## 构建

```bash
# macOS：一条命令产出可直接运行的 app（内置 emulator、编译 NoDockIcon、签名）
flutter build macos --release

# Windows
flutter build windows --release
```

macOS 的 Runner 目标带一个 `Bundle Runtime` 构建阶段，`flutter build macos`
（含 `flutter run -d macos` 的 Debug 构建）结束时会自动调用
`macos/scripts/bundle-runtime.sh`：把 `build/payload/emulator` 复制进应用的
`Contents/Helpers/emulator`，把 `macos/Runner/NoDockIcon.m` 编译成
`Contents/Helpers/NoDockIcon.dylib`，复制 `assets/bridge.apk`，再对随包分发的
emulator 重新做 ad-hoc 签名（去掉 hardened runtime，让窗口辅助 dylib 能被注入），
最后交给 Xcode 用 `DroidShell.entitlements` 签整个 app。无需再手动执行脚本；该脚本
也支持独立运行（`./macos/scripts/bundle-runtime.sh [path/to/droidshell.app]`）。

emulator 运行时本身由 `macos/scripts/fetch-emulator.sh` 一次性复制到
`build/payload/emulator`。这个目录缺失时，Release 构建会直接报错提示先跑它，
Debug 构建则允许回退到本机 Android SDK 里的 emulator 方便开发。

### 图形加速

emulator 用 `-gpu host` 启动：guest 的 OpenGL / Vulkan 调用经 gfxstream 转发到
宿主 GPU，而不是在 guest 里用 SwiftShader 软件渲染。系统镜像自带 gfxstream 的
GPU 驱动，这也是流畅度的来源。

## 目录结构

```text
lib/
  core/          状态机与编排（controller、settings、status）
    adb/         ADB 连接、密钥与文件同步
    device/      通过 ADB 操作 Android：初始化、装包、通知、权限、性能、清理
    vm/          emulator 画像、AVD 生成、镜像、下载与解压
    app/         Android 应用模型与目录
    host/        本机路径与配置
  host/          dart:ffi 客户端（两个平台共用同一套 C ABI）
  ui/            设置窗口、八个页面、引导页、组件与主题
  l10n/          文案 key 与各语言词表
  main.dart      MaterialApp：主题、语言、本地化委托
bridge/          Android bridge 应用（内容提供者 + 通知转发）
  build.sh       用 SDK 命令行工具生成 assets/bridge.apk
scripts/
  package-image.sh  把系统镜像目录打成可发布到 Releases 的 zip
macos/
  Runner/        Swift 宿主：HostBridge 负责方法分发并导出 C ABI，
                 VirtualMachine 管 emulator 进程，Tray／Notifications／Autostart／
                 FileActions 提供系统集成，MainFlutterWindow 管窗口与 Dock 行为，
                 AppDelegate 处理 URL 与文件打开
  scripts/
    bundle-runtime.sh   把 emulator、NoDockIcon、bridge.apk 装进 .app 并签名
                        （由 Xcode 的 Bundle Runtime 构建阶段自动调用）
    fetch-emulator.sh   从本机 Android SDK 复制 emulator 到 build/payload/emulator
windows/runner/  Flutter C++ 脚手架，仅保留窗口行为钩子（无业务代码）
windows/host/    Rust 宿主（Win32）：进程、托盘、气泡通知、注册表、对话框
assets/          bridge.apk、app_icon.png（应用内使用）与 app_icon.icns
design/          图标可编辑源（Icon Composer 的 AppIcon.icon），以及中文应用名
                 InfoPlist.strings
docs/            架构与开发指南、Windows 实现说明
```

## 多语言

所有用户可见文案都走 `lib/l10n/l10n.dart`，代码里只出现符号化的 key：

```dart
tr('start_android')                  // 查当前语言词表
trf('installed_apps', [count])       // 同上，带 %@ 参数
```

key 到文案的映射放在 `lib/l10n/strings_en.dart` 与 `lib/l10n/strings_zh.dart`。
默认语言是简体中文，可在「设置 → 语言」里切到 English 或跟随系统。
新增一门语言只需三步：加一份 `strings_xx.dart`、在 `l10n.dart` 的
`catalogues` 里注册、把 `Locale('xx')` 加进 `supportedLocales`。
菜单与通知文案由 Dart 侧本地化后再交给原生宿主，因此托盘文字与界面语言一致。

## Android bridge 应用

`assets/bridge.apk` 是预编译产物。需要重新构建时（要求 `ANDROID_HOME` 里有
platform、build-tools 以及 JDK 17+）：

```bash
./bridge/build.sh
```

## 镜像发布

系统镜像不进 git（单个文件超过 GitHub 的 100MB 上限）。先打好 zip：

```bash
./scripts/package-image.sh <system-images/.../arm64-v8a> 15
```

再把产物 `droidshell-android-15-<date>.zip` 上传到 GitHub Releases；应用启动时按
`AppConfig.imageAssetPrefix` 在该仓库的 Releases 里找最新镜像。

## 文档

- [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md)：项目能力、双端实现原理、宿主契约、关键流程、如何扩展与验证。
- [docs/FLUTTER_WINDOWS.md](docs/FLUTTER_WINDOWS.md)：Windows 端的落地细节与待办。

## 许可证

GNU General Public License v3 或更高版本，见 [LICENSE](LICENSE)。
