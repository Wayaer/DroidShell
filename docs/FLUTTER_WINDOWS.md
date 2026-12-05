# Windows 端实现说明

macOS 与 Windows 共用同一份 Dart 代码和同一套 `HostBridge` C ABI 契约，差异只体现在
原生实现与打包方式上。Windows 不再走"另建 x86_64 QEMU 镜像"的老路，而是和 macOS
一样使用 Google 官方 Android Emulator（arm64 镜像在 Windows on ARM 上原生跑，
x86_64 机器则使用 x86_64 镜像），图形同样走 `-gpu host`。

## 1. 分层

| 层 | 位置 | 职责 |
|---|---|---|
| Dart 业务层 | `lib/` | 状态机、ADB、emulator 命令行与 AVD、镜像下载/解压、UI、本地化 |
| FFI 客户端 | `lib/host/ffi_host.dart` | 通过 `dart:ffi` 调用 `droidshell_host.dll`，与 macOS 使用同一组符号 |
| Rust 宿主 | `windows/host/` | 进程、托盘、气泡通知、注册表（自启动）、文件对话框、窗口行为 |
| C++ 脚手架 | `windows/runner/` | Flutter 模板级窗口钩子，不含业务逻辑 |

原生侧不拼 emulator 参数、不写用户可见文案、不保存业务状态；这些都留在 Dart。

## 2. 运行前提

1. **WHPX**：Windows 功能里启用"Windows 虚拟机监控程序平台"。emulator 通过
   `-accel whpx`（或 emulator 自动探测）使用它。
2. **Android emulator**：安装 Android SDK 的 `emulator` 组件，并在打包时随应用分发到
   `Helpers/emulator`。开发期也可以直接用本机 SDK 里的那份。
3. **系统镜像**：`droidshell-android-*.zip`，命名与 macOS 完全一致，解压后是包含
   `system.img`、`vendor.img`、`kernel-ranchu`、`ramdisk.img` 的目录。

## 3. 进程与 AVD

* Dart 侧 `VmProfile.prepareAvd()` 生成 AVD 配置，`launchArguments()` 生成命令行；
  原生通过 `CreateProcessW` 启动，命令行与 AVD 路径都由 Dart 传入。
* 环境变量（`ANDROID_AVD_HOME`、`ANDROID_EMULATOR_HOME`、`ANDROID_SDK_ROOT`）
  由 Dart 的 `VmProfile.launchEnvironment()` 提供，Windows 额外设置
  `ANDROID_EMULATOR_USE_SYSTEM_LIBS=1`。
* 日志写到 `<support>/vm/droidshell.log`，便于排查启动失败。

## 4. 已知缺口

| 缺口 | 建议落点 |
|---|---|
| Job Object（应用被强杀时带走 emulator） | `windows/host/src/vm.rs`：`AssignProcessToJobObject` + `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` |
| 可点击 Toast（替换托盘气泡通知） | `windows/host/src/tray.rs` 或新增 `toast.rs`，需要 AUMID + WinRT |
| `droidshell://` 协议与文件关联 | 安装器写注册表 + runner 启动参数解析，事件名复用 `links.uriOpened` / `files.opened` |
| 托盘四套图标 | `windows/host/src/tray.rs` 按 `iconStyle` 选 `HICON` |
| emulator 窗口标题/无 Dock 图标 | Windows 没有 dylib 注入等价物；emulator 在 Windows 上自行管理窗口，需接受原生行为 |

## 5. 打包

```bash
flutter build windows --release
```

产物为 `build/windows/x64/runner/Release/droidshell.exe`。发布前确认：

1. `droidshell_host.dll` 与 exe 同目录；
2. `Helpers/emulator/` 已随包分发；
3. `bridge.apk` 在 `data/flutter_assets/assets/` 下（Flutter 会自动打包资产）。
