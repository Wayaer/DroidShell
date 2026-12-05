// 状态机与总编排：原 DroidShell.swift 里的全部业务逻辑都搬到了这里，
// 让 macOS 与 Windows 共享同一份实现。
//
// 边界划分：原生宿主只负责启动 QEMU 并持有它的窗口；ADB 会话、镜像管理、
// 应用安装、通知转发、托盘菜单模型都由 Dart 侧负责，通过 HostBridge 下发。
//
// 状态迁移：notInstalled -> off -> starting -> running -> stopping -> off，
// 启动失败则落到 failed（可从 failed 重新 start）。

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import 'package:droidshell/host/host_bridge.dart';
import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/core/adb/adb_connection.dart';
import 'package:droidshell/core/adb/adb_key.dart';
import 'package:droidshell/core/adb/adb_sync.dart';
import 'package:droidshell/core/app/android_app.dart';
import 'package:droidshell/core/vm/android_image.dart';
import 'package:droidshell/core/device/android_setup.dart';
import 'package:droidshell/core/app/app_catalog.dart';
import 'package:droidshell/core/host/config.dart';
import 'package:droidshell/core/vm/downloader.dart';
import 'package:droidshell/core/device/notification_relay.dart';
import 'package:droidshell/core/device/package_installer.dart';
import 'package:droidshell/core/host/paths.dart';
import 'package:droidshell/core/device/performance.dart';
import 'package:droidshell/core/settings.dart';
import 'package:droidshell/core/status.dart';
import 'package:droidshell/core/vm/vm_profile.dart';

class Busy {
  const Busy(
    this.message, {
    this.title,
    this.progress,
    this.received,
    this.total,
    this.startedAt,
    this.cancellable = false,
  });

  final String message;

  /// 有标题时遮罩顶部显示它，正文只显示进度细节；没有标题就退回只显示 [message]。
  final String? title;
  final double? progress;

  /// 下载类任务才有：已接收字节、总字节与开始时间，用来显示容量和剩余时间。
  final int? received;
  final int? total;
  final DateTime? startedAt;

  /// 可中断的任务（下载镜像）才在遮罩上给一个“取消”按钮。
  final bool cancellable;
}

class Notice {
  const Notice(this.title, this.message);

  final String title;
  final String message;
}

class DroidShellController extends ChangeNotifier {
  DroidShellController._();

  static final DroidShellController instance = DroidShellController._();

  final DroidShellSettings settings = DroidShellSettings.instance;

  DroidShellState state = DroidShellState.off;
  List<AndroidApp> apps = [];
  AndroidImage? image;
  String? androidVersion;
  Busy? busy;
  Notice? notice;
  PerformanceLevel? performanceLevel;
  AdbConnection? adb;
  int? vmPid;

  /// emulator 的 adb 端口固定为 console+1；默认沿用 58526/58527 这一对，
  /// 被占用时让系统分配一对空闲的偶数端口。
  int adbPort = AppConfig.adbPort;

  /// AVD 名字固定，配置写在 support 目录的 avd/ 下。
  static const String _avdName = 'droidshell';

  Timer? _notificationTimer;
  StreamSubscription<Map<String, dynamic>>? _hostEvents;
  bool _initialized = false;
  bool _quitting = false;

  /// 当前这次镜像下载的取消令牌，没有下载时为 null。
  CancelToken? _downloadToken;

  // Android 画面贴合：缓存上一次下发给原生层的矩形，避免每帧都跨一次 FFI。
  double? _dockX;
  double? _dockY;
  double? _dockWidth;
  double? _dockHeight;
  double? _dockScale;
  bool _dockVisible = false;

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    await settings.load();
    // bridge.apk 随 Flutter asset 打包，先解到 support 目录，后面装机时直接用。
    await _ensureBridgeApk();
    image = AndroidImage.current();
    state = image == null ? DroidShellState.notInstalled : DroidShellState.off;
    apps = AppStore.load();

    _hostEvents = HostBridge.instance.events.listen(_onHostEvent);
    // 托盘文案是本地化过的，语言一变就得重画一次。
    settings.addListener(_syncTray);
    onLocaleChanged = _syncTray;
    if (settings.notifications) {
      await NotificationRelay.instance.requestPermission();
    }

    notifyListeners();
    _publishStatus();
    _syncTray();

    // 贴合默认是“没有画面”：Android 只出现在 Android 页面里，emulator 新开的
    // 窗口不会在桌面上单独冒出来。
    unawaited(HostBridge.instance.dockEmulator(x: 0, y: 0, width: 0, height: 0, scale: 1, visible: false));

    if (settings.alwaysReady && image != null) {
      // 等托盘建好之后再拉起来，Android 就会安静地在后台启动。
      unawaited(start());
    }
  }

  String get statusLine {
    var line = trf('android_2', [state.title]);
    if (state == DroidShellState.running) line += trf('text', [settings.performanceMode.title]);
    return line;
  }

  void dismissNotice() {
    notice = null;
    notifyListeners();
  }

  /// 把 Android 页面预留区域的矩形交给原生层，由它把 emulator 窗口贴上去。
  ///
  /// 坐标是相对主窗口内容区左上角的逻辑像素；原生层自己换算成屏幕坐标，
  /// 并在主窗口移动/缩放时持续跟随。矩形没变化时不重复下发。
  void dockAndroid({
    required double x,
    required double y,
    required double width,
    required double height,
    required double scale,
  }) {
    if (width <= 0 || height <= 0) {
      undockAndroid();
      return;
    }
    if (_dockVisible &&
        _dockX == x &&
        _dockY == y &&
        _dockWidth == width &&
        _dockHeight == height &&
        _dockScale == scale) {
      return;
    }
    _dockVisible = true;
    _dockX = x;
    _dockY = y;
    _dockWidth = width;
    _dockHeight = height;
    _dockScale = scale;
    unawaited(HostBridge.instance.dockEmulator(
      x: x,
      y: y,
      width: width,
      height: height,
      scale: scale,
      visible: true,
    ));
  }

  /// 收起贴合画面。Android 仍在后台运行，只是不再占着主窗口的一块区域。
  void undockAndroid() {
    if (!_dockVisible) return;
    _dockVisible = false;
    _dockX = null;
    _dockY = null;
    _dockWidth = null;
    _dockHeight = null;
    _dockScale = null;
    unawaited(HostBridge.instance.dockEmulator(x: 0, y: 0, width: 0, height: 0, scale: 1, visible: false));
  }

  // MARK: 生命周期

  Future<void> start() async {
    if (state == DroidShellState.starting || state == DroidShellState.running) return;
    final currentImage = image;
    if (currentImage == null) {
      state = DroidShellState.notInstalled;
      notifyListeners();
      await HostBridge.instance.showWindow();
      return;
    }

    state = DroidShellState.starting;
    busy = Busy(tr('starting_android'));
    notifyListeners();
    _publishStatus();
    _syncTray();

    try {
      // 先确认 emulator 引擎在，缺了直接给出可操作的错误。
      final executable = VmProfile.emulatorExecutable();
      final emulatorHome = VmProfile.emulatorHome();
      if (executable == null || emulatorHome == null) {
        throw trf('qemu_is_missing_from_this_copy_of_reinstall', [AppConfig.displayName]);
      }

      // 性能档位决定分到的 CPU / 内存，必须在写 AVD 之前算好。
      _applyPerformance();

      // emulator 的 adb 端口固定是 console+1，所以按“一对”来挑空闲端口。
      final consolePort = await _freePortPair(AppConfig.adbPort);
      adbPort = consolePort + 1;

      // 上一次异常退出可能留下还占着 AVD 的引擎，先清掉。
      await HostBridge.instance.killStale(p.join(DroidShellPaths.vm.path, 'qemu.pid'));

      // 写 AVD：镜像目录、分辨率、GPU host，以及 CPU / 内存配额。
      VmProfile.prepareAvd(
        avdName: _avdName,
        avdHome: DroidShellPaths.avd,
        imageDir: currentImage.systemDir,
        settings: settings,
        cpuCount: _effectiveCPUCount,
        memoryMB: _effectiveMemoryMB,
      );

      final args = VmProfile.launchArguments(
        avdName: _avdName,
        dataDir: DroidShellPaths.vm,
        consolePort: consolePort,
      );
      final pid = await HostBridge.instance.startVm(
        executable: executable,
        arguments: args,
        workingDirectory: DroidShellPaths.vm.path,
        environment: VmProfile.launchEnvironment(
          avdHome: DroidShellPaths.avd,
          emulatorHomeDir: Directory(emulatorHome),
          emulatorDataHome: DroidShellPaths.vm,
        ),
      );
      if (pid == null || pid <= 0) {
        throw tr('android_couldn_t_start');
      }
      vmPid = pid;

      final connection = await _connectUntilBooted(pid);
      adb = connection;
      // 连上只是第一步：要等 sys.boot_completed，再把 bridge 装上并读版本号。
      androidVersion = await AndroidSetup.boot(connection, bridge: _bridgeFile(), progress: (message) {
        busy = Busy(message);
        notifyListeners();
      });
      await syncApps();

      state = DroidShellState.running;
      busy = null;
      // 新起的 emulator 窗口是带标题栏的普通窗口，清掉缓存好让页面重新下发贴合指令。
      _dockVisible = false;
      _dockX = null;
      _dockY = null;
      _dockWidth = null;
      _dockHeight = null;
      _dockScale = null;
      _startNotificationPolling();
    } catch (error) {
      // 任一环节失败都要把已经起来的 QEMU 杀掉，否则会留下孤儿进程。
      state = DroidShellState.failed;
      busy = null;
      notice = Notice(tr('android_could_not_start'), error.toString());
      if (vmPid != null) {
        await HostBridge.instance.stopVm(vmPid!);
        vmPid = null;
      }
      adb?.close();
      adb = null;
    }

    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  /// 轮询直到能连上 adbd：QEMU 起来后 guest 还要经历 GRUB、内核、adbd 启动，
  /// 中途进程挂掉就立刻失败，不再空等到 3 分钟。
  Future<AdbConnection> _connectUntilBooted(int pid) async {
    final key = await AdbKey.loadOrCreate(DroidShellPaths.adbKey);
    final deadline = DateTime.now().add(const Duration(minutes: 3));
    Object? lastError;
    while (DateTime.now().isBefore(deadline)) {
      if (!await HostBridge.instance.isVmRunning(pid)) {
        throw tr('android_didn_t_finish_starting');
      }
      try {
        final connection = await AdbConnection.connect(
          port: adbPort,
          key: key,
          timeout: const Duration(seconds: 2),
          // 首次连接需要用户在 Android 里点“允许 USB 调试”，所以这里等 20 秒。
          authorizationTimeout: const Duration(seconds: 20),
        );
        return connection;
      } catch (error) {
        lastError = error;
      }
      await Future<void>.delayed(const Duration(seconds: 1));
    }
    throw trf('couldn_t_connect_to_android', [lastError ?? tr('timed_out')]);
  }

  Future<void> stop() async {
    if (state == DroidShellState.off || state == DroidShellState.notInstalled) return;
    state = DroidShellState.stopping;
    notifyListeners();
    _publishStatus();
    _syncTray();

    _notificationTimer?.cancel();
    _notificationTimer = null;
    // 先断 ADB 再停 QEMU：反过来会在 shutdown 过程中抛一堆 EOF 错误。
    adb?.close();
    adb = null;
    NotificationRelay.instance.reset();

    if (vmPid != null) {
      await HostBridge.instance.stopVm(vmPid!);
      vmPid = null;
    }
    // emulator 窗口已经跟着进程消失，贴合状态一起复位。
    undockAndroid();
    _dockX = null;
    _dockY = null;
    _dockWidth = null;
    _dockHeight = null;
    _dockScale = null;
    state = DroidShellState.off;
    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  Future<void> restart() async {
    await stop();
    await start();
  }

  /// 菜单栏的“退出”。先把 Android 停掉并等它真正退出，保证退出后不会遗留 QEMU 进程。
  Future<void> quit() async {
    if (_quitting) return;
    _quitting = true;
    final pid = vmPid;
    await stop();
    if (pid != null) {
      // 最多等 8 秒（80 × 100ms）；等不到就直接交给宿主退出，避免卡死在菜单栏。
      for (var attempt = 0; attempt < 80; attempt++) {
        if (!await HostBridge.instance.isVmRunning(pid)) break;
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
    }
    await HostBridge.instance.quit();
  }

  // MARK: 应用

  Future<void> syncApps() async {
    final connection = adb;
    if (connection == null) return;
    try {
      // bridge app 用 ContentProvider 暴露已安装应用列表，无需自己解析 pm 输出。
      final text = await connection.execString(
        'content read --uri content://${AppConfig.bridgePackage}/apps.json',
        timeout: const Duration(seconds: 30),
      );
      final decoded = jsonDecode(text) as List<dynamic>;
      apps = decoded.map((item) => AndroidApp.fromJson(item as Map<String, dynamic>)).toList();
      AppStore.save(apps);
      notifyListeners();
      await _syncIcons(connection);
    } catch (_) {}
  }

  /// bridge 会把每个应用的图标以 PNG 提供，这里缓存到 icons/<包名>.png。
  Future<void> _syncIcons(AdbConnection connection) async {
    for (final app in apps) {
      final icon = DroidShellPaths.icon(app.package);
      if (icon.existsSync() && await icon.length() > 0) continue;
      try {
        final bytes = await connection.exec(
          'content read --uri content://${AppConfig.bridgePackage}/icon/${app.package}',
          timeout: const Duration(seconds: 10),
        );
        // 校验 PNG 魔数，避免把错误页或空内容写成“图标”。
        if (bytes.length > 100 && bytes[0] == 0x89 && bytes[1] == 0x50) {
          await icon.writeAsBytes(bytes, flush: true);
        }
      } catch (_) {}
    }
    if (apps.isNotEmpty) notifyListeners();
  }

  Future<void> install(List<File> files) async {
    if (files.isEmpty) return;
    // 装应用要求 Android 已在跑；没跑就先启动，启动失败就直接返回，不弹多余的错。
    if (state != DroidShellState.running) {
      await start();
      if (state != DroidShellState.running) return;
    }
    final connection = adb;
    if (connection == null) return;

    for (final file in files) {
      busy = Busy(trf('installing', [p.basename(file.path)]));
      notifyListeners();
      try {
        await PackageInstaller.install(file, connection, progress: (value) {
          busy = Busy(trf('installing', [p.basename(file.path)]), progress: value);
          notifyListeners();
        });
      } catch (error) {
        notice = Notice(trf('could_not_install', [p.basename(file.path)]), error.toString());
      }
    }
    busy = null;
    notifyListeners();
    await syncApps();
  }

  Future<void> uninstall(AndroidApp app) async {
    final connection = adb;
    if (connection == null) return;
    try {
      await connection.execString('pm uninstall ${app.package}');
      await syncApps();
    } catch (error) {
      notice = Notice(trf('could_not_uninstall', [app.label]), error.toString());
      notifyListeners();
    }
  }

  Future<void> open(AndroidApp app) async {
    final connection = adb;
    if (connection == null) return;
    try {
      await AppCatalog.open(app.package, activity: app.activity, adb: connection);
    } catch (error) {
      notice = Notice(trf('could_not_open', [app.label]), error.toString());
      notifyListeners();
    }
  }

  Future<void> openPackage(String package) async {
    final app = apps.where((entry) => entry.package == package).firstOrNull;
    if (app != null) return open(app);
    final connection = adb;
    if (connection == null) return;
    try {
      await AppCatalog.open(package, adb: connection);
    } catch (_) {}
  }

  Future<void> sendFiles(List<File> files) async {
    final connection = adb;
    if (connection == null) return;
    busy = Busy(tr('sending_files_to_android'));
    notifyListeners();
    try {
      // 统一放到 /sdcard/Download，Android 的文件管理器里一眼能看到。
      await connection.execString('mkdir -p /sdcard/Download');
      for (final file in files) {
        await connection.pushFile(file, '/sdcard/Download/${p.basename(file.path)}');
      }
    } catch (error) {
      notice = Notice(tr('could_not_send_files'), error.toString());
    } finally {
      busy = null;
      notifyListeners();
    }
  }

  // MARK: 镜像

  /// 找 bridge.apk：优先 support 目录（运行期解压出来的那份），
  /// 再退回可执行文件旁边（打包发布时的位置）。
  File? _bridgeFile() {
    final candidates = [
      File(p.join(DroidShellPaths.support.path, 'bridge.apk')),
      File(p.join(p.dirname(Platform.resolvedExecutable), 'bridge.apk')),
    ];
    for (final candidate in candidates) {
      if (candidate.existsSync()) return candidate;
    }
    return null;
  }

  /// bridge app 作为 Flutter asset 随包发布，首次使用时解压到 adbkey 旁边。
  /// 长度一致就跳过，避免每次启动都重写文件。
  Future<void> _ensureBridgeApk() async {
    try {
      final target = File(p.join(DroidShellPaths.support.path, 'bridge.apk'));
      final data = await rootBundle.load('assets/bridge.apk');
      final bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      if (!target.existsSync() || await target.length() != bytes.length) {
        await target.writeAsBytes(bytes, flush: true);
      }
    } catch (_) {}
  }

  /// 挑一对空闲端口（console 必须偶数，adb 是 console+1）。
  Future<int> _freePortPair(int preferred) async {
    if (preferred.isEven && await _isPortFree(preferred) && await _isPortFree(preferred + 1)) {
      return preferred;
    }
    for (var attempt = 0; attempt < 40; attempt++) {
      final candidate = await _freePort();
      final even = candidate.isEven ? candidate : candidate - 1;
      if (even <= 1024 || even >= 65535) continue;
      if (await _isPortFree(even) && await _isPortFree(even + 1)) return even;
    }
    throw tr('android_couldn_t_start');
  }

  /// 用“能不能 bind”来判断端口是否空闲，比解析 lsof 更可靠且跨平台。
  Future<bool> _isPortFree(int port) async {
    try {
      final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, port);
      await socket.close();
      return true;
    } on SocketException {
      return false;
    }
  }

  /// bind(0) 交给系统挑一个临时端口，然后立刻释放。
  Future<int> _freePort() async {
    final socket = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = socket.port;
    await socket.close();
    return port;
  }

  /// 让正在进行的镜像下载尽快停下来；半成品文件由 [Downloader] 删除。
  void cancelDownload() => _downloadToken?.cancel();

  Future<void> downloadImage({String? version}) async {
    busy = Busy(tr('finding_the_latest_android'));
    notifyListeners();
    final token = CancelToken();
    _downloadToken = token;
    try {
      final release = await Downloader.latestImage(version: version);
      if (release == null) {
        throw tr('no_android_image_is_available_to_download_yet');
      }
      final destination = File(p.join(DroidShellPaths.downloads.path, release.assetName));
      final startedAt = DateTime.now();
      busy = Busy(tr('downloading_android'),
          title: tr('download_android'),
          progress: 0,
          received: 0,
          total: release.size,
          startedAt: startedAt,
          cancellable: true);
      notifyListeners();
      await Downloader.download(
        release.url,
        destination,
        sha256Digest: release.digest,
        cancelToken: token,
        progress: (value, received, total) {
          // total 来自 Content-Length，走重定向或分块时可能缺失，退回 release 里的资源大小。
          busy = Busy(
            tr('downloading_android'),
            title: tr('download_android'),
            progress: value,
            received: received,
            total: total > 0 ? total : release.size,
            startedAt: startedAt,
            cancellable: true,
          );
          notifyListeners();
        },
      );
      await installImage(destination.path);
    } on DownloadCancelled {
      // 用户自己取消的，不算失败，安静地收起遮罩即可。
      busy = null;
      notifyListeners();
    } catch (error) {
      busy = null;
      notice = Notice(tr('couldn_t_download_android'), error.toString());
      notifyListeners();
    } finally {
      if (identical(_downloadToken, token)) _downloadToken = null;
    }
  }

  Future<void> installImage(String path) async {
    // 安装镜像会替换 rom/current.json 并清空运行时覆盖层，必须先停掉 Android。
    if (state == DroidShellState.running || state == DroidShellState.starting) {
      await stop();
    }
    busy = Busy(tr('installing_android'), progress: 0);
    notifyListeners();
    try {
      void onProgress(double value) {
        busy = Busy(tr('installing_android'), progress: value);
        notifyListeners();
      }

      final type = FileSystemEntity.typeSync(path);
      final AndroidImage installed;
      // 用户既可能选 .zip/.utm 包，也可能选已经解开的目录，两条路都要支持。
      if (type == FileSystemEntityType.directory) {
        installed = await AndroidImage.installDirectory(Directory(path), progress: onProgress);
      } else {
        installed = await AndroidImage.install(File(path), progress: onProgress);
      }
      image = installed;
      appstoreReset();
      state = DroidShellState.off;
      busy = null;
    } catch (error) {
      busy = null;
      notice = Notice(tr('couldn_t_install_android'), error.toString());
    }
    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  /// 恢复出厂：删掉运行时数据（vm/ 与 AVD 的 userdata、cache），镜像本身保留。
  Future<void> resetAndroid() async {
    await stop();
    AndroidImage.resetRuntime();
    androidVersion = null;
    // 应用列表也一并清空，否则界面会列出已不存在的应用。
    appstoreReset();
    state = image == null ? DroidShellState.notInstalled : DroidShellState.off;
    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  /// 删除已安装的镜像。必须先停掉 Android：qcow2 覆盖层以镜像为 backing file，
  /// 进程还在跑时删目录会失败或留下半删状态。
  Future<void> deleteImage() async {
    await stop();
    busy = Busy(tr('deleting_android_image'));
    notifyListeners();
    try {
      await AndroidImage.deleteInstalled();
      image = null;
      androidVersion = null;
      appstoreReset();
      state = DroidShellState.notInstalled;
      busy = null;
    } catch (error) {
      busy = null;
      notice = Notice(tr('couldn_t_delete_android_image'), error.toString());
    }
    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  void appstoreReset() {
    apps = [];
    AppStore.save(apps);
  }

  // MARK: 性能

  void performanceModeChanged() {
    _applyPerformance();
    notifyListeners();
    _publishStatus();
    _syncTray();
  }

  void _applyPerformance() {
    // 性能档位在写 AVD 之前折算成实际的 CPU / 内存配额；运行中改档位要重启才生效。
    performanceLevel = switch (settings.performanceMode) {
      PerformanceMode.powerSaver => PerformanceLevel.saver,
      PerformanceMode.smart => PerformanceLevel.balanced,
      PerformanceMode.standard => PerformanceLevel.standard,
      PerformanceMode.performance => PerformanceLevel.performance,
    };
  }

  int get _effectiveCPUCount => settings.cpuCount;

  int get _effectiveMemoryMB {
    final factor = performanceLevel?.memoryShare ?? 1;
    final mb = (settings.memoryMB * factor).round();
    return mb < 1024 ? 1024 : mb;
  }

  // MARK: 通知

  void _startNotificationPolling() {
    _notificationTimer?.cancel();
    if (!settings.notifications) return;
    // bridge 侧只缓存“当前活跃的通知”，5 秒拉一次足够，也不必维持长连接。
    _notificationTimer = Timer.periodic(const Duration(seconds: 5), (_) => _pollNotifications());
    unawaited(_pollNotifications());
  }

  Future<void> _pollNotifications() async {
    final connection = adb;
    if (connection == null) return;
    try {
      final text = await connection.execString(
        'content read --uri content://${AppConfig.bridgePackage}/notifications.json',
        timeout: const Duration(seconds: 10),
      );
      final decoded = jsonDecode(text) as List<dynamic>;
      final notifications = decoded
          .map((item) => AndroidNotification.fromJson(item as Map<String, dynamic>))
          .toList();
      await NotificationRelay.instance.update(notifications, apps);
    } catch (_) {}
  }

  // MARK: 宿主事件

  /// 宿主通过 FFI 轮询上来的事件：VM 退出、托盘点击、URL scheme、文件打开、通知点击。
  void _onHostEvent(Map<String, dynamic> event) {
    switch (event['event']) {
      case 'vm.exited':
        // 事件带上退出进程的 pid：重启时旧实例的退出事件可能晚于新实例启动到达，
        // 不能把它算到当前实例头上，否则会误报“意外退出”。
        final exitedPid = (event['pid'] as num?)?.toInt();
        if (exitedPid != null && exitedPid != vmPid) return;
        // 只有“本该在跑”的时候退出才算异常；主动 stop 期间的退出事件直接忽略。
        if (state == DroidShellState.starting || state == DroidShellState.running) {
          final code = (event['code'] as num?)?.toInt() ?? 0;
          adb?.close();
          adb = null;
          vmPid = null;
          _notificationTimer?.cancel();
          _notificationTimer = null;
          NotificationRelay.instance.reset();
          if (code == 0) {
            // 用户在模拟器窗口里主动关窗/退出时 QEMU 正常返回 0，这属于正常关机，
            // 不该报“意外退出”；只有非零退出码才当成崩溃。
            state = image == null ? DroidShellState.notInstalled : DroidShellState.off;
          } else {
            state = DroidShellState.failed;
            notice = Notice(tr('android_stopped'), tr('the_virtual_machine_exited_unexpectedly'));
          }
          notifyListeners();
          _publishStatus();
          _syncTray();
        }
      case 'tray.menu':
        final id = event['id'] as String?;
        if (id != null) unawaited(_onTrayAction(id));
      case 'nav.key':
        // 导航键：走 adb keyevent，比模拟物理按键可靠。
        const keys = {
          'back': 'KEYCODE_BACK',
          'home': 'KEYCODE_HOME',
          'menu': 'KEYCODE_MENU',
          'recents': 'KEYCODE_APP_SWITCH',
        };
        final key = keys[event['key']];
        final connection = adb;
        if (key != null && connection != null) {
          unawaited(connection.execString('input keyevent $key').catchError((_) => ''));
        }
      case 'links.uriOpened':
        final uri = event['uri'] as String?;
        if (uri != null) unawaited(_onUri(uri));
      case 'files.opened':
        // 从 Finder / 资源管理器拖进来的文件：能装的当 APK 装，镜像包则走安装镜像。
        final paths = (event['paths'] as List<dynamic>?)?.whereType<String>().toList() ?? const [];
        final packages = paths.map(File.new).where(PackageInstaller.canInstall).toList();
        if (packages.isNotEmpty) {
          unawaited(install(packages));
        } else {
          // 镜像既可能是 zip，也可能是已经解开的 system-image 目录。
          final images = paths.where((path) {
            if (path.toLowerCase().endsWith('.zip')) return true;
            return FileSystemEntity.typeSync(path) == FileSystemEntityType.directory;
          }).toList();
          if (images.isNotEmpty) unawaited(installImage(images.first));
        }
      case 'notification.clicked':
        final package = event['package'] as String?;
        if (package != null) unawaited(openPackage(package));
    }
  }

  /// 处理 los:// 链接。scheme 必须匹配 AppConfig.urlScheme，其他来源一律忽略，
  /// 防止任意网页通过自定义协议直接驱动本应用。
  Future<void> _onUri(String raw) async {
    final uri = Uri.tryParse(raw);
    if (uri == null || uri.scheme.toLowerCase() != AppConfig.urlScheme) return;
    final package = uri.queryParameters['package'];
    switch (uri.host.toLowerCase()) {
      case 'start':
        await start();
      case 'open':
        if (package != null) await openPackage(package);
      case 'settings':
        await HostBridge.instance.showWindow();
    }
  }

  /// 托盘菜单项全部由 Dart 生成 id（见 _syncTray），这里按 id 前缀分派，
  /// 原生侧只回传被点中的 id，不理解菜单语义。
  Future<void> _onTrayAction(String id) async {
    if (id == 'start') return start();
    if (id == 'stop') return stop();
    if (id == 'restart') return restart();
    if (id == 'show' || id == 'settings' || id == 'setup') {
      await HostBridge.instance.showWindow();
      return;
    }
    if (id == 'showEmulator') {
      await HostBridge.instance.showEmulator();
      return;
    }
    if (id == 'quit') return quit();
    if (id == 'installApp') {
      final files = await HostBridge.instance.openFiles(extensions: PackageInstaller.fileExtensions);
      return install(files.map(File.new).toList());
    }
    if (id == 'alwaysReady') {
      settings.alwaysReady = !settings.alwaysReady;
      await HostBridge.instance.setAutostart(settings.startAtLogin);
      notifyListeners();
      _syncTray();
      return;
    }
    if (id.startsWith('perf:')) {
      settings.update(() => settings.performanceMode = PerformanceMode.fromRaw(id.substring(5)));
      performanceModeChanged();
      return;
    }
    if (id.startsWith('open:')) {
      return openPackage(id.substring(5));
    }
  }

  // MARK: 状态与托盘

  /// 写 status.json，方便外部脚本 / 调试工具读取当前状态。
  void _publishStatus() {
    DroidShellStatus(
      state: state,
      adbPort: adbPort,
      androidVersion: androidVersion,
      pid: pid,
      mode: settings.performanceMode.rawValue,
      level: performanceLevel?.name,
      vmPID: vmPid,
    ).write();
  }

  /// 托盘菜单完全在 Dart 侧组装（文案、勾选状态、图标样式），再整体下发给原生渲染。
  /// 这样换语言 / 换状态只需重建模型，原生侧不用关心菜单结构。
  void _syncTray() {
    final items = <Map<String, dynamic>>[];
    // 最上面固定一个“显示窗口”：窗口关掉后菜单栏是唯一入口，放第一条最顺手。
    items.add({'type': 'item', 'id': 'show', 'label': tr('show_window')});
    items.add({'type': 'separator'});
    items.add({'type': 'text', 'label': statusLine});
    if (state == DroidShellState.failed) {
      items.add({'type': 'text', 'label': tr('stopped_with_an_error')});
    }
    items.add({'type': 'separator'});

    // 每个状态只暴露合理的操作：off/failed 只能启动，running 才能重启和关机。
    switch (state) {
      case DroidShellState.off:
      case DroidShellState.failed:
        items.add({'type': 'item', 'id': 'start', 'label': tr('start_android')});
      case DroidShellState.running:
        // 模拟器窗口（QEMU）可能被其他窗口盖住，给一个直接把 Android 提到最前的入口。
        if (AppConfig.isMacOS) {
          items.add({'type': 'item', 'id': 'showEmulator', 'label': tr('show_emulator')});
        }
        items.add({'type': 'item', 'id': 'restart', 'label': tr('restart_android')});
        items.add({'type': 'item', 'id': 'stop', 'label': tr('turn_off_android_2')});
      case DroidShellState.starting:
        items.add({'type': 'item', 'id': 'stop', 'label': tr('turn_off_android_2')});
      case DroidShellState.notInstalled:
        items.add({'type': 'item', 'id': 'setup', 'label': tr('set_up_android')});
      case DroidShellState.stopping:
        break;
    }

    // 没有镜像时性能模式、常驻和安装应用都无从谈起，整组隐藏，只留引导与退出。
    if (image != null) {
      items.add({'type': 'separator'});
      items.add({
        'type': 'submenu',
        'label': tr('performance_mode'),
        'items': [
          for (final mode in PerformanceMode.values)
            {
              'type': 'item',
              'id': 'perf:${mode.rawValue}',
              'label': mode.title,
              'checked': settings.performanceMode == mode,
            },
        ],
      });
      items.add({
        'type': 'item',
        'id': 'alwaysReady',
        'label': tr('always_ready_start_with_this_computer'),
        'checked': settings.alwaysReady,
      });

      items.add({'type': 'separator'});
      if (apps.isNotEmpty) {
        items.add({
          'type': 'submenu',
          'label': tr('open_android_app'),
          'items': [
            for (final app in apps) {'type': 'item', 'id': 'open:${app.package}', 'label': app.label},
          ],
        });
      }
      items.add({'type': 'item', 'id': 'installApp', 'label': tr('install_android_app')});
    }

    items.add({'type': 'separator'});
    items.add({'type': 'item', 'id': 'settings', 'label': tr('settings')});
    items.add({'type': 'item', 'id': 'quit', 'label': trf('quit', [AppConfig.displayName])});

    final model = <String, dynamic>{
      'iconStyle': _iconStyle,
      'items': items,
    };
    unawaited(HostBridge.instance.setTray(model));
  }

  /// 托盘图标样式：运行实心、启动/停止中变暗、失败告警、未运行为描边。
  String get _iconStyle {
    switch (state) {
      case DroidShellState.running:
        return 'solid';
      case DroidShellState.starting:
      case DroidShellState.stopping:
        return 'dimmed';
      case DroidShellState.failed:
        return 'warning';
      case DroidShellState.off:
      case DroidShellState.notInstalled:
        return 'outline';
    }
  }

  @override
  void dispose() {
    _notificationTimer?.cancel();
    _hostEvents?.cancel();
    super.dispose();
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
