# DroidShell 桌面版：架构与开发指南

这份文档面向"接手开发的人"。读完应当能回答四个问题：

1. 这个项目是什么、能做什么；
2. 双端（macOS / Windows）分别怎么实现、边界在哪；
3. 一个功能从界面到 QEMU / ADB 是怎么跑通的；
4. 要加功能、加语言、改虚拟机参数，应该改哪些文件。

---

## 1. 这是什么

一个 Flutter 桌面应用：用 **Google 官方 Android Emulator** 在本机跑 **Android**，通过 **ADB** 管理里面的应用，让 Android 应用像普通桌面应用一样与 macOS / Windows 并排使用。应用常驻菜单栏（macOS）或系统托盘（Windows），关闭窗口不退出。

| 能力 | 说明 |
|---|---|
| 首次引导 | 下载或手动选择 Android 系统镜像 zip，解压后按目录生成 AVD |
| 启动 / 停止 / 重启 | 写 AVD 配置并启动 Android emulator；HVF（macOS）或 WHPX（Windows）加速，`-gpu host` 走宿主 GPU |
| 自动连 ADB | 首次自动生成 adbkey，轮询直到 `sys.boot_completed == 1`；端口被占用自动换 |
| 应用管理 | 列表与图标同步、安装 APK（带进度）、卸载、打开、向 Android 发送文件 |
| 权限管理 | 15 个隐私类别（相机、麦克风、定位、联系人、日历…）按应用授予/撤销 |
| 通知转发 | Android 侧 bridge 应用轮询通知，桌面侧弹系统通知 |
| 性能 | 智能/标准/性能三档，启动前折算成 AVD 的 CPU / 内存配额 |
| 存储清理 | 统计占用并清理缓存、临时文件 |
| 菜单栏 / 托盘 | 状态行、启动/停止、性能模式子菜单、设置、退出；文案跟随界面语言 |
| 系统集成 | 登录自启、系统通知、打开/在文件管理器中显示、`los://` 链接与文件拖放（macOS） |
| 状态文件 | `status.json` 供外部脚本读取当前状态和 ADB 端口 |
| 多语言 | 英文 / 简体中文，默认简体中文，可跟随系统 |

---

## 2. 总体架构

核心决策：**业务逻辑全部在 Dart，原生层只做 Flutter 做不到的事**（起进程、拥有托盘、系统通知、登录项、文件对话框、Shell 集成）。两端暴露**同一套 4 个 C 函数**，所以 Dart 侧只有一份实现，没有平台分支。

```text
┌───────────────────────── Flutter / Dart ─────────────────────────┐
│ main.dart            MaterialApp：主题、locale、本地化委托        │
│ ui/                  设置窗口 + 8 个页面 + 引导页 + 组件          │
│ l10n/                文案 key 与 en / zh 词表                     │
│                                                                  │
│ core/controller.dart 状态机与编排（唯一的"大脑"）                 │
│   core/vm/           emulator 画像、AVD、镜像、下载、解压          │
│   core/adb/          ADB 连接、密钥、文件同步                     │
│   core/device/       装包、通知、权限、性能、清理、初始化         │
│   core/app/          Android 应用模型与目录                       │
│   core/host/         本机路径与构建期常量                         │
│                                                                  │
│ host/host_bridge.dart  抽象接口（17 个方法）                      │
│ host/ffi_host.dart     dart:ffi 客户端（两端共用）                │
└───────────────────────────────┬──────────────────────────────────┘
                   4 个 C 函数，UTF-8 JSON
        ┌───────────────────────┴───────────────────────┐
        │                                               │
┌───────▼──────────────┐                    ┌───────────▼──────────────┐
│ macOS：Swift          │                    │ Windows：Rust            │
│ macos/Runner/*.swift  │                    │ windows/host/src/*.rs    │
│ 符号在主程序（@_cdecl）│                    │ droidshell_host.dll       │
│ AppKit / UserNotif.   │                    │ Win32（shell32/user32…） │
└───────┬──────────────┘                    └───────────┬──────────────┘
        │                                               │
        └──────────────► emulator 子进程 ◄────────────────┘
                              │
                    console+1 端口 → ADB
```

四条设计原则：

1. **原生不拼业务参数。** emulator 命令行 100% 由 Dart 的 `VmProfile.launchArguments()` 生成，AVD 由 `VmProfile.prepareAvd()` 写出，原生只负责 `Process` / `CreateProcessW`。这样参数只在一个地方维护。
2. **契约唯一。** 方法名、参数形状、事件名两端逐字一致；Dart 不知道对面是 Swift 还是 Rust。
3. **平台差异集中。** "哪些地方两端不同"只出现在 `VmProfile.forHost()`、`AppConfig`、`HostBridge.perform` / `lib.rs dispatch` 三处。
4. **失败可降级。** 原生库缺失或符号找不到时，`FfiHost` 置 `_ready = false`，所有调用返回空、事件流安静，界面不会崩。

---

## 3. 目录结构

```text
lib/                         Dart，业务全部在这里（33 个文件，全部 package: 全路径导入）
  main.dart                  main() + DroidShellApp（MaterialApp / locale / 主题）
  core/
    controller.dart          状态机与编排：启动、停止、装包、托盘同步、宿主事件分发
    settings.dart            设置模型，JSON 持久化
    status.dart              DroidShellState 枚举 + status.json
    vm/
      vm_profile.dart        emulator 命令行与 AVD 配置（唯一的平台差异来源之一）
      android_image.dart     镜像识别与安装：含 system.img / vendor.img 的目录
      downloader.dart        HTTP 下载（带进度）
      zip_extractor.dart     解压 zip
    adb/
      adb_connection.dart    ADB 协议客户端（TCP + 自定义帧）
      adb_key.dart           adbkey / adbkey.pub 生成与加载
      adb_sync.dart          push / pull
    device/
      android_setup.dart     连接后初始化：等启动完成、取版本、装 bridge
      notification_relay.dart 拉取 Android 通知并去重
      package_installer.dart APK 安装（streaming + 进度 + ABI 错误文案）
      permissions.dart       隐私类别与 appops 映射
      performance.dart       性能档（启动时折算 CPU / 内存）
      storage_janitor.dart   存储统计与清理
    app/
      android_app.dart       应用模型
      app_catalog.dart       本地缓存（apps.json）
    host/
      config.dart            构建期常量：名称、包名、版本、端口、镜像仓库
      paths.dart             支持目录布局（adbkey / rom / vm / icons / downloads）
  host/
    host_bridge.dart         抽象接口 + HostInfo（唯一的桥）
    ffi_host.dart            dart:ffi 实现：加载库、调用、事件轮询
  l10n/
    l10n.dart                catalogues、tr/trf、LocalizationsDelegate
    strings_en.dart          英文词表
    strings_zh.dart          中文词表（key 集合与英文一致）
  ui/
    settings_window.dart     侧边栏 + 分组 + 搜索 + 详情面板
    pages.dart               8 个设置页：系统、性能、应用、隐私、文件、存储、高级、关于
    setup_view.dart          首次引导（下载 / 选择镜像）
    widgets.dart             共用组件
    theme.dart               亮/暗主题与分区配色

macos/Runner/                Swift 宿主（8 个文件）
  HostBridge.swift           方法分发 perform()、HostError、环境探测、C ABI、事件队列
  VirtualMachine.swift       emulator 进程、NoDockIcon 注入、优雅/强杀、残留清理
  Tray.swift                 菜单栏图标与 NSMenu 映射、点击回传 id
  Notifications.swift        UNUserNotificationCenter 授权、显示、移除、点击回传
  Autostart.swift            SMAppService 登录项
  FileActions.swift          打开文件面板、open、reveal
  MainFlutterWindow.swift    窗口创建 + Dock 策略（show/hide 扩展）
  AppDelegate.swift          关闭窗口不退出、Cmd-Q 前杀 emulator、URL/文件打开
  NoDockIcon.m               注入 emulator 的 dylib：隐藏 Dock 图标、改标题与退出框
macos/scripts/
  bundle-runtime.sh          组装 .app：内置 emulator 并重新签名、编译 NoDockIcon.dylib、复制 bridge.apk（由 Runner 的 Bundle Runtime 构建阶段自动调用）
  fetch-emulator.sh          从本机 Android SDK 复制 emulator 到 build/payload/emulator

windows/host/                Rust 宿主，产物 droidshell_host.dll
  Cargo.toml                cdylib，version 与 AppConfig.version 同步
  src/lib.rs                4 个 C 函数 + dispatch 表
  src/vm.rs                 CreateProcessW、日志重定向、退出事件、killStale
  src/tray.rs               Shell_NotifyIcon、HMENU、气泡通知
  src/window.rs             按窗口类名 show / hide / quit
  src/dock.rs               emulator 窗口无边框贴合到主窗口预留区域
  src/autostart.rs          HKCU Run 键
  src/dialogs.rs            GetOpenFileNameW / SHBrowseForFolderW
  src/shell.rs              ShellExecuteW open / reveal
  src/info.rs               HostInfo 路径探测
  src/events.rs             线程安全事件队列
  src/util.rs               宽字符串与路径工具

windows/runner/              Flutter C++ 脚手架（无业务代码）
  flutter_window.cpp        仅两处：WM_CLOSE → 隐藏；WM_APP+100 → 退出
windows/CMakeLists.txt      增加 cargo 自定义目标并安装 dll

bridge/                      Android bridge 应用源码（com.droidshell.bridge）
  BridgeProvider.java        ContentProvider：apps.json、icon/<pkg>、version
  Apps.java                  PackageManager 查询
  NotificationRelayService.java 通知监听与缓存
  build.sh                   用 SDK 命令行工具产出 assets/bridge.apk

scripts/
  package-image.sh           把系统镜像目录打成可发布到 Releases 的 zip

assets/                      bridge.apk、app_icon.png、app_icon.icns
design/                      图标源（Icon Composer）与中文应用名 strings
test/                        l10n_smoke_test.dart、boot_smoke_test.dart
tool/                        一次性迁移脚本（i18n / 重构），保留作审计
docs/                        本文档与 Windows 实现说明
```

---

## 4. 宿主契约

### 4.1 C ABI（唯一的接口面）

```c
int32_t los_init(void);                              // 一次初始化，返回 0 表示成功
char   *los_call(const char *method, const char *args_json);
char   *los_poll_events(void);                       // 无事件返回 NULL
void    los_free(char *pointer);
```

* 返回值是 **UTF-8 JSON**：成功 `{"ok":true,"value":...}`，失败 `{"ok":false,"code":"...","message":"..."}`。
* `los_poll_events` 返回 JSON **数组**，Dart 每 200ms 排空一次；没有事件时返回空指针。
* 返回的内存由被调方分配，Dart 用 `los_free` 释放（Swift 侧 `strdup`，Rust 侧 `CString::into_raw`）。
* 方法名与事件名两端完全一致，见下表。

**加载方式：**

| 平台 | 代码 | 符号位置 |
|---|---|---|
| macOS | `DynamicLibrary.process()` | `@_cdecl` 导出在应用可执行文件里；Debug 构建实际在 `droidshell.debug.dylib` |
| Windows | `DynamicLibrary.open('droidshell_host.dll')` | 由 CMake 拷到 exe 同级目录 |

macOS 链接参数带 `-Wl,-u,_los_init -Wl,-u,_los_call -Wl,-u,_los_poll_events -Wl,-u,_los_free`，防止被 dead-strip 优化掉。

**线程模型：**

* macOS：FFI 调用发生在 Dart 的 isolate 线程，AppKit / UserNotifications 只能在主线程，所以 `HostFfi.call` 内部 `DispatchQueue.main.sync` 跳到主线程执行 `HostBridge.perform`。
* Windows：`los_call` 直接在调用线程执行 Win32 调用；托盘单独起线程跑自己的消息循环，事件队列用 `Mutex<Vec<Value>>` 保护。

### 4.2 Dart → 原生：19 个方法

| 方法 | 参数 | 返回 | macOS 实现 | Windows 实现 |
|---|---|---|---|---|
| `host.info` | — | `{platform,qemuPath,qemuImgPath,firmwarePath,bundlePath,version}` | `HostBridge.info()` | `info.rs` |
| `vm.start` | `{executable,arguments:[String],workingDirectory,environment?}` | `pid:int` | `VirtualMachine.startVM` | `vm.rs` |
| `vm.stop` | `{pid,graceMs}` | `null` | `VirtualMachine.stopVM` | `vm.rs` |
| `vm.isRunning` | `{pid}` | `bool` | `VirtualMachine.vmIsRunning` | `vm.rs` |
| `vm.killStale` | `{pidFile}` | `null` | `VirtualMachine.killStale` | `vm.rs` |
| `vm.dock` | `{x,y,width,height,scale,visible}` | `null` | `VirtualMachine.dockEmulator` | `dock.rs` |
| `tray.set` | 托盘模型（见 4.4） | `null` | `Tray.setTray` | `tray.rs` |
| `notify.request` | — | `null` | `Notifications` | 空实现 |
| `notify.show` | `{id,package,title,subtitle,body}` | `null` | `Notifications` | `tray.rs` 气泡 |
| `notify.remove` | `{ids:[String]}` | `null` | `Notifications` | 空实现 |
| `autostart.get` | — | `bool` | `Autostart` | `autostart.rs` |
| `autostart.set` | `{value}` | `null` | `Autostart` | `autostart.rs` |
| `dialog.openFiles` | `{extensions,allowDirectories,multiple}` | `[String]` | `FileActions.openFiles` | `dialogs.rs` |
| `shell.openPath` | `{path}` | `null` | `FileActions.openPath` | `shell.rs` |
| `shell.revealPath` | `{path}` | `null` | `FileActions.revealPath` | `shell.rs` |
| `window.show` | — | `null` | `MainFlutterWindow.showWindow` | `window.rs` |
| `window.compact` | `{enabled,width,height,scale}` | `null` | `MainFlutterWindow.compactWindow` | `window.rs` |
| `window.hide` | — | `null` | `MainFlutterWindow.hideWindow` | `window.rs` |
| `app.quit` | — | `null` | `NSApp.terminate` | `window.rs` |

未知方法：Swift 抛 `HostError(code:"unknown-method")`，Rust 返回 `{"ok":false,"message":"unknown method: ..."}`；Dart 侧都得到 `null`。

### 4.3 原生 → Dart：5 个事件

统一形状 `{"event":"...", ...}`：

| 事件 | 附加字段 | 触发 |
|---|---|---|
| `vm.exited` | `code` | QEMU 进程退出（正常/崩溃） |
| `tray.menu` | `id` | 点了托盘菜单项 |
| `links.uriOpened` | `uri` | 系统用 `los://` 打开（macOS） |
| `files.opened` | `paths:[String]` | 文件拖到图标上 / 用本应用打开文件（macOS） |
| `notification.clicked` | `package` | 点击系统通知（macOS） |

Dart 侧 `FfiHost.events` 是广播流，**只有存在监听者时才启动 200ms 定时器**，没人听就停掉，避免空转。

### 4.4 托盘模型

Dart 决定一切文案和状态，原生只做映射：

```json
{
  "iconStyle": "solid | dimmed | outline | warning",
  "items": [
    {"type": "text", "label": "Android: 运行中 · 智能"},
    {"type": "separator"},
    {"type": "item", "id": "start", "label": "启动 Android", "enabled": true},
    {"type": "item", "id": "settings", "label": "设置…"},
    {"type": "submenu", "label": "性能模式", "items": [
      {"type": "item", "id": "perf:smart", "label": "智能", "checked": true},
      {"type": "item", "id": "perf:standard", "label": "标准"},
      {"type": "item", "id": "perf:performance", "label": "性能"}
    ]},
    {"type": "separator"},
    {"type": "item", "id": "quit", "label": "退出 DroidShell"}
  ]
}
```

* macOS：`type:text` → 灰色禁用项；`submenu` → 子菜单；`iconStyle` 切换四套模板图（模板图会被系统按明暗自动反色）。
* Windows：`type:text` → `MF_GRAYED`；`checked` → `MF_CHECKED`；`enabled:false` → `MF_GRAYED`；`iconStyle` 暂未映射成四套图标。

---

## 5. 关键流程

### 5.1 启动 Android（`DroidShellController.start()`）

```text
UI/托盘触发 start()
  ├─ 无镜像 → state = notInstalled，打开设置窗口，结束
  ├─ state = starting，显示"正在启动"busy
  ├─ VmProfile.emulatorExecutable()：先找内置 Helpers/emulator，回退本机 Android SDK
  ├─ _applyPerformance()：把性能档折算成 CPU / 内存配额
  ├─ _freePortPair(58526)：挑一对空闲端口（console 偶数，adb = console+1）
  ├─ vm.killStale(vm/qemu.pid)：清理上次崩溃残留的 emulator
  ├─ VmProfile.prepareAvd(...)：写 avd/<name>.ini 与 config.ini（镜像目录、GPU host、分辨率、CPU/内存）
  ├─ VmProfile.launchArguments(...)：拼 emulator 命令行（-avd / -datadir / -port / -gpu host）
  ├─ HostBridge.startVm(...)：带 ANDROID_AVD_HOME 等环境变量起进程，返回 pid
  ├─ _connectUntilBooted(pid)：最多 3 分钟，每秒重试 ADB
  │    失败条件：进程已退出 → "Android 没有启动完成"
  ├─ AndroidSetup.boot(connection, bridge)：等 sys.boot_completed，取版本，按需装 bridge.apk
  ├─ syncApps()：读 content://com.droidshell.bridge/apps.json，缓存图标
  ├─ state = running，开始通知轮询
  └─ 任何异常 → state = failed，停掉 emulator，弹 notice
```

### 5.2 端口策略

* ADB 默认 `58526`（console 端口，adb = 58527）。`_freePortPair()` 先试这一对，占用则让系统分配一对空闲的偶数端口。
* emulator 的 adb 端口固定为 console+1，不需要再做 hostfwd。
* 当前实际端口写进 `status.json` 的 `adbPort`，外部工具据此连接。

### 5.3 停止与退出

| 场景 | 行为 |
|---|---|
| 界面/托盘"停止 Android" | `stop()`：取消通知轮询 → 关 ADB → `vm.stop`（先请求退出，`graceMs` 后强杀：macOS `SIGTERM→SIGKILL`，Windows 等 `graceMs` 后 `TerminateProcess`）→ `state = off` |
| 托盘"退出" | `quit()`：先 `stop()`，再最多等 8s 确认进程消失，最后 `app.quit` |
| macOS 关闭窗口 | 只是 `window.hide` + 切 `.accessory`（隐藏 Dock 图标），进程与 Android 继续跑 |
| macOS Cmd-Q | `applicationWillTerminate` 调 `terminateVMForQuit()`，先 SIGTERM，5s 后 SIGKILL —— 双保险 |
| Windows 关闭按钮 | `flutter_window.cpp` 拦 `WM_CLOSE` → `SW_HIDE`，留在托盘 |
| Windows 托盘"退出" | `app.quit` → `WM_APP+100` → `DestroyWindow` |

托盘里点"设置"只是 `window.show`；再点关闭回到后台。macOS 用 `NSApp.setActivationPolicy(.regular/.accessory)` 切换是否显示 Dock 图标。

### 5.4 托盘同步

`_syncTray()` 是唯一出口：状态、忙碌、性能档、语言任何变化都会重建整个模型并 `tray.set`。

* 注册点：`initialize()` 里 `settings.addListener(_syncTray)` 与 `onLocaleChanged = _syncTray`。
* 因此**切语言后托盘立刻变中文/英文**，不需要重启。
* 托盘点击走 `tray.menu` 事件 → `_onTrayAction(id)`，id 约定：`start`、`stop`、`restart`、`setup`、`settings`、`installApp`、`alwaysReady`、`quit`、`perf:<smart|standard|performance>`、`open:<package>`。
* `los://start`、`los://open?package=...`、`los://settings` 复用同一套动作。

### 5.5 通知

1. 启动后 `_startNotificationPolling()` 每 5 秒跑一次（`settings.notifications` 关闭则不跑）；
2. 通过 ADB 读 `content://com.droidshell.bridge/notifications.json`，`NotificationRelay` 按 `key + posted` 去重；
3. 首次拉取只建立基线、不弹窗，避免启动时一次性弹出历史通知；之后新通知 → `HostBridge.showNotification({id,package,title,subtitle,body})`；
4. macOS 显示 `UNNotificationRequest`，点击回 `notification.clicked` → Dart 打开对应 Android 应用；通知消失时 `notify.remove`；
5. Windows 用托盘气泡（`NIF_INFO`），不可点击、不可逐条移除，接口保持一致。

### 5.6 登录自启

`settings.startAtLogin` 与 `resources` 共同决定 `alwaysReady`：

* `alwaysReady == true` 且已有镜像 → 应用启动后**静默**拉起 Android（`unawaited(start())`），让应用秒开；
* 登录项本身由原生实现：macOS `SMAppService`，Windows `HKCU\...\CurrentVersion\Run` 下的 `DroidShell` 值；
* `autostart.get` 读真实系统状态，避免设置与实际不一致。

### 5.7 文件与链接

* 选文件：`dialog.openFiles`（macOS `NSOpenPanel`，Windows `GetOpenFileNameW` / `SHBrowseForFolderW`）。
* 打开：`shell.openPath`（`NSWorkspace.open` / `ShellExecuteW("open")`）。
* 定位：`shell.revealPath`（`activateFileViewerSelecting` / `explorer /select,`）。
* macOS 还支持 `los://` 与文件拖放：`AppDelegate.application(_:open:)` 把非文件 URL 转成 `links.uriOpened`，文件转成 `files.opened`。

### 5.8 国际化

```dart
tr('start_android')             // 当前语言
trf('installed_apps', [count])  // %@ / %1$@ 占位
```

* 代码里**只允许出现符号 key**，不写英文原文，也不写中文。
* 词表：`strings_en.dart` / `strings_zh.dart`，key 集合必须一致（`l10n_smoke_test.dart` 会断言）。
* 查找顺序：当前语言 → 英文 → key 本身（漏翻会直接把 key 显示出来，便于发现）。
* `AppLocalizationsDelegate.load()` 设置 `_catalog` 与 `_locale`，然后调用 `onLocaleChanged`（控制器挂的是 `_syncTray`），从而刷新托盘。
* 默认语言 `zh`；`settings.language == 'system'` 时跟随系统，未知语言回退英文。
* 菜单、通知、托盘的文字全部由 Dart 本地化后再下发给原生，**原生侧不存任何文案**。

### 5.9 安装 APK 与 ABI

`PackageInstaller.install()` 走 ADB 流式安装并回报进度。Windows 跑 x86_64 镜像，只有带 x86_64 native 库的 APK 能装；`INSTALL_FAILED_NO_MATCHING_ABIS` 已有专门文案。这是镜像架构限制，不是实现缺陷。

---

## 6. 如何扩展

### 6.1 新增一个宿主方法（例如 `logs.open`）

要改 **4 处**，顺序无所谓，但名字与 JSON 形状必须一致：

1. `lib/host/host_bridge.dart`：在抽象类加方法签名。
2. `lib/host/ffi_host.dart`：实现里 `_invoke('logs.open', {'path': path})`，按需把返回值转成 Dart 类型。
3. `macos/Runner/HostBridge.swift`：在 `perform(_:_:)` 的 `switch` 加 `case "logs.open":`，调用具体实现（新能力放对应文件，例如 `FileActions.swift`），失败抛 `HostError(code:message:)`。
4. `windows/host/src/lib.rs`：在 `dispatch()` 加同名分支，返回 `Result<Value, String>`；具体 Win32 代码放新的 `src/xxx.rs` 并在文件顶部 `mod xxx;`。

约定：

* 参数一律用对象（`{}`），不要用位置参数；
* 返回值用 JSON 可表达的类型（`null/bool/int/double/String/List/Map`）；
* 原生抛错只带 `code` + `message`，**文案在 Dart 侧用 key 生成**，不要把用户可见文本写进原生；
* 需要回调原生的能力（例如"用户点了 XX"）用 `sendEvent` / `events::push` 推事件，不要做反向调用。

### 6.2 新增一门语言

1. 新建 `lib/l10n/strings_xx.dart`，复制英文词表并翻译（key 必须一字不差）；
2. `lib/l10n/l10n.dart` 的 `catalogues` 注册 `'xx': xxStrings`；
3. `supportedLocales` 加 `Locale('xx')`；
4. 设置页的语言选项（`lib/ui/pages.dart`）加一项 —— 如果希望它出现在界面上。

不需要动任何 UI 代码、原生代码或托盘代码。

### 6.3 新增一个设置页

1. `lib/ui/settings_window.dart` 的 `SettingsSection` 加枚举项（`titleKey`、`subtitleKey`、图标、配色名），放进 `groups`；
2. `lib/ui/pages.dart` 里 `switch` 加分支返回新页面；
3. `strings_en.dart` / `strings_zh.dart` 补 key。

### 6.4 修改虚拟机参数

只改 `lib/core/vm/vm_profile.dart`：

* AVD 配置（镜像目录、分辨率、CPU/内存、GPU host）→ `VmProfile.prepareAvd()`；
* 命令行（`-avd`、`-datadir`、`-port`、`-gpu`）→ `VmProfile.launchArguments()`。

不要在 Swift / Rust 里加参数。原生只接受 Dart 传进来的数组。

### 6.5 新增镜像来源

* 仓库与资源前缀：`AppConfig.imageRepository` / `AppConfig.imageAssetPrefix`；
* 下载与校验：`lib/core/vm/downloader.dart`；
* 识别与安装：`lib/core/vm/android_image.dart`（识别含 system.img / vendor.img 的目录，兼容 zip 与已解压目录）。

### 6.6 补齐 Windows 缺口

| 缺口 | 建议落点 |
|---|---|
| Job Object（应用被强杀时带走 QEMU） | `windows/host/src/vm.rs`，进程创建后 `AssignProcessToJobObject` + `JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE` |
| 可点击 Toast（替换托盘气泡） | `windows/host/src/tray.rs` 或新增 `toast.rs`，需要 AUMID + WinRT |
| `los://` 协议与文件关联 | 安装器写注册表 + runner 启动参数解析，事件名复用 `links.uriOpened` / `files.opened` |
| 托盘四套图标 | `windows/host/src/tray.rs` 按 `iconStyle` 选 `HICON` |

---

## 7. 开发与验证

### 7.1 常用命令

```bash
flutter pub get
flutter analyze                                   # 必须 0 issue
flutter run -d macos                              # 开发调试（Debug）
flutter test test/l10n_smoke_test.dart            # 文案 key 一致性
flutter test --tags boot test/boot_smoke_test.dart # 真启动 Android（需先打包）
flutter build macos --debug                       # 验证原生层编译
flutter build macos --release                     # 已含内置 emulator、NoDockIcon、bridge.apk 与签名
flutter build windows --release                   # 需 Rust 工具链（cargo）
```

`flutter` / `dart` 命令在本机 shell 里能直接跑；在自动化终端里如果被沙箱拦，需要放开沙箱执行（它们会写 `~/.pub-cache`、`build/` 等目录）。

### 7.2 验证顺序（macOS）

1. `flutter analyze` 0 issue；
2. `flutter build macos --debug` 成功（验证 Swift 与 Xcode 工程引用，并自动内置 emulator、`NoDockIcon.dylib`、`bridge.apk`）；
3. 直接跑 `flutter test --tags boot` → 期望输出 `BOOT OK: Android 17`；
4. 打开应用，逐个点功能（启动、装包、通知、自启、语言、退出）。

### 7.3 原生符号检查

```bash
nm -gU build/macos/Build/Products/Debug/droidshell.app/Contents/MacOS/droidshell.debug.dylib | grep _los_
nm -gU build/macos/Build/Products/Release/droidshell.app/Contents/MacOS/droidshell | grep _los_
```

Debug 下 Swift 符号在 `droidshell.debug.dylib`，Release 下在主程序 —— 两处都应看到 4 个符号，否则会出现"Dart 调用全部静默返回 null"。

### 7.4 Windows 验证

本机是 macOS，且没有 Rust 工具链，Windows 代码无法在本地编译。验证方式是在 Windows 10/11 x86_64 机器上执行
`flutter build windows --release`：CMake 会调用 `cargo build --release` 生成 `droidshell_host.dll` 并安装到 exe 同级。Rust crate 带 `#![cfg(windows)]`，在非 Windows 目标上编译为空库。

构建前提：Visual Studio 2022（Desktop C++）+ Rust（rustup）+ Flutter Windows desktop；运行前提：启用 Windows 虚拟机监控程序平台（WHPX），并安装 Android SDK 的 emulator。

### 7.5 排错入口

| 现象 | 看这里 |
|---|---|
| Android 启动失败 | `<support>/vm/droidshell.log`（完整命令行 + emulator 输出） |
| ADB 连不上 | `status.json` 的 `adbPort`；端口被别的进程占用时是否换端口成功 |
| 启动卡住 | 是否有残留 emulator 占着 AVD（`qemu.pid` 会被 `killStale` 清理） |
| 原生调用无效 | 控制台 `HostBridge: native host unavailable (...)`；用 7.3 查符号 |
| 界面出现 key 而不是文字 | 该 key 漏翻，补 `strings_*.dart` |
| 托盘图标样式不随状态变 | Windows 目前只有一套图标（已知缺口） |

支持目录：

```text
macOS    ~/Library/Application Support/DroidShell/
Windows  %APPDATA%\DroidShell\
  adbkey, adbkey.pub   ADB 密钥
  status.json          当前状态（外部工具可读）
  apps.json            应用缓存
  icons/<pkg>.png      应用图标缓存
  rom/<name>/          解压后的镜像
  vm/                  emulator 的 userdata / cache、qemu.pid、日志
  downloads/           下载中的镜像
  settings.json        设置
```

---

## 8. 已知限制与缺口

| 项 | 状态 / 影响 |
|---|---|
| 卸载本应用 / 清空数据 | 原 macOS 的 `Uninstaller` 未迁移，需新增宿主方法 `app.uninstall` |
| Windows 整体 | 代码完整但**从未在真机编译运行**，需在 Windows 机器上验证 |
| Windows Job Object | 未做，应用被任务管理器强杀时 emulator 可能残留 |
| Windows Toast | 用托盘气泡代替，不可点击、不可移除，`notification.clicked` 不触发 |
| Windows `los://` / 文件关联 | 未实现 |
| Windows x86_64 镜像 | 只能跑带 x86_64 native 库的 APK；安装镜像流程未实现 |
| Windows 托盘图标风格 | `iconStyle` 未映射 |
| Finder / 资源管理器中的应用名 | `design/InfoPlist.zh-Hans.strings` 尚未接入 Xcode `knownRegions`，系统层仍显示英文名 |
| 版本号 | 需手工同步 `pubspec.yaml`（`1.0.0+1`）、`AppConfig.version`、`windows/host/Cargo.toml`、`windows/runner/Runner.rc` 四处 |
| 仓库状态 | 当前目录**不是 git 仓库**，无法用 git 回滚；备份在兄弟目录 `DroidShell-backup-20261205` |

---

## 9. 编码约定（改代码前先看）

1. **导入**：`lib/` 内全部用 `package:droidshell/...` 绝对路径，禁止相对导入。
2. **文案**：只加 key；英文、中文各一份；key 集合保持一致。
3. **平台判断**：优先用 `AppConfig.isMacOS/isWindows`，平台差异集中在 `VmProfile`；现有少量必要例外（`ffi_host.dart` 选库、`adb_key.dart` 文件权限、`theme.dart` 字体），新增代码不要扩散这种写法。
4. **原生层**：不写用户可见文本，不拼 emulator 参数，不保存业务状态。
5. **错误**：原生返回 `code` + `message`，Dart 决定展示什么；不要 `print` 用户文案。
6. **降级**：原生不可用时应用要能打开（`FfiHost` 已有此行为），新方法不要破坏这一点。
7. **验证**：只改 Dart 就跑 `flutter analyze` + `flutter build macos --debug`；改 Swift 必须重新 build；改 Rust 只能靠 CI。
8. **注释**：Dart、Swift、Rust 统一用简体中文注释，类名/方法名/QEMU 参数/API 名等标识保持英文；注释解释"为什么"，不要复述代码。Windows 的 C++ 源码含中文，已在 `windows/CMakeLists.txt` 加 `/utf-8`，避免 MSVC 在中文代码页下报 C4819（配合 `/WX` 会直接失败）。
