// Android 里已安装的应用，数据来自 bridge app 导出的 apps.json。
//
// AndroidApp 只是 data class；AppStore 负责把最近一次结果缓存到
// apps.json，这样 Android 没启动时界面也还能显示应用列表。

import 'dart:convert';

import 'package:droidshell/core/host/paths.dart';

class AndroidApp {
  AndroidApp({
    required this.package,
    required this.activity,
    required this.label,
    this.versionName = '',
    this.isSystem = false,
    this.adaptiveIcon = false,
    this.updated = 0,
    this.isGame = false,
  });

  final String package;
  final String activity;
  final String label;
  final String versionName;
  final bool isSystem;
  final bool adaptiveIcon;
  final int updated;
  final bool isGame;

  factory AndroidApp.fromJson(Map<String, dynamic> json) => AndroidApp(
        package: json['package'] as String? ?? '',
        activity: json['activity'] as String? ?? '',
        label: json['label'] as String? ?? '',
        versionName: json['versionName'] as String? ?? '',
        isSystem: json['system'] as bool? ?? false,
        adaptiveIcon: json['adaptive'] as bool? ?? false,
        updated: (json['updated'] as num?)?.toInt() ?? 0,
        isGame: json['game'] as bool? ?? false,
      );
}

class AppStore {
  /// 读取缓存；文件不存在或解析失败都当成“还没有应用”，不让界面抛异常。
  static List<AndroidApp> load() {
    try {
      final file = DroidShellPaths.apps;
      if (!file.existsSync()) return [];
      final list = jsonDecode(file.readAsStringSync()) as List<dynamic>;
      return list.map((item) => AndroidApp.fromJson(item as Map<String, dynamic>)).toList();
    } catch (_) {
      return [];
    }
  }

  /// 字段名与 AndroidApp.fromJson 一一对应，写盘失败（比如磁盘已满）时静默忽略。
  static void save(List<AndroidApp> apps) {
    try {
      final data = apps
          .map((app) => {
                'package': app.package,
                'activity': app.activity,
                'label': app.label,
                'versionName': app.versionName,
                'system': app.isSystem,
                'adaptive': app.adaptiveIcon,
                'updated': app.updated,
                'game': app.isGame,
              })
          .toList();
      DroidShellPaths.apps.writeAsStringSync(jsonEncode(data), flush: true);
    } catch (_) {}
  }
}
