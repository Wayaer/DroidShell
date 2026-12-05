// 复现 macOS 观感的共用设置组件：彩色图标块、Android 机器人徽标、分组卡片与忙碌遮罩。

import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'package:droidshell/core/status.dart';
import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/ui/theme.dart';

class SettingsTile extends StatelessWidget {
  const SettingsTile({super.key, required this.icon, required this.tint, this.size = 22});

  final IconData icon;
  final Color tint;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(size * 0.24),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [tint.withValues(alpha: 0.82), tint],
        ),
        border: Border.all(color: Colors.white.withValues(alpha: 0.18), width: 0.5),
        boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.12), blurRadius: size * 0.03, offset: Offset(0, size * 0.02))],
      ),
      child: Icon(icon, size: size * 0.56, color: Colors.white),
    );
  }
}

/// Android 机器人头像，画法对齐原生菜单栏图标（MenuBarIcon.swift），
/// 保证托盘与窗口里的图标看起来是同一个。
class AndroidRobot extends StatelessWidget {
  const AndroidRobot({super.key, required this.size, this.color = Colors.white});

  final double size;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return CustomPaint(size: Size.square(size), painter: _AndroidRobotPainter(color));
  }
}

class _AndroidRobotPainter extends CustomPainter {
  _AndroidRobotPainter(this.color);

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final scale = size.width / 18;
    final center = Offset(9 * scale, 3.5 * scale);
    final radius = 7.2 * scale;

    final dome = Path()
      ..moveTo(center.dx - radius, center.dy)
      ..arcTo(Rect.fromCircle(center: center, radius: radius), math.pi, math.pi, false)
      ..close();

    final antennae = Path();
    for (final side in [-1.0, 1.0]) {
      final angle = math.pi / 180 * (side < 0 ? 122 : 58);
      antennae.moveTo(
        center.dx + math.cos(angle) * (radius - 1.2 * scale),
        center.dy + math.sin(angle) * (radius - 1.2 * scale),
      );
      antennae.lineTo(
        center.dx + math.cos(angle) * (radius + 3.2 * scale),
        center.dy + math.sin(angle) * (radius + 3.2 * scale),
      );
    }

    final paint = Paint()..color = color;
    canvas.drawPath(dome, paint);
    canvas.drawPath(
      antennae,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5 * scale
        ..strokeCap = StrokeCap.round,
    );

    final eye = Paint()..color = const Color(0xC0000000);
    final eyeRadius = 0.95 * scale;
    canvas.drawCircle(Offset(center.dx - 3.1 * scale, center.dy + 2.9 * scale), eyeRadius, eye);
    canvas.drawCircle(Offset(center.dx + 3.1 * scale, center.dy + 2.9 * scale), eyeRadius, eye);
  }

  @override
  bool shouldRepaint(covariant _AndroidRobotPainter oldDelegate) => oldDelegate.color != color;
}

class AndroidBadge extends StatelessWidget {
  const AndroidBadge({super.key, required this.state, this.size = 34});

  final DroidShellState state;
  final double size;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xFF4DDB8A), Color(0xFF219E66)],
        ),
      ),
      child: AndroidRobot(size: size * 0.62),
    );
  }
}

class StatusDot extends StatelessWidget {
  const StatusDot({super.key, required this.state, this.size = 10});

  final DroidShellState state;
  final double size;

  Color get color {
    switch (state) {
      case DroidShellState.running:
        return const Color(0xFF34C759);
      case DroidShellState.starting:
      case DroidShellState.stopping:
        return const Color(0xFFFF9500);
      case DroidShellState.failed:
        return const Color(0xFFFF3B30);
      case DroidShellState.off:
      case DroidShellState.notInstalled:
        return const Color(0xFF8E8E93);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: color,
        shape: BoxShape.circle,
        border: Border.all(color: context.cardColor, width: 2),
      ),
    );
  }
}

/// 分组表单卡：可选标题、行之间 1pt 分隔线、可选页脚说明。
class SettingsSectionCard extends StatelessWidget {
  const SettingsSectionCard({
    super.key,
    this.title,
    this.footer,
    required this.children,
    this.padding = const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
  });

  final String? title;
  final String? footer;
  final List<Widget> children;
  final EdgeInsets padding;

  @override
  Widget build(BuildContext context) {
    final rows = <Widget>[];
    // 在相邻两行之间插入分隔线，首行之前不加。
    for (var index = 0; index < children.length; index++) {
      if (index > 0) {
        rows.add(Divider(height: 1, thickness: 1, color: context.separatorColor));
      }
      rows.add(Padding(padding: padding, child: children[index]));
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (title != null)
          Padding(
            padding: const EdgeInsets.only(left: 4, bottom: 6),
            child: Text(
              title!.toUpperCase(),
              style: TextStyle(fontSize: 11, fontWeight: FontWeight.w600, letterSpacing: 0.4, color: context.secondaryText),
            ),
          ),
        Container(
          decoration: BoxDecoration(
            color: context.cardColor,
            borderRadius: BorderRadius.circular(AppTheme.cardRadius),
            border: Border.all(color: context.borderColor),
          ),
          child: Column(children: rows),
        ),
        if (footer != null)
          Padding(
            padding: const EdgeInsets.only(left: 4, top: 6),
            child: Text(footer!, style: TextStyle(fontSize: 12, color: context.secondaryText, height: 1.35)),
          ),
      ],
    );
  }
}

class SettingRow extends StatelessWidget {
  const SettingRow({super.key, required this.title, this.subtitle, this.trailing, this.onTap});

  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final content = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(title, style: const TextStyle(fontSize: 13)),
              if (subtitle != null) ...[
                const SizedBox(height: 2),
                Text(subtitle!, style: TextStyle(fontSize: 12, color: context.secondaryText, height: 1.3)),
              ],
            ],
          ),
        ),
        if (trailing != null) ...[const SizedBox(width: 12), trailing!],
      ],
    );
    if (onTap == null) return content;
    return InkWell(onTap: onTap, child: content);
  }
}

/// 行内取值菜单：当前值 + 小箭头，高度与普通行的标题一致。
/// Material 的 DropdownButton 自带 48pt 最小高度，会把整行撑高，故不用它。
class SettingMenuButton<T> extends StatelessWidget {
  const SettingMenuButton({
    super.key,
    required this.valueLabel,
    required this.items,
    required this.onSelected,
  });

  final String valueLabel;
  final List<PopupMenuEntry<T>> items;
  final ValueChanged<T> onSelected;

  @override
  Widget build(BuildContext context) {
    return PopupMenuButton<T>(
      tooltip: '',
      padding: EdgeInsets.zero,
      onSelected: onSelected,
      itemBuilder: (context) => items,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(valueLabel, style: const TextStyle(fontSize: 13)),
          Icon(Icons.arrow_drop_down, size: 18, color: context.secondaryText),
        ],
      ),
    );
  }
}

class ToggleRow extends StatelessWidget {
  const ToggleRow({super.key, required this.title, this.subtitle, required this.value, required this.onChanged});

  final String title;
  final String? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) {
    return SettingRow(
      title: title,
      subtitle: subtitle,
      trailing: Switch(value: value, onChanged: onChanged),
    );
  }
}

class BusyOverlay extends StatelessWidget {
  const BusyOverlay({
    super.key,
    required this.message,
    this.title,
    this.progress,
    this.received,
    this.total,
    this.startedAt,
    this.onCancel,
  });

  final String message;

  /// 给了标题就显示在顶部，此时正文不再重复 [message]（下载这类任务两者内容重合）。
  final String? title;
  final double? progress;

  /// 下载类任务才有：已接收/总字节与开始时间，用于百分比、容量和剩余时间。
  final int? received;
  final int? total;
  final DateTime? startedAt;

  /// 可中断的任务才传，底部会多出一个“取消”按钮。
  final VoidCallback? onCancel;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final detail = _secondaryText(context);
    final eta = _remaining(received, total, startedAt);
    return Positioned.fill(
      child: ColoredBox(
        color: Colors.black.withValues(alpha: 0.25),
        child: Center(
          child: Container(
            width: 340,
            padding: const EdgeInsets.all(24),
            decoration: BoxDecoration(
              color: context.cardColor,
              borderRadius: BorderRadius.circular(16),
              boxShadow: [BoxShadow(color: Colors.black.withValues(alpha: 0.2), blurRadius: 24)],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (title != null) ...[
                  Text(title!, textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, fontWeight: FontWeight.w600)),
                  const SizedBox(height: 14),
                ],
                if (progress != null) ...[
                  LinearProgressIndicator(value: progress, minHeight: 6, borderRadius: BorderRadius.circular(3)),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      Text(
                        '${(progress! * 100).clamp(0, 100).round()}%',
                        style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                      ),
                      const Spacer(),
                      if (received != null && total != null && total! > 0)
                        Text('${_bytes(received!)} / ${_bytes(total!)}', style: detail),
                    ],
                  ),
                  if (eta != null) ...[
                    const SizedBox(height: 4),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Text(t.format('estimated_time_left', [eta]), style: detail),
                    ),
                  ],
                ] else
                  // 这层 Column 是 stretch：直接放圆形指示器会被拉成整行宽度，
                  // 画出来就是一条被压扁的弧。固定成正方形再居中。
                  const Center(
                    child: SizedBox.square(
                      dimension: 30,
                      child: CircularProgressIndicator(strokeWidth: 3),
                    ),
                  ),
                if (title == null) ...[
                  const SizedBox(height: 14),
                  Text(message, textAlign: TextAlign.center, style: const TextStyle(fontSize: 13)),
                ],
                if (onCancel != null) ...[
                  const SizedBox(height: 16),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(onPressed: onCancel, child: Text(t('cancel'))),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  static TextStyle _secondaryText(BuildContext context) => TextStyle(fontSize: 12, color: context.secondaryText);

  static String _bytes(int bytes) {
    const gb = 1024 * 1024 * 1024;
    const mb = 1024 * 1024;
    if (bytes >= gb) return '${(bytes / gb).toStringAsFixed(2)} GB';
    if (bytes >= mb) return '${(bytes / mb).toStringAsFixed(0)} MB';
    return '${(bytes / 1024).toStringAsFixed(0)} KB';
  }

  /// 用平均速度估算剩余时间：小于 0.8 秒的采样速度波动太大，宁可不显示。
  static String? _remaining(int? received, int? total, DateTime? startedAt) {
    if (received == null || total == null || startedAt == null) return null;
    if (received <= 0 || total <= received) return null;
    final elapsed = DateTime.now().difference(startedAt).inMilliseconds;
    if (elapsed < 800) return null;
    final seconds = ((total - received) * elapsed / received / 1000).round();
    if (seconds <= 0) return null;
    final duration = Duration(seconds: seconds);
    final minutes = duration.inMinutes.remainder(60).toString().padLeft(2, '0');
    final rest = duration.inSeconds.remainder(60).toString().padLeft(2, '0');
    return duration.inHours > 0 ? '${duration.inHours}:$minutes:$rest' : '$minutes:$rest';
  }
}

class NoticeBanner extends StatelessWidget {
  const NoticeBanner({super.key, required this.title, required this.message, required this.onDismiss});

  final String title;
  final String message;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      padding: const EdgeInsets.fromLTRB(14, 12, 10, 12),
      decoration: BoxDecoration(
        color: const Color(0xFFFF3B30).withValues(alpha: 0.08),
        borderRadius: BorderRadius.circular(AppTheme.cardRadius),
        border: Border.all(color: const Color(0xFFFF3B30).withValues(alpha: 0.35)),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Icon(Icons.warning_amber_rounded, color: Color(0xFFFF3B30), size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
                const SizedBox(height: 2),
                SelectableText(message, style: TextStyle(fontSize: 12, color: context.secondaryText, height: 1.35)),
              ],
            ),
          ),
          IconButton(icon: const Icon(Icons.close, size: 18), onPressed: onDismiss),
        ],
      ),
    );
  }
}

class UsageBar extends StatelessWidget {
  const UsageBar({super.key, required this.image, required this.data, required this.other});

  final int image;
  final int data;
  final int other;

  @override
  Widget build(BuildContext context) {
    // 用 flex 按比例分配宽度；每段至少给 1 份，避免极小的段被完全压没。
    final total = math.max(image + data + other, 1);
    final parts = <(int, Color)>[
      (image, Theme.of(context).colorScheme.primary),
      (data, const Color(0xFF34C759)),
      (other, const Color(0xFF8E8E93)),
    ];
    return SizedBox(
      height: 12,
      child: Row(
        children: [
          for (final part in parts)
            if (part.$1 > 0)
              Expanded(
                flex: math.max((part.$1 / total * 1000).round(), 1),
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 1),
                  decoration: BoxDecoration(color: part.$2, borderRadius: BorderRadius.circular(3)),
                ),
              ),
        ],
      ),
    );
  }
}
