// 性能档位，以及每个档位当前实际生效的强度。
//
// PerformanceMode 是用户在界面上选的四档（会持久化），
// PerformanceLevel 是它映射出的 CPU / 内存配额（见 DroidShellController._applyPerformance）。

import 'package:droidshell/l10n/l10n.dart';

enum PerformanceMode {
  powerSaver('powerSaver', 'power_saver', 'leaf'),
  smart('smart', 'smart', 'wand'),
  standard('standard', 'standard', 'cpu'),
  performance('performance', 'performance', 'gauge');

  const PerformanceMode(this.rawValue, this.titleKey, this.symbol);

  final String rawValue;
  final String titleKey;
  final String symbol;

  String get title => tr(titleKey);

  String get summary {
    switch (this) {
      case PerformanceMode.powerSaver:
        return tr('android_only_runs_while_an_android_app_is');
      case PerformanceMode.smart:
        return tr('stays_ready_so_apps_open_instantly_and_adapts');
      case PerformanceMode.standard:
        return tr('android_runs_as_it_is_with_nothing_tuned');
      case PerformanceMode.performance:
        return tr('maximum_performance_all_the_time_every_core');
    }
  }

  static PerformanceMode fromRaw(String? value) {
    // 旧版本把“性能”存成 'game'，读回时要兼容。
    if (value == 'game') return PerformanceMode.performance;
    return values.firstWhere((mode) => mode.rawValue == value, orElse: () => PerformanceMode.smart);
  }
}

enum PerformanceLevel {
  saver('saving_power'),
  balanced('balanced'),
  standard('standard'),
  performance('performance');

  const PerformanceLevel(this.titleKey);

  final String titleKey;

  String get title => tr(titleKey);

  /// 允许 Android 使用的 CPU 比例；standard 与 performance 都不限制。
  double get cpuShare {
    switch (this) {
      case PerformanceLevel.saver:
        return 0.25;
      case PerformanceLevel.balanced:
        return 0.5;
      case PerformanceLevel.standard:
      case PerformanceLevel.performance:
        return 1;
    }
  }

  /// 通过 virtio-balloon 让 guest 实际可用内存占设置值的比例。
  /// 调小后多余内存会归还给宿主，代价是 Android 里更容易杀后台。
  double get memoryShare {
    switch (this) {
      case PerformanceLevel.saver:
        return 0.6;
      case PerformanceLevel.balanced:
        return 0.85;
      case PerformanceLevel.standard:
      case PerformanceLevel.performance:
        return 1;
    }
  }
}
