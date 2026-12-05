// 把 Android 的通知搬到电脑上。
//
// bridge app 里的 NotificationListenerService 维护当前活跃通知；
// Flutter 侧每隔几秒读一次，再转给原生宿主（macOS 通知中心 / Windows toast）。
//
// 去重靠 key + posted：同一个 key、同一个时间戳就认为已经展示过。

import 'package:droidshell/host/host_bridge.dart';
import 'package:droidshell/core/app/android_app.dart';

class AndroidNotification {
  AndroidNotification({
    required this.key,
    required this.package,
    required this.title,
    required this.text,
    required this.posted,
    this.ongoing = false,
  });

  final String key;
  final String package;
  final String title;
  final String text;
  final int posted;
  final bool ongoing;

  factory AndroidNotification.fromJson(Map<String, dynamic> json) => AndroidNotification(
        key: json['key'] as String? ?? '',
        package: json['package'] as String? ?? '',
        title: json['title'] as String? ?? '',
        text: json['text'] as String? ?? '',
        posted: (json['posted'] as num?)?.toInt() ?? 0,
        ongoing: json['ongoing'] as bool? ?? false,
      );
}

class NotificationRelay {
  NotificationRelay._();

  static final NotificationRelay instance = NotificationRelay._();

  final Map<String, int> _shown = {};
  bool _primed = false;

  Future<void> requestPermission() => HostBridge.instance.requestNotifications();

  Future<void> update(List<AndroidNotification> notifications, List<AndroidApp> apps) async {
    // 常驻通知（ongoing，如音乐播放）和完全空的通知不弹，否则会骚扰用户。
    final visible = notifications
        .where((notification) => !notification.ongoing && !(notification.title.isEmpty && notification.text.isEmpty))
        .toList();
    final current = {for (final notification in visible) notification.key: notification.posted};

    // 第一次同步只记录现状，不补弹历史通知——否则每次启动 Android 都会刷屏。
    if (_primed) {
      for (final notification in visible) {
        if (_shown[notification.key] == notification.posted) continue;
        final label = apps.where((app) => app.package == notification.package).map((app) => app.label).firstOrNull;
        await HostBridge.instance.showNotification({
          'id': notification.key,
          'package': notification.package,
          'title': notification.title.isEmpty ? (label ?? notification.package) : notification.title,
          'subtitle': label ?? '',
          'body': notification.text,
        });
      }
      // 消失的通知要从通知中心撤掉，避免留下点了没反应的条目。
      final gone = _shown.keys.where((key) => !current.containsKey(key)).toList();
      if (gone.isNotEmpty) await HostBridge.instance.removeNotifications(gone);
    }

    _shown
      ..clear()
      ..addAll(current);
    _primed = true;
  }

  /// Android 停止时调用：清掉记录并重新进入“只记录不弹”的状态。
  void reset() {
    _primed = false;
    _shown.clear();
  }
}

extension _FirstOrNull<T> on Iterable<T> {
  T? get firstOrNull => isEmpty ? null : first;
}
