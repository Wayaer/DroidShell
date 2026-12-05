// 应用持续维护的状态文件，外部工具可以直接读取它判断当前情况。

import 'dart:convert';

import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/core/host/paths.dart';

/// 六个状态。rawValue 会原样写进 status.json，给外部工具消费，所以不要随意改。
enum DroidShellState {
  notInstalled('notInstalled', 'not_set_up'),
  off('off', 'off'),
  starting('starting', 'starting'),
  running('running', 'running_2'),
  stopping('stopping', 'turning_off'),
  failed('failed', 'stopped_with_an_error');

  const DroidShellState(this.rawValue, this.titleKey);

  final String rawValue;
  final String titleKey;

  String get title => tr(titleKey);

  bool get isActive => this == starting || this == running || this == stopping;

  static DroidShellState fromRaw(String? value) {
    return values.firstWhere((state) => state.rawValue == value, orElse: () => off);
  }
}

/// status.json 的内容快照。读写都刻意容错：文件不存在或内容损坏时不让界面崩。
class DroidShellStatus {
  DroidShellStatus({
    required this.state,
    this.message,
    this.adbPort = 58526,
    this.androidVersion,
    this.pid = 0,
    DateTime? updated,
    this.mode,
    this.level,
    this.vmPID,
  }) : updated = updated ?? DateTime.now();

  final DroidShellState state;
  final String? message;
  final int adbPort;
  final String? androidVersion;
  final int pid;
  final DateTime updated;
  final String? mode;
  final String? level;
  final int? vmPID;

  Map<String, dynamic> toJson() => {
        'state': state.rawValue,
        if (message != null) 'message': message,
        'adbPort': adbPort,
        if (androidVersion != null) 'androidVersion': androidVersion,
        'pid': pid,
        'updated': updated.toIso8601String(),
        if (mode != null) 'mode': mode,
        if (level != null) 'level': level,
        if (vmPID != null) 'vmPID': vmPID,
      };

  static DroidShellStatus? read() {
    try {
      final file = DroidShellPaths.status;
      if (!file.existsSync()) return null;
      final json = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      return DroidShellStatus(
        state: DroidShellState.fromRaw(json['state'] as String?),
        message: json['message'] as String?,
        adbPort: (json['adbPort'] as num?)?.toInt() ?? 58526,
        androidVersion: json['androidVersion'] as String?,
        pid: (json['pid'] as num?)?.toInt() ?? 0,
        updated: DateTime.tryParse(json['updated'] as String? ?? '') ?? DateTime.now(),
        mode: json['mode'] as String?,
        level: json['level'] as String?,
        vmPID: (json['vmPID'] as num?)?.toInt(),
      );
    } catch (_) {
      return null;
    }
  }

  void write() {
    try {
      DroidShellPaths.status.writeAsStringSync(jsonEncode(toJson()), flush: true);
    } catch (_) {}
  }
}
