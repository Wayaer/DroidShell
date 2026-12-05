// 两个平台的原生宿主都只暴露同样四个 C 函数，所以 Dart 侧只需要一份实现：
//
//   macOS   macos/Runner/HostBridge.swift -> 符号导出在 app 可执行文件里
//   Windows windows/host/src/lib.rs      -> droidshell_host.dll
//
//   int32  los_init()
//   char*  los_call(method, args_json)   -> {"ok":true,"value":...} | {"ok":false,...}
//   char*  los_poll_events()             -> [ {...}, ... ]
//   void   los_free(char*)
//
// 事件由定时器拉取（FFI 无法主动回调 Dart）；载荷结构与旧 Swift 宿主
// 通过 EventChannel 发送的保持一致，因此上层逻辑无需区分平台。

import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:droidshell/host/host_bridge.dart';

typedef _CallNative = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _CallDart = Pointer<Utf8> Function(Pointer<Utf8>, Pointer<Utf8>);
typedef _PollNative = Pointer<Utf8> Function();
typedef _PollDart = Pointer<Utf8> Function();
typedef _FreeNative = Void Function(Pointer<Utf8>);
typedef _FreeDart = void Function(Pointer<Utf8>);
typedef _InitNative = Int32 Function();
typedef _InitDart = int Function();

class FfiHost implements HostBridge {
  FfiHost() {
    try {
      final library = _open();
      final init = library.lookupFunction<_InitNative, _InitDart>('los_init');
      _call = library.lookupFunction<_CallNative, _CallDart>('los_call');
      _poll = library.lookupFunction<_PollNative, _PollDart>('los_poll_events');
      _free = library.lookupFunction<_FreeNative, _FreeDart>('los_free');
      _ready = init() == 0;
    } on Object catch (error) {
      // 缺 dll 或缺符号：降级成“没有原生能力的宿主”，
      // 之后所有 _invoke 都返回 null，界面仍然可用（只是无法启动 VM）。
      _ready = false;
      debugPrint('HostBridge: native host unavailable ($error)');
    }
  }

  // 200ms 一次：足够让托盘点击与 VM 退出事件看起来是实时的，又不至于空转太凶。
  static const Duration _pollInterval = Duration(milliseconds: 200);

  /// Windows 把宿主编成 exe 旁边的 dll；macOS 则把 Swift 的 `@_cdecl` 函数
  /// 直接导出在 app 可执行文件里，因此用 process() 打开当前进程。
  static DynamicLibrary _open() {
    if (Platform.isWindows) return DynamicLibrary.open('droidshell_host.dll');
    return DynamicLibrary.process();
  }

  _CallDart? _call;
  _PollDart? _poll;
  _FreeDart? _free;
  bool _ready = false;

  StreamController<Map<String, dynamic>>? _controller;
  Timer? _timer;

  @override
  Stream<Map<String, dynamic>> get events {
    // 广播流 + 引用计数式的定时器：没有监听者时停掉轮询，省电。
    _controller ??= StreamController<Map<String, dynamic>>.broadcast(
      onListen: () {
        _timer ??= Timer.periodic(_pollInterval, (_) => _drain());
      },
      onCancel: () {
        _timer?.cancel();
        _timer = null;
      },
    );
    return _controller!.stream;
  }

  void _drain() {
    final poll = _poll;
    final free = _free;
    if (!_ready || poll == null || free == null) return;
    final out = poll();
    // nullptr 表示本次没有事件。
    if (out == nullptr) return;
    try {
      final decoded = jsonDecode(out.toDartString());
      if (decoded is List) {
        for (final event in decoded) {
          if (event is Map) {
            _controller?.add(Map<String, dynamic>.from(event));
          }
        }
      }
    } on FormatException {
      // 一批事件解析失败也不能打断轮询定时器，否则之后的事件全都收不到。
    } finally {
      // 原生侧分配的内存必须由 Dart 侧调 los_free 释放，否则每次都泄漏。
      free(out);
    }
  }

  /// 调用原生方法：约定返回 `{"ok":true,"value":...}`，只有 ok 为 true 才取 value。
  /// 未就绪 / 返回空指针 / 解析失败一律返回 null，由调用方决定默认值。
  dynamic _invoke(String method, [Map<String, dynamic>? arguments]) {
    final call = _call;
    final free = _free;
    if (!_ready || call == null || free == null) return null;

    final name = method.toNativeUtf8();
    final payload = jsonEncode(arguments ?? const <String, dynamic>{}).toNativeUtf8();
    try {
      final out = call(name, payload);
      if (out == nullptr) return null;
      try {
        final decoded = jsonDecode(out.toDartString());
        if (decoded is Map && decoded['ok'] == true) return decoded['value'];
        return null;
      } finally {
        free(out);
      }
    } on FormatException {
      return null;
    } finally {
      // 入参是本端用 malloc 分配的，调用结束就释放；返回值由上面的 free(out) 处理。
      malloc.free(name);
      malloc.free(payload);
    }
  }

  @override
  Future<HostInfo> info() async {
    final value = _invoke('host.info');
    final map = value is Map ? Map<String, dynamic>.from(value) : const <String, dynamic>{};
    return HostInfo(
      platform: map['platform'] as String? ?? 'unknown',
      qemuPath: map['qemuPath'] as String?,
      qemuImgPath: map['qemuImgPath'] as String?,
      firmwarePath: map['firmwarePath'] as String?,
      bundlePath: map['bundlePath'] as String?,
      version: map['version'] as String?,
    );
  }

  @override
  Future<int?> startVm({
    required String executable,
    required List<String> arguments,
    required String workingDirectory,
    Map<String, String>? environment,
  }) async {
    final payload = <String, dynamic>{
      'executable': executable,
      'arguments': arguments,
      'workingDirectory': workingDirectory,
    };
    if (environment != null) payload['environment'] = environment;
    final value = _invoke('vm.start', payload);
    return value is int ? value : null;
  }

  @override
  Future<void> stopVm(int pid, {int graceMs = 8000}) async {
    _invoke('vm.stop', {'pid': pid, 'graceMs': graceMs});
  }

  @override
  Future<bool> isVmRunning(int pid) async => _invoke('vm.isRunning', {'pid': pid}) == true;

  @override
  Future<void> killStale(String pidFile) async {
    _invoke('vm.killStale', {'pidFile': pidFile});
  }

  @override
  Future<void> setTray(Map<String, dynamic> model) async {
    _invoke('tray.set', model);
  }

  @override
  Future<void> requestNotifications() async {
    _invoke('notify.request');
  }

  @override
  Future<void> showNotification(Map<String, dynamic> notification) async {
    _invoke('notify.show', notification);
  }

  @override
  Future<void> removeNotifications(List<String> ids) async {
    _invoke('notify.remove', {'ids': ids});
  }

  @override
  Future<bool> getAutostart() async => _invoke('autostart.get') == true;

  @override
  Future<void> setAutostart(bool value) async {
    _invoke('autostart.set', {'value': value});
  }

  @override
  Future<List<String>> openFiles({
    List<String> extensions = const [],
    bool allowDirectories = false,
    bool multiple = true,
  }) async {
    final value = _invoke('dialog.openFiles', {
      'extensions': extensions,
      'allowDirectories': allowDirectories,
      'multiple': multiple,
    });
    if (value is List) return value.whereType<String>().toList();
    return const [];
  }

  @override
  Future<void> openPath(String path) async {
    _invoke('shell.openPath', {'path': path});
  }

  @override
  Future<void> revealPath(String path) async {
    _invoke('shell.revealPath', {'path': path});
  }

  @override
  Future<void> showWindow() async {
    _invoke('window.show');
  }

  @override
  Future<void> showEmulator() async {
    _invoke('vm.showWindow');
  }

  @override
  Future<void> dockEmulator({
    required double x,
    required double y,
    required double width,
    required double height,
    required double scale,
    required bool visible,
  }) async {
    _invoke('vm.dock', {'x': x, 'y': y, 'width': width, 'height': height, 'scale': scale, 'visible': visible});
  }

  @override
  Future<void> compactWindow({
    required bool enabled,
    required double width,
    required double height,
    required double scale,
  }) async {
    _invoke('window.compact', {'enabled': enabled, 'width': width, 'height': height, 'scale': scale});
  }

  @override
  Future<void> hideWindow() async {
    _invoke('window.hide');
  }

  @override
  Future<void> quit() async {
    _invoke('app.quit');
  }
}
