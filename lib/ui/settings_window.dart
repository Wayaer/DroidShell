// 设置窗口：分组侧边栏（彩色图标块，仿系统设置）+ 右侧详情页。
//
// 没有安装镜像时整窗换成 SetupView（首次运行引导）；busy 期间在顶部盖一层 BusyOverlay。

import 'package:material_ui/material_ui.dart';

import 'package:droidshell/core/controller.dart';
import 'package:droidshell/core/settings.dart';
import 'package:droidshell/core/status.dart';
import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/ui/pages.dart';
import 'package:droidshell/ui/setup_view.dart';
import 'package:droidshell/ui/theme.dart';
import 'package:droidshell/ui/widgets.dart';

enum SettingsSection {
  system('system', Icons.memory_rounded, 'system', 'start_android_keep_it_ready_in_the_background'),
  performance('performance', Icons.speed_rounded, 'performance', 'how_much_of_your_computer_android_may_use'),
  apps('apps_2', Icons.grid_view_rounded, 'apps', 'your_android_apps_and_installing_apps'),
  privacy('privacy', Icons.shield_outlined, 'privacy', 'which_android_apps_may_use_the_camera'),
  files('files', Icons.folder_outlined, 'files', 'share_files_between_your_computer_and_android'),
  storage('storage', Icons.storage_rounded, 'storage', 'space_android_uses_and_automatic_clean_up'),
  advanced('advanced', Icons.tune_rounded, 'advanced', 'developer_mode_adb_the_android_image_logs_and'),
  about('about', Icons.info_outline_rounded, 'about', 'version_licences_and_acknowledgements');

  const SettingsSection(this.titleKey, this.icon, this.tintName, this.subtitleKey);

  final String titleKey;
  final IconData icon;
  final String tintName;
  final String subtitleKey;

  String get localizedTitle => tr(titleKey);

  String get localizedSubtitle => tr(subtitleKey);

  Color get tint => SectionTint.of(tintName);

  static const List<List<SettingsSection>> groups = [
    [SettingsSection.system, SettingsSection.performance],
    [SettingsSection.apps, SettingsSection.privacy, SettingsSection.files],
    [SettingsSection.storage, SettingsSection.advanced],
    [SettingsSection.about],
  ];
}

class SettingsWindow extends StatefulWidget {
  const SettingsWindow({super.key});

  @override
  State<SettingsWindow> createState() => _SettingsWindowState();
}

class _SettingsWindowState extends State<SettingsWindow> {
  final DroidShellController controller = DroidShellController.instance;
  final DroidShellSettings settings = DroidShellSettings.instance;
  SettingsSection _section = SettingsSection.system;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: Listenable.merge([controller, settings]),
      builder: (context, _) {
        final Widget content;
        // 还没有镜像时整个窗口就是首次运行引导，装好之后才出现侧边栏。
        if (controller.image == null) {
          // 首次运行引导页也要显示错误条：下载失败（如接口限流）时原来什么都不显示，
          // 用户只看到按钮"没反应"。
          content = Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_notice() != null) _notice()!,
              const Expanded(child: SetupView()),
            ],
          );
        } else {
          content = Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              _sidebar(),
              Container(width: 1, color: context.borderColor),
              Expanded(child: _detail()),
            ],
          );
        }
        return Scaffold(
          body: Stack(
            children: [
              Positioned.fill(child: content),
              if (controller.busy != null)
                BusyOverlay(
                  message: controller.busy!.message,
                  title: controller.busy!.title,
                  progress: controller.busy!.progress,
                  received: controller.busy!.received,
                  total: controller.busy!.total,
                  startedAt: controller.busy!.startedAt,
                  onCancel: controller.busy!.cancellable ? controller.cancelDownload : null,
                ),
            ],
          ),
        );
      },
    );
  }

  /// 详情页与首次运行引导共用的错误条，没有 notice 时不占位置。
  Widget? _notice() {
    final notice = controller.notice;
    if (notice == null) return null;
    return Padding(
      padding: const EdgeInsets.fromLTRB(AppTheme.pagePadding, AppTheme.pagePadding, AppTheme.pagePadding, 0),
      child: NoticeBanner(title: notice.title, message: notice.message, onDismiss: controller.dismissNotice),
    );
  }

  Widget _sidebar() {
    return Container(
      width: AppTheme.sidebarWidth,
      color: context.sidebarColor,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: DeviceCard(controller: controller, settings: settings),
          ),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
              children: [
                for (final group in SettingsSection.groups) ...[
                  const SizedBox(height: 8),
                  for (final section in group) _sidebarRow(section),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _sidebarRow(SettingsSection section) {
    final t = AppLocalizations.of(context);
    final selected = section == _section;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: () => setState(() => _section = section),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
            decoration: BoxDecoration(
              color: selected ? Theme.of(context).colorScheme.primary.withValues(alpha: 0.14) : Colors.transparent,
              borderRadius: BorderRadius.circular(8),
            ),
            child: Row(
              children: [
                SettingsTile(icon: section.icon, tint: section.tint),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    t(section.titleKey),
                    style: TextStyle(fontSize: 13, fontWeight: selected ? FontWeight.w600 : FontWeight.w400),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _detail() {
    final page = switch (_section) {
      SettingsSection.system => const SystemPage(),
      SettingsSection.performance => const PerformancePage(),
      SettingsSection.apps => const AppsPage(),
      SettingsSection.privacy => const PrivacyPage(),
      SettingsSection.files => const FilesPage(),
      SettingsSection.storage => const StoragePage(),
      SettingsSection.advanced => const AdvancedPage(),
      SettingsSection.about => const AboutPage(),
    };
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_notice() != null) _notice()!,
        Expanded(child: page),
      ],
    );
  }
}

class DeviceCard extends StatelessWidget {
  const DeviceCard({super.key, required this.controller, required this.settings});

  final DroidShellController controller;
  final DroidShellSettings settings;

  String get _title => 'Android';

  String get _status {
    if (controller.state == DroidShellState.running) {
      return trf('running', [settings.performanceMode.title]);
    }
    return controller.state.title;
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Stack(
          clipBehavior: Clip.none,
          children: [
            AndroidBadge(state: controller.state),
            Positioned(
              right: -1,
              bottom: -1,
              child: StatusDot(state: controller.state),
            ),
          ],
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(_title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              Text(_status, style: TextStyle(fontSize: 11, color: context.secondaryText)),
            ],
          ),
        ),
        if (controller.state == DroidShellState.off || controller.state == DroidShellState.failed)
          IconButton(
            tooltip: tr('start_android'),
            icon: const Icon(Icons.power_settings_new_rounded, size: 18),
            onPressed: controller.start,
          )
        else if (controller.state == DroidShellState.running || controller.state == DroidShellState.starting)
          IconButton(
            tooltip: tr('turn_off_android'),
            icon: const Icon(Icons.stop_circle_outlined, size: 18),
            onPressed: controller.stop,
          ),
      ],
    );
  }
}
