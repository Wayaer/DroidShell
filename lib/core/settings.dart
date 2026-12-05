// 设置项（系统、性能、应用、文件、存储、高级）。
//
// 统一存成 support 目录下的 settings.json，让 macOS 与 Windows 共享同一套代码。
// 登录项注册不在这里，而是交给原生宿主（HostBridge.setAutostart）。
//
// 持久化路径：<support>/settings.json，support 由 DroidShellPaths 决定
// （macOS 为 ~/Library/Application Support/DroidShell/）。

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart';

import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/core/host/paths.dart';
import 'package:droidshell/core/device/performance.dart';

enum ResourcesMode {
  automatic('automatic', 'smart_standard_and_performance_keep_android'),
  asNeeded('as_needed', 'android_starts_when_you_open_an_android_app'),
  continuous('continuous', 'android_stays_ready_in_the_background_so_apps');

  const ResourcesMode(this.titleKey, this.detailKey);

  final String titleKey;
  final String detailKey;

  String get title => tr(titleKey);

  String get detail => tr(detailKey);

  static ResourcesMode fromRaw(String? value) =>
      values.firstWhere((mode) => mode.name == value, orElse: () => ResourcesMode.automatic);
}

class DroidShellSettings extends ChangeNotifier {
  DroidShellSettings._();

  static final DroidShellSettings instance = DroidShellSettings._();

  File get _file => File('${DroidShellPaths.support.path}/settings.json');

  ResourcesMode resources = ResourcesMode.automatic;
  int idleMinutes = 5;
  int memoryMB = defaultMemoryMB;
  int cpuCount = defaultCPUCount;
  bool developerMode = true;
  bool microphone = false;
  bool notifications = true;
  PerformanceMode performanceMode = PerformanceMode.smart;
  bool controllers = false;
  bool autoCleanup = true;
  bool startAtLogin = false;

  /// 'system'、'en' 或 'zh'；默认中文。
  String language = 'zh';

  // 只加载一次：重复调用直接返回，避免用磁盘内容覆盖用户刚改的值。
  bool _loaded = false;

  /// 读取 settings.json；字段缺失时保留字段默认值，所以旧版本配置文件也能用。
  Future<void> load() async {
    if (_loaded) return;
    _loaded = true;
    try {
      if (_file.existsSync()) {
        final json = jsonDecode(await _file.readAsString()) as Map<String, dynamic>;
        resources = ResourcesMode.fromRaw(json['resources'] as String?);
        idleMinutes = (json['idleMinutes'] as num?)?.toInt() ?? idleMinutes;
        memoryMB = (json['memoryMB'] as num?)?.toInt() ?? memoryMB;
        cpuCount = (json['cpuCount'] as num?)?.toInt() ?? cpuCount;
        developerMode = json['developerMode'] as bool? ?? developerMode;
        microphone = json['microphone'] as bool? ?? microphone;
        notifications = json['notifications'] as bool? ?? notifications;
        performanceMode = PerformanceMode.fromRaw(json['performanceMode'] as String?);
        controllers = json['controllers'] as bool? ?? controllers;
        autoCleanup = json['autoCleanup'] as bool? ?? autoCleanup;
        startAtLogin = json['startAtLogin'] as bool? ?? startAtLogin;
        language = json['language'] as String? ?? language;
      }
    } catch (_) {}
    notifyListeners();
  }

  Future<void> _save() async {
    try {
      await _file.writeAsString(jsonEncode({
        'resources': resources.name,
        'idleMinutes': idleMinutes,
        'memoryMB': memoryMB,
        'cpuCount': cpuCount,
        'developerMode': developerMode,
        'microphone': microphone,
        'notifications': notifications,
        'performanceMode': performanceMode.rawValue,
        'controllers': controllers,
        'autoCleanup': autoCleanup,
        'startAtLogin': startAtLogin,
        'language': language,
      }), flush: true);
    } catch (_) {}
  }

  /// “常驻”是 startAtLogin 与 resources 的组合视图：
  /// 只要要求开机自启、且资源模式不是“按需”，就算常驻。
  bool get alwaysReady => startAtLogin && resources != ResourcesMode.asNeeded;

  set alwaysReady(bool value) {
    startAtLogin = value;
    // 两个开关互相约束：要常驻就不能是“按需”，不常驻则必然退回“按需”。
    if (value && resources == ResourcesMode.asNeeded) resources = ResourcesMode.automatic;
    if (!value) resources = ResourcesMode.asNeeded;
    _save();
    notifyListeners();
  }

  /// 改完立即落盘并通知界面，避免每个 setter 都自己调 _save + notifyListeners。
  void update(void Function() change) {
    change();
    _save();
    notifyListeners();
  }

  static int get defaultCPUCount => min(Platform.numberOfProcessors, 6);

  static int get defaultMemoryMB {
    // Dart 的 Platform 不暴露物理内存大小，这里给一个保守默认值；
    // 真需要总量时由原生宿主提供（host.info）。
    return 4096;
  }

  List<int> get memoryChoices => const [2048, 3072, 4096, 6144, 8192, 12288];
  List<int> get cpuChoices => List<int>.generate(max(Platform.numberOfProcessors, 1), (index) => index + 1);
}
