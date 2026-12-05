// 哪些 Android 应用可以使用相机、麦克风、位置等隐私数据。
// 状态来自 `dumpsys package <package>`，修改走 `pm grant` / `pm revoke`。
//
// 分类到 Android 权限的映射刻意做得“宽”：一个分类可能对应多个权限，
// 例如位置同时包含前台/后台、精确/粗略；判定是否允许时按主权限里“任一已授予”处理。

import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/core/adb/adb_connection.dart';
import 'package:droidshell/core/app/android_app.dart';

enum PrivacyCategory {
  camera('camera', 'camera', 'take_photos_and_record_video', ['CAMERA']),
  microphone('microphone', 'mic', 'record_audio', ['RECORD_AUDIO']),
  location('location', 'location', 'know_where_you_are', ['ACCESS_FINE_LOCATION', 'ACCESS_COARSE_LOCATION', 'ACCESS_BACKGROUND_LOCATION']),
  contacts('contacts', 'contacts', 'read_and_change_your_contacts', ['READ_CONTACTS', 'WRITE_CONTACTS', 'GET_ACCOUNTS']),
  calendars('calendars', 'calendar', 'read_and_change_your_calendars', ['READ_CALENDAR', 'WRITE_CALENDAR']),
  photos('photos_videos', 'photo', 'see_photos_and_videos', ['READ_MEDIA_IMAGES', 'READ_MEDIA_VIDEO', 'READ_MEDIA_VISUAL_USER_SELECTED']),
  music('music_audio', 'music', 'see_music_and_other_audio', ['READ_MEDIA_AUDIO']),
  files('files', 'folder', 'read_and_change_shared_files', ['READ_EXTERNAL_STORAGE', 'WRITE_EXTERNAL_STORAGE']),
  notifications('notifications', 'bell', 'send_notifications', ['POST_NOTIFICATIONS']),
  phone('phone', 'phone', 'make_and_manage_calls', ['READ_PHONE_STATE', 'READ_PHONE_NUMBERS', 'CALL_PHONE', 'ANSWER_PHONE_CALLS', 'ADD_VOICEMAIL', 'USE_SIP', 'ACCEPT_HANDOVER']),
  callLogs('call_logs', 'list', 'read_and_change_the_call_history', ['READ_CALL_LOG', 'WRITE_CALL_LOG', 'PROCESS_OUTGOING_CALLS']),
  messages('messages', 'message', 'send_and_read_text_messages', ['SEND_SMS', 'RECEIVE_SMS', 'READ_SMS', 'RECEIVE_WAP_PUSH', 'RECEIVE_MMS']),
  nearby('nearby_devices', 'nearby', 'find_and_connect_to_nearby_devices', ['BLUETOOTH_SCAN', 'BLUETOOTH_CONNECT', 'BLUETOOTH_ADVERTISE', 'NEARBY_WIFI_DEVICES', 'UWB_RANGING']),
  bodySensors('body_sensors', 'heart', 'read_heart_rate_and_other_body_sensors', ['BODY_SENSORS', 'BODY_SENSORS_BACKGROUND']),
  activity('physical_activity', 'walk', 'know_when_you_walk_run_or_cycle', ['ACTIVITY_RECOGNITION']);

  const PrivacyCategory(this.titleKey, this.symbol, this.detailKey, this.permissionNames);

  final String titleKey;
  final String symbol;
  final String detailKey;
  final List<String> permissionNames;

  String get title => tr(titleKey);

  String get detail => tr(detailKey);

  List<String> get permissions => permissionNames.map((name) => 'android.permission.$name').toList();

  /// 后台/扩展权限：授予主权限时不应连带授予它们。
  static const Set<String> extensions = {
    'android.permission.ACCESS_BACKGROUND_LOCATION',
    'android.permission.BODY_SENSORS_BACKGROUND',
  };
}

class AppPermission {
  AppPermission(this.name, this.granted, this.fixed);

  final String name;
  final bool granted;
  final bool fixed;
}

class PrivacyAccess {
  const PrivacyAccess(this.allowed, this.locked);

  final bool allowed;
  final bool locked;
}

class PrivacyCenter extends ChangeNotifier {
  PrivacyCenter._();

  static final PrivacyCenter instance = PrivacyCenter._();

  final Map<String, Map<String, AppPermission>> permissions = {};
  bool loading = false;
  final Set<String> changing = {};
  String? failure;

  /// 某个应用在某个分类下的访问状态；返回 null 表示应用没有申请过这类权限。
  PrivacyAccess? accessOf(AndroidApp app, PrivacyCategory category) {
    final state = permissions[app.package];
    if (state == null) return null;
    final requested = category.permissions.where(state.containsKey).map((name) => state[name]!).toList();
    if (requested.isEmpty) return null;
    // 只看主权限（排除后台定位等扩展权限），任一授予就算允许。
    final main = requested.where((permission) => !PrivacyCategory.extensions.contains(permission.name)).toList();
    final allowed = (main.isEmpty ? requested : main).any((permission) => permission.granted);
    // 全部被系统策略固定（SYSTEM_FIXED / POLICY_FIXED）时开关要置灰。
    return PrivacyAccess(allowed, requested.every((permission) => permission.fixed));
  }

  List<AndroidApp> appsIn(PrivacyCategory category, List<AndroidApp> apps) {
    final list = apps.where((app) => accessOf(app, category) != null).toList()
      ..sort((a, b) => a.label.toLowerCase().compareTo(b.label.toLowerCase()));
    return list;
  }

  List<PrivacyCategory> categoriesFor(AndroidApp app) =>
      PrivacyCategory.values.where((category) => accessOf(app, category) != null).toList();

  bool isChanging(AndroidApp app, PrivacyCategory category) => changing.contains('${app.package}|${category.name}');

  Future<void> refresh(List<AndroidApp> apps, AdbConnection adb) async {
    // 包名会被拼进 shell 命令，先过滤掉不合法的，避免命令注入。
    final packages = apps.map((app) => app.package).where(_isSafePackage).toList();
    if (packages.isEmpty || loading) return;
    loading = true;
    notifyListeners();
    try {
      // 一次 shell 里跑完所有包：用 @@@ 包名做分隔，再用 sed 只截取 runtime permissions 段。
      final script = packages
          .map((package) => "echo '@@@ $package'; dumpsys package $package | sed -n '/runtime permissions:/,/^ *\$/p'")
          .join('; ');
      final text = await adb.execString(script, timeout: const Duration(seconds: 60));
      final parsed = _parse(text);
      permissions
        ..clear()
        ..addAll(parsed);
    } catch (error) {
      failure = error.toString();
    } finally {
      loading = false;
      notifyListeners();
    }
  }

  Future<void> set(bool allowed, AndroidApp app, PrivacyCategory category, AdbConnection adb) async {
    if (!_isSafePackage(app.package)) return;
    final state = permissions[app.package];
    if (state == null) return;
    // 只改能改的权限：系统固定的跳过；关闭时只回收当前已授予的。
    final names = category.permissions.where((name) {
      final permission = state[name];
      if (permission == null || permission.fixed) return false;
      return allowed ? !PrivacyCategory.extensions.contains(name) : permission.granted;
    }).toList();
    if (names.isEmpty) return;

    final key = '${app.package}|${category.name}';
    // 用 package|category 作为“正在切换”的标记，让对应行的开关显示进度圈。
    changing.add(key);
    notifyListeners();
    String? problem;
    try {
      for (final name in names) {
        final output = await adb.execString('pm ${allowed ? 'grant' : 'revoke'} ${app.package} $name',
            timeout: const Duration(seconds: 20));
        if (output.contains('Exception')) problem = output.split('\n').first;
      }
      // 改完重新 dumpsys 一次，用设备真实状态覆盖本地缓存（grant 可能被策略拒绝）。
      final text = await adb.execString(
          "dumpsys package ${app.package} | sed -n '/runtime permissions:/,/^ *\$/p'",
          timeout: const Duration(seconds: 20));
      permissions[app.package] = _parsePermissions(text);
    } catch (error) {
      problem = error.toString();
    } finally {
      changing.remove(key);
      if (problem != null) failure = trf('android_didn_t_change_1_for_2_3', [category.title, app.label, problem]);
      notifyListeners();
    }
  }

  /// 把多段输出按 `@@@ ` 分隔符拆回“包名 -> 权限表”。
  static Map<String, Map<String, AppPermission>> _parse(String text) {
    final result = <String, Map<String, AppPermission>>{};
    for (final block in text.split('@@@ ').skip(1)) {
      final lines = const LineSplitter().convert(block);
      if (lines.isEmpty) continue;
      final package = lines.first.trim();
      if (package.isEmpty) continue;
      result[package] = _parsePermissions(lines.skip(1).join('\n'));
    }
    return result;
  }

  /// 解析 dumpsys 里形如 `android.permission.CAMERA: granted=true, flags=[...]` 的行。
  static Map<String, AppPermission> _parsePermissions(String text) {
    final result = <String, AppPermission>{};
    for (final raw in const LineSplitter().convert(text)) {
      final line = raw.trim();
      final marker = line.indexOf(': granted=');
      if (marker < 0) continue;
      final name = line.substring(0, marker);
      final rest = line.substring(marker + ': granted='.length);
      final flagsIndex = rest.indexOf('flags=[');
      final flags = flagsIndex >= 0 ? rest.substring(flagsIndex + 'flags=['.length) : '';
      result[name] = AppPermission(
        name,
        rest.startsWith('true'),
        flags.contains('SYSTEM_FIXED') || flags.contains('POLICY_FIXED'),
      );
    }
    return result;
  }

  /// 只允许字母、数字、点、下划线：包名会直接拼进 shell 命令，必须白名单校验。
  static bool _isSafePackage(String package) {
    if (package.isEmpty) return false;
    return package.codeUnits.every((code) =>
        (code >= 0x30 && code <= 0x39) ||
        (code >= 0x41 && code <= 0x5a) ||
        (code >= 0x61 && code <= 0x7a) ||
        code == 0x2e ||
        code == 0x5f);
  }
}
