// 设置窗口的视觉规范，仿 macOS 系统设置：可搜索的分组侧边栏、详情页里的分组表单卡、
// 12pt 卡片圆角与 24pt 页面内边距。
//
// 所有颜色都从这里的扩展取，深色/浅色只在这一处区分。

import 'dart:io';

import 'package:material_ui/material_ui.dart';

class AppTheme {
  // 绿色主色沿用 Android 的品牌色，开关选中态也用它。
  static const Color accent = Color(0xFF34C759);
  static const double sidebarWidth = 220;

  /// Android 页把窗口收成手机形状时：侧栏只剩一列图标，画面四周留一点边。
  static const double railWidth = 56;
  static const double androidStageWidth = 348;
  static const double compactPadding = 8;
  static const double pagePadding = 24;
  static const double sectionGap = 18;
  static const double cardRadius = 12;

  /// 弹窗遮罩统一用这层很淡的黑色：标题栏是原生绘制的、压不暗，
  /// 遮罩越重，标题栏和内容之间的色差越明显。
  static Color get barrierColor => Colors.black.withValues(alpha: 0.06);

  static ThemeData build(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final scheme = ColorScheme.fromSeed(seedColor: accent, brightness: brightness);
    return ThemeData(
      useMaterial3: true,
      brightness: brightness,
      colorScheme: scheme,
      fontFamily: Platform.isMacOS ? '.AppleSystemUIFont' : 'Segoe UI',
      scaffoldBackgroundColor: dark ? const Color(0xFF1E1E1E) : const Color(0xFFF2F2F7),
      dividerColor: dark ? const Color(0xFF3A3A3C) : const Color(0xFFE3E3E8),
      splashFactory: NoSplash.splashFactory,
      // 弹窗底色与卡片保持一致；标题栏是原生绘制的、不会被遮罩压暗，
      // 弹窗遮罩因此只在 showDialog 里单独调淡（见 pages.dart）。
      dialogTheme: DialogThemeData(
        backgroundColor: dark ? const Color(0xFF2C2C2E) : Colors.white,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(cardRadius)),
      ),
      switchTheme: SwitchThemeData(
        thumbColor: WidgetStateProperty.resolveWith((states) {
          return states.contains(WidgetState.selected) ? Colors.white : null;
        }),
        trackColor: WidgetStateProperty.resolveWith((states) {
          return states.contains(WidgetState.selected) ? accent : null;
        }),
      ),
    );
  }
}

extension AppColors on BuildContext {
  bool get isDark => Theme.of(this).brightness == Brightness.dark;

  // 侧边栏与右侧详情页用完全相同的底色，避免中间出现一条深浅分界；
  // 层次感由选中项的高亮和分隔线提供。
  Color get sidebarColor => isDark ? const Color(0xFF1E1E1E) : const Color(0xFFF2F2F7);
  Color get cardColor => isDark ? const Color(0xFF2C2C2E) : Colors.white;
  Color get borderColor => isDark ? const Color(0xFF3A3A3C) : const Color(0xFFE3E3E8);
  Color get separatorColor => isDark ? const Color(0xFF3A3A3C) : const Color(0xFFEDEDF0);
  Color get secondaryText => isDark ? const Color(0xFF98989F) : const Color(0xFF6E6E73);
}

class SectionTint {
  /// 每个侧边栏分组一种颜色（与 macOS 系统设置的图标块配色一致）。
  static Color of(String name) {
    switch (name) {
      case 'android':
        return const Color(0xFF3DDC84);
      case 'system':
        return const Color(0xFF34B34A);
      case 'performance':
        return const Color(0xFFFF9500);
      case 'apps':
        return const Color(0xFF007AFF);
      case 'privacy':
        return const Color(0xFF5856D6);
      case 'files':
        return const Color(0xFF32ADE6);
      case 'storage':
        return const Color(0xFF8E8E93);
      case 'advanced':
        return const Color(0xFFAF52DE);
      default:
        return const Color(0xFF8E8E93);
    }
  }
}
