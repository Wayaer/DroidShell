// Dart 与原生宿主之间唯一的桥。
//
// 业务逻辑全部留在 Dart 侧。原生只做 Flutter 做不到的事：拉起 QEMU、持有它的窗口、
// 托盘 / 菜单栏、系统通知、登录项、文件选择器与 shell 集成。
//
// 两个平台暴露同样的四个 C 函数，所以接口后面只有一份实现：
//   macOS   macos/Runner/HostBridge.swift
//   Windows windows/host/src/lib.rs
//
// 方法名、参数结构与事件名在两端完全一致。

import 'dart:async';

import 'package:droidshell/host/ffi_host.dart';

class HostInfo {
  const HostInfo({
    required this.platform,
    this.qemuPath,
    this.qemuImgPath,
    this.firmwarePath,
    this.bundlePath,
    this.version,
  });

  final String platform;
  final String? qemuPath;
  final String? qemuImgPath;
  final String? firmwarePath;
  final String? bundlePath;
  final String? version;

  bool get hasQemu => qemuPath != null;
}

abstract class HostBridge {
  static final HostBridge instance = FfiHost();

  /// 宿主事件：`vm.exited`、`tray.menu`、`links.uriOpened`、`files.opened`、
  /// `notification.clicked`。
  Stream<Map<String, dynamic>> get events;

  Future<HostInfo> info();

  Future<int?> startVm({
    required String executable,
    required List<String> arguments,
    required String workingDirectory,
    Map<String, String>? environment,
  });

  Future<void> stopVm(int pid, {int graceMs = 8000});

  Future<bool> isVmRunning(int pid);

  Future<void> killStale(String pidFile);

  Future<void> setTray(Map<String, dynamic> model);

  Future<void> requestNotifications();

  Future<void> showNotification(Map<String, dynamic> notification);

  Future<void> removeNotifications(List<String> ids);

  Future<bool> getAutostart();

  Future<void> setAutostart(bool value);

  Future<List<String>> openFiles({
    List<String> extensions = const [],
    bool allowDirectories = false,
    bool multiple = true,
  });

  Future<void> openPath(String path);

  Future<void> revealPath(String path);

  Future<void> showWindow();

  /// 把 Android 的模拟器窗口（QEMU）抬到最前，仅 macOS 实现。
  Future<void> showEmulator();

  Future<void> hideWindow();

  Future<void> quit();
}
