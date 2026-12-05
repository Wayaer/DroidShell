// 设置页：系统、性能、应用、隐私、文件、存储、高级与关于，布局对齐 macOS 版本。
//
// 页面只做展示与交互，状态与副作用全部交给 DroidShellController /
// DroidShellSettings；所有文案都走 l10n 的符号 key。

import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'package:droidshell/core/app/app_catalog.dart';
import 'package:droidshell/core/host/config.dart';
import 'package:droidshell/core/controller.dart';
import 'package:droidshell/core/device/package_installer.dart';
import 'package:droidshell/core/host/paths.dart';
import 'package:droidshell/core/device/performance.dart';
import 'package:droidshell/core/device/permissions.dart';
import 'package:droidshell/core/settings.dart';
import 'package:droidshell/core/status.dart';
import 'package:droidshell/core/device/storage_janitor.dart';
import 'package:droidshell/core/vm/vm_profile.dart';
import 'package:droidshell/host/host_bridge.dart';
import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/ui/theme.dart';
import 'package:droidshell/ui/widgets.dart';

// MARK: - 系统

class SystemPage extends StatelessWidget {
  const SystemPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = DroidShellController.instance;
    final settings = controller.settings;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, settings]),
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(AppTheme.pagePadding),
        children: [
          SettingsSectionCard(children: [_status(context, controller)]),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(children: [
            ToggleRow(
              title: t('always_ready'),
              subtitle: t.format(
                  'start_with_your_computer_and_keep_android',
                  [AppConfig.displayName]),
              value: settings.alwaysReady,
              onChanged: (value) async {
                settings.alwaysReady = value;
                await HostBridge.instance.setAutostart(settings.startAtLogin);
              },
            ),
          ]),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(
            title: t('resources'),
            children: [
              for (final mode in ResourcesMode.values)
                _RadioRow(
                  title: mode.title,
                  detail: mode.detail,
                  selected: settings.resources == mode,
                  onTap: () => settings.update(() => settings.resources = mode),
                ),
              if (settings.resources == ResourcesMode.asNeeded)
                _stepper(
                  context,
                  t.format('turn_off_after_minutes_without_open_apps', [settings.idleMinutes]),
                  onMinus: () => settings.update(() => settings.idleMinutes = math.max(1, settings.idleMinutes - 1)),
                  onPlus: () => settings.update(() => settings.idleMinutes = math.min(60, settings.idleMinutes + 1)),
                ),
              ToggleRow(
                title: t.format('start_when_you_log_in', [AppConfig.displayName]),
                value: settings.startAtLogin,
                onChanged: (value) async {
                  settings.update(() => settings.startAtLogin = value);
                  await HostBridge.instance.setAutostart(value);
                },
              ),
            ],
          ),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(title: t('language'), children: [
            _RadioRow(
              title: t('follow_system'),
              detail: t('use_the_language_of_your_computer'),
              selected: settings.language == 'system',
              onTap: () => settings.update(() => settings.language = 'system'),
            ),
            _RadioRow(
              title: 'English',
              detail: t('english_interface'),
              selected: settings.language == 'en',
              onTap: () => settings.update(() => settings.language = 'en'),
            ),
            _RadioRow(
              title: '简体中文',
              detail: t('simplified_chinese_interface'),
              selected: settings.language == 'zh',
              onTap: () => settings.update(() => settings.language = 'zh'),
            ),
          ]),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(title: t('integration'), children: [
            ToggleRow(
              title: t('show_android_notifications'),
              value: settings.notifications,
              onChanged: (value) {
                settings.update(() => settings.notifications = value);
                if (value) HostBridge.instance.requestNotifications();
              },
            ),
            ToggleRow(
              title: t('let_android_apps_use_the_microphone'),
              value: settings.microphone,
              onChanged: (value) => settings.update(() => settings.microphone = value),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _status(BuildContext context, DroidShellController controller) {
    final t = AppLocalizations.of(context);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        AndroidBadge(state: controller.state, size: 36),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(t.format('android_is', [controller.state.title.toLowerCase()]),
                  style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
              if (controller.state == DroidShellState.failed)
                Text(t('stopped_with_an_error'), style: TextStyle(fontSize: 12, color: context.secondaryText)),
              if (controller.androidVersion != null)
                Text(controller.androidVersion!, style: TextStyle(fontSize: 11, color: context.secondaryText))
              else if (controller.image != null)
                Text(controller.image!.displayName, style: TextStyle(fontSize: 11, color: context.secondaryText)),
            ],
          ),
        ),
        switch (controller.state) {
          DroidShellState.off || DroidShellState.failed => FilledButton(
              onPressed: controller.start,
              child: Text(t('start')),
            ),
          DroidShellState.running => Row(mainAxisSize: MainAxisSize.min, children: [
              OutlinedButton(onPressed: controller.restart, child: Text(t('restart'))),
              const SizedBox(width: 8),
              OutlinedButton(onPressed: controller.stop, child: Text(t('turn_off'))),
            ]),
          DroidShellState.starting => Row(mainAxisSize: MainAxisSize.min, children: [
              const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
              const SizedBox(width: 10),
              OutlinedButton(onPressed: controller.stop, child: Text(t('turn_off'))),
            ]),
          DroidShellState.stopping => const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          DroidShellState.notInstalled => const SizedBox.shrink(),
        },
      ],
    );
  }

  Widget _stepper(BuildContext context, String label, {required VoidCallback onMinus, required VoidCallback onPlus}) {
    return SettingRow(
      title: label,
      trailing: Row(mainAxisSize: MainAxisSize.min, children: [
        IconButton(icon: const Icon(Icons.remove, size: 16), onPressed: onMinus),
        IconButton(icon: const Icon(Icons.add, size: 16), onPressed: onPlus),
      ]),
    );
  }
}

class _RadioRow extends StatelessWidget {
  const _RadioRow({required this.title, required this.detail, required this.selected, required this.onTap});

  final String title;
  final String detail;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: onTap,
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            selected ? Icons.check_circle : Icons.circle_outlined,
            size: 18,
            color: selected ? Theme.of(context).colorScheme.primary : context.secondaryText,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 13)),
                const SizedBox(height: 2),
                Text(detail, style: TextStyle(fontSize: 12, color: context.secondaryText, height: 1.3)),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// MARK: - 性能

class PerformancePage extends StatelessWidget {
  const PerformancePage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = DroidShellController.instance;
    final settings = controller.settings;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, settings]),
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(AppTheme.pagePadding),
        children: [
          SettingsSectionCard(
            title: t('mode'),
            footer: controller.performanceLevel != null
                ? t.format('right_now', [controller.performanceLevel!.title])
                : t('the_mode_applies_whenever_android_is_running'),
            children: [
              GridView.builder(
                shrinkWrap: true,
                physics: const NeverScrollableScrollPhysics(),
                gridDelegate: const SliverGridDelegateWithFixedCrossAxisCount(
                  crossAxisCount: 2,
                  crossAxisSpacing: 12,
                  mainAxisSpacing: 12,
                  mainAxisExtent: 150,
                ),
                itemCount: PerformanceMode.values.length,
                itemBuilder: (context, index) {
                  final mode = PerformanceMode.values[index];
                  return ModeCard(
                    mode: mode,
                    selected: settings.performanceMode == mode,
                    onTap: () {
                      settings.update(() => settings.performanceMode = mode);
                      controller.performanceModeChanged();
                    },
                  );
                },
              ),
            ],
          ),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(
            title: t('limits'),
            footer: t('these_are_the_most_android_can_use_changes'),
            children: [
              SettingRow(
                title: t('processor_cores_for_android'),
                trailing: SettingMenuButton<int>(
                  valueLabel: '${settings.cpuCount}',
                  items: [
                    for (final count in settings.cpuChoices)
                      PopupMenuItem(height: 32, value: count, child: Text('$count')),
                  ],
                  onSelected: (value) => settings.update(() => settings.cpuCount = value),
                ),
              ),
              SettingRow(
                title: t('memory_for_android'),
                trailing: SettingMenuButton<int>(
                  valueLabel: t.format('gb', [settings.memoryMB ~/ 1024]),
                  items: [
                    for (final memory in settings.memoryChoices)
                      PopupMenuItem(
                        height: 32,
                        value: memory,
                        child: Text(t.format('gb', [memory ~/ 1024])),
                      ),
                  ],
                  onSelected: (value) => settings.update(() => settings.memoryMB = value),
                ),
              ),
            ],
          ),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(
            title: t('game_controllers'),
            footer:
                t('pair_a_controller_in_your_system_settings_it'),
            children: [
              ToggleRow(
                title: t('use_game_controllers_in_android_games'),
                value: settings.controllers,
                onChanged: (value) => settings.update(() => settings.controllers = value),
              ),
              SettingRow(title: t('connected_controllers'), trailing: Text(t('none'))),
            ],
          ),
        ],
      ),
    );
  }
}

class ModeCard extends StatelessWidget {
  const ModeCard({super.key, required this.mode, required this.selected, required this.onTap});

  final PerformanceMode mode;
  final bool selected;
  final VoidCallback onTap;

  IconData get _icon {
    switch (mode) {
      case PerformanceMode.powerSaver:
        return Icons.eco_rounded;
      case PerformanceMode.smart:
        return Icons.auto_awesome_rounded;
      case PerformanceMode.standard:
        return Icons.memory_rounded;
      case PerformanceMode.performance:
        return Icons.speed_rounded;
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = Theme.of(context).colorScheme.primary;
    return InkWell(
      borderRadius: BorderRadius.circular(AppTheme.cardRadius),
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: context.cardColor,
          borderRadius: BorderRadius.circular(AppTheme.cardRadius),
          border: Border.all(color: selected ? accent : context.borderColor, width: selected ? 2 : 1),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 34,
                  height: 34,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: selected ? accent : accent.withValues(alpha: 0.12),
                  ),
                  child: Icon(_icon, size: 19, color: selected ? Colors.white : accent),
                ),
                const Spacer(),
                if (selected) Icon(Icons.check_circle, color: accent, size: 18),
              ],
            ),
            const SizedBox(height: 8),
            Text(mode.title, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
            const SizedBox(height: 3),
            Expanded(
              child: Text(mode.summary, style: TextStyle(fontSize: 11, color: context.secondaryText, height: 1.25)),
            ),
          ],
        ),
      ),
    );
  }
}

// MARK: - 应用

class AppsPage extends StatelessWidget {
  const AppsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = DroidShellController.instance;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final apps = controller.apps;
        return Column(
          children: [
            Expanded(
              child: apps.isEmpty
                  ? _Placeholder(
                      icon: Icons.grid_view_rounded,
                      title: t('no_android_apps_yet'),
                      message: controller.state == DroidShellState.running
                          ? t('install_an_apk_to_add_apps')
                          : t('start_android_to_see_its_apps_or_install'),
                      action: FilledButton(onPressed: () => _install(context), child: Text(t('install_apk'))),
                    )
                  : ListView.separated(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      itemCount: apps.length,
                      separatorBuilder: (context, index) => Divider(height: 1, color: context.separatorColor),
                      itemBuilder: (context, index) => _appRow(context, controller, apps[index]),
                    ),
            ),
            Container(height: 1, color: context.borderColor),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Row(
                children: [
                  Text(t.format('apps', [apps.length]), style: TextStyle(fontSize: 12, color: context.secondaryText)),
                  const Spacer(),
                  FilledButton.icon(
                    onPressed: () => _install(context),
                    icon: const Icon(Icons.add, size: 16),
                    label: Text(t('install_apk')),
                  ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _appRow(BuildContext context, DroidShellController controller, dynamic app) {
    final t = AppLocalizations.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
      child: Row(
        children: [
          _AppIcon(package: app.package as String),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(app.label as String, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
                Text(
                  (app.versionName as String).isEmpty ? app.package as String : '${app.package} · ${app.versionName}',
                  style: TextStyle(fontSize: 11, color: context.secondaryText),
                ),
              ],
            ),
          ),
          if (!(app.isSystem as bool))
            IconButton(
              tooltip: t('uninstall'),
              icon: const Icon(Icons.delete_outline, size: 18),
              onPressed: () => controller.uninstall(app),
            ),
          OutlinedButton(onPressed: () => controller.open(app), child: Text(t('open'))),
        ],
      ),
    );
  }

  Future<void> _install(BuildContext context) async {
    final paths = await HostBridge.instance.openFiles(extensions: PackageInstaller.fileExtensions);
    if (paths.isNotEmpty) {
      await DroidShellController.instance.install(paths.map(File.new).toList());
    }
  }
}

class _AppIcon extends StatelessWidget {
  const _AppIcon({required this.package});

  final String package;

  @override
  Widget build(BuildContext context) {
    final file = DroidShellPaths.icon(package);
    return ClipRRect(
      borderRadius: BorderRadius.circular(8),
      child: file.existsSync()
          ? Image.file(file, width: 36, height: 36, fit: BoxFit.cover)
          : Container(
              width: 36,
              height: 36,
              color: context.borderColor,
              child: Icon(Icons.apps, size: 20, color: context.secondaryText),
            ),
    );
  }
}

// MARK: - 隐私

class PrivacyPage extends StatefulWidget {
  const PrivacyPage({super.key});

  @override
  State<PrivacyPage> createState() => _PrivacyPageState();
}

class _PrivacyPageState extends State<PrivacyPage> {
  PrivacyCategory? _selected;

  @override
  Widget build(BuildContext context) {
    final controller = DroidShellController.instance;
    final privacy = PrivacyCenter.instance;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, privacy, controller.settings]),
      builder: (context, _) {
        if (controller.state != DroidShellState.running) {
          // 权限状态要靠 dumpsys 读取，Android 没运行时只能显示占位提示。
          return _Placeholder(
            icon: Icons.shield_outlined,
            title: t('android_is_off'),
            message: t('start_android_to_see_which_apps_can_use'),
            action: FilledButton(onPressed: controller.start, child: Text(t('start_android'))),
          );
        }
        final selected = _selected;
        if (selected == null) return _categoryList(context, controller, privacy);
        return _categoryDetail(context, controller, privacy, selected);
      },
    );
  }

  Widget _categoryList(BuildContext context, DroidShellController controller, PrivacyCenter privacy) {
    final t = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.all(AppTheme.pagePadding),
      children: [
        SettingsSectionCard(
          footer: t('apps_ask_for_access_when_they_need_it'),
          children: [
            for (final category in PrivacyCategory.values)
              InkWell(
                onTap: () {
                  setState(() => _selected = category);
                  if (controller.adb != null) privacy.refresh(controller.apps, controller.adb!);
                },
                child: Row(
                  children: [
                    _PrivacySymbol(category: category),
                    const SizedBox(width: 10),
                    Expanded(child: Text(category.title, style: const TextStyle(fontSize: 13))),
                    if (privacy.appsIn(category, controller.apps).isNotEmpty)
                      Text('${privacy.appsIn(category, controller.apps).length}',
                          style: TextStyle(fontSize: 12, color: context.secondaryText)),
                    const SizedBox(width: 6),
                    Icon(Icons.chevron_right, size: 18, color: context.secondaryText),
                  ],
                ),
              ),
          ],
        ),
      ],
    );
  }

  Widget _categoryDetail(
      BuildContext context, DroidShellController controller, PrivacyCenter privacy, PrivacyCategory category) {
    final apps = privacy.appsIn(category, controller.apps);
    final settings = controller.settings;
    final t = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.all(AppTheme.pagePadding),
      children: [
        Row(
          children: [
            IconButton(icon: const Icon(Icons.arrow_back, size: 18), onPressed: () => setState(() => _selected = null)),
            Text(category.title, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600)),
          ],
        ),
        const SizedBox(height: 8),
        if (category == PrivacyCategory.microphone)
          SettingsSectionCard(
            footer: t('android_has_no_microphone_when_this_is_off'),
            children: [
              ToggleRow(
                title: t('let_android_use_this_computer_s_microphone'),
                value: settings.microphone,
                onChanged: (value) => settings.update(() => settings.microphone = value),
              ),
            ],
          ),
        const SizedBox(height: AppTheme.sectionGap),
        SettingsSectionCard(
          title: t.format('apps_that_asked_to', [category.detail]),
          children: [
            if (privacy.loading)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(children: [
                  const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  const SizedBox(width: 10),
                  Text(t('checking_apps')),
                ]),
              )
            else if (apps.isEmpty)
              Text(t.format('no_apps_have_asked_to', [category.detail]),
                  style: TextStyle(fontSize: 12, color: context.secondaryText))
            else
              for (final app in apps) _privacyRow(context, privacy, controller, app, category),
          ],
        ),
      ],
    );
  }

  Widget _privacyRow(BuildContext context, PrivacyCenter privacy, DroidShellController controller, app, PrivacyCategory category) {
    final access = privacy.accessOf(app, category);
    final changing = privacy.isChanging(app, category);
    return Row(
      children: [
        _AppIcon(package: app.package),
        const SizedBox(width: 10),
        Expanded(child: Text(app.label, style: const TextStyle(fontSize: 13))),
        if (changing)
          const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
        else if (access?.locked == true)
          Icon(Icons.lock, size: 14, color: context.secondaryText),
        const SizedBox(width: 8),
        Switch(
          value: access?.allowed ?? false,
          onChanged: access == null || access.locked || controller.adb == null
              ? null
              : (value) => privacy.set(value, app, category, controller.adb!),
        ),
      ],
    );
  }
}

class _PrivacySymbol extends StatelessWidget {
  const _PrivacySymbol({required this.category});

  final PrivacyCategory category;

  IconData get _icon {
    switch (category) {
      case PrivacyCategory.camera:
        return Icons.photo_camera_rounded;
      case PrivacyCategory.microphone:
        return Icons.mic_rounded;
      case PrivacyCategory.location:
        return Icons.location_on_rounded;
      case PrivacyCategory.contacts:
        return Icons.person_rounded;
      case PrivacyCategory.calendars:
        return Icons.calendar_month_rounded;
      case PrivacyCategory.photos:
        return Icons.photo_rounded;
      case PrivacyCategory.music:
        return Icons.music_note_rounded;
      case PrivacyCategory.files:
        return Icons.folder_rounded;
      case PrivacyCategory.notifications:
        return Icons.notifications_rounded;
      case PrivacyCategory.phone:
        return Icons.phone_rounded;
      case PrivacyCategory.callLogs:
        return Icons.list_alt_rounded;
      case PrivacyCategory.messages:
        return Icons.message_rounded;
      case PrivacyCategory.nearby:
        return Icons.sensors_rounded;
      case PrivacyCategory.bodySensors:
        return Icons.favorite_rounded;
      case PrivacyCategory.activity:
        return Icons.directions_walk_rounded;
    }
  }

  Color get _color {
    switch (category) {
      case PrivacyCategory.camera:
      case PrivacyCategory.photos:
        return const Color(0xFF8E8E93);
      case PrivacyCategory.microphone:
      case PrivacyCategory.music:
      case PrivacyCategory.bodySensors:
        return const Color(0xFFFF3B30);
      case PrivacyCategory.location:
      case PrivacyCategory.files:
      case PrivacyCategory.nearby:
        return const Color(0xFF007AFF);
      case PrivacyCategory.contacts:
      case PrivacyCategory.calendars:
        return const Color(0xFFFF9500);
      case PrivacyCategory.notifications:
        return const Color(0xFFFF2D55);
      case PrivacyCategory.phone:
      case PrivacyCategory.callLogs:
      case PrivacyCategory.messages:
      case PrivacyCategory.activity:
        return const Color(0xFF34C759);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 22,
      height: 22,
      decoration: BoxDecoration(color: _color, borderRadius: BorderRadius.circular(5)),
      child: Icon(_icon, size: 13, color: Colors.white),
    );
  }
}

// MARK: - 文件

class FilesPage extends StatelessWidget {
  const FilesPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = DroidShellController.instance;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(AppTheme.pagePadding),
        children: [
          SettingsSectionCard(children: [
            CustomPaint(
              painter: _DashedBorderPainter(context.borderColor, Theme.of(context).colorScheme.primary),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    Icon(Icons.file_download_outlined, size: 36, color: Theme.of(context).colorScheme.primary),
                    const SizedBox(height: 12),
                    Text(t('send_files_to_android'), style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600)),
                    const SizedBox(height: 4),
                    Text(
                      t('they_re_copied_into_android_s_download_folder'),
                      textAlign: TextAlign.center,
                      style: TextStyle(fontSize: 12, color: context.secondaryText),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton(onPressed: () => _choose(context), child: Text(t('choose_files'))),
                  ],
                ),
              ),
            ),
          ]),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(
            footer: t('to_move_files_the_other_way_share_them'),
            children: [
              SettingRow(
                title: t('open_android_s_files_app'),
                trailing: Icon(Icons.open_in_new, size: 16, color: context.secondaryText),
                onTap: () {
                  final adb = controller.adb;
                  if (adb != null) AppCatalog.open('com.android.documentsui', adb: adb);
                },
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _choose(BuildContext context) async {
    final paths = await HostBridge.instance.openFiles(multiple: true);
    if (paths.isNotEmpty) {
      await DroidShellController.instance.sendFiles(paths.map(File.new).toList());
    }
  }
}

class _DashedBorderPainter extends CustomPainter {
  _DashedBorderPainter(this.border, this.accent);

  final Color border;
  final Color accent;

  /// 沿圆角矩形路径按 6px 实线 + 5px 空隙切段，画出虚线边框。
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = accent.withValues(alpha: 0.6)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2;
    final rrect = RRect.fromRectAndRadius(Offset.zero & size, const Radius.circular(12));
    final path = Path()..addRRect(rrect);
    const dash = 6.0;
    const gap = 5.0;
    for (final metric in path.computeMetrics()) {
      var distance = 0.0;
      while (distance < metric.length) {
        canvas.drawPath(metric.extractPath(distance, math.min(distance + dash, metric.length)), paint);
        distance += dash + gap;
      }
    }
  }

  @override
  bool shouldRepaint(covariant _DashedBorderPainter oldDelegate) => false;
}

// MARK: - 存储

class StoragePage extends StatefulWidget {
  const StoragePage({super.key});

  @override
  State<StoragePage> createState() => _StoragePageState();
}

class _StoragePageState extends State<StoragePage> {
  @override
  void initState() {
    super.initState();
    // 进入页面时重算占用，避免显示上次留下的旧数字。
    StorageJanitor.instance.refreshUsage();
  }

  @override
  Widget build(BuildContext context) {
    final controller = DroidShellController.instance;
    final janitor = StorageJanitor.instance;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, janitor]),
      builder: (context, _) {
        final usage = janitor.usage;
        return ListView(
          padding: const EdgeInsets.all(AppTheme.pagePadding),
          children: [
            SettingsSectionCard(
              title: t.format('space_used', [StorageJanitor.formatBytes(usage.total)]),
              children: [
                UsageBar(image: usage.image, data: usage.androidData, other: usage.other),
                _usageRow(context, t('android_image'), usage.image, Theme.of(context).colorScheme.primary),
                _usageRow(context, t('android_apps_and_data'), usage.androidData, const Color(0xFF34C759)),
                _usageRow(context, t('downloads_logs_and_other'), usage.other, const Color(0xFF8E8E93)),
              ],
            ),
            const SizedBox(height: AppTheme.sectionGap),
            SettingsSectionCard(
              title: t('clean_up'),
              footer: t('removes_finished_downloads_leftovers_from'),
              children: [
                ToggleRow(
                  title: t('clean_up_automatically'),
                  value: controller.settings.autoCleanup,
                  onChanged: (value) => controller.settings.update(() => controller.settings.autoCleanup = value),
                ),
                Row(
                  children: [
                    OutlinedButton(
                      onPressed: janitor.isWorking ? null : janitor.cleanNow,
                      child: Text(janitor.isWorking ? t('cleaning_up') : t('clean_up_now')),
                    ),
                    const SizedBox(width: 10),
                    if (janitor.isWorking)
                      const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    const Spacer(),
                    if (janitor.lastReport != null)
                      Text(janitor.lastReport!, style: TextStyle(fontSize: 12, color: context.secondaryText)),
                  ],
                ),
              ],
            ),
          ],
        );
      },
    );
  }

  Widget _usageRow(BuildContext context, String title, int bytes, Color color) {
    return SettingRow(
      title: title,
      trailing: Text(StorageJanitor.formatBytes(bytes),
          style: const TextStyle(fontSize: 12, fontFeatures: [FontFeature.tabularFigures()])),    );
  }
}

// MARK: - 高级

class AdvancedPage extends StatelessWidget {
  const AdvancedPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = DroidShellController.instance;
    final settings = controller.settings;
    final adbAddress = '127.0.0.1:${AppConfig.adbPort}';
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: Listenable.merge([controller, settings]),
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(AppTheme.pagePadding),
        children: [
          SettingsSectionCard(
            title: t('developer'),
            footer: t.format('run_adb_connect_in_a_terminal_adb_only', [adbAddress]),
            children: [
              ToggleRow(
                title: t('developer_mode'),
                value: settings.developerMode,
                onChanged: (value) => settings.update(() => settings.developerMode = value),
              ),
              if (settings.developerMode)
                SettingRow(
                  title: t('adb_address'),
                  trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                    SelectableText(adbAddress, style: const TextStyle(fontSize: 12, fontFamily: 'Menlo')),
                    const SizedBox(width: 6),
                    IconButton(
                      tooltip: t('copy'),
                      icon: const Icon(Icons.content_copy, size: 16),
                      onPressed: () => Clipboard.setData(ClipboardData(text: 'adb connect $adbAddress')),
                    ),
                  ]),
                ),
            ],
          ),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(
            title: t('android'),
            children: [
              SettingRow(
                  title: t('image'),
                  trailing: Text(controller.image?.displayName ?? t('none'), style: const TextStyle(fontSize: 12))),
              if (controller.androidVersion != null)
                SettingRow(
                    title: t('running_version'),
                    trailing: Text(controller.androidVersion!, style: const TextStyle(fontSize: 12))),
              Row(
                children: [
                  OutlinedButton(onPressed: () => controller.downloadImage(), child: Text(t('download_latest_android'))),
                  const SizedBox(width: 8),
                  OutlinedButton(onPressed: () => _useImage(context), child: Text(t('use_an_image_file'))),
                ],
              ),
              // 三个按钮加起来比卡片宽，窗口一窄就会溢出；用 Wrap 让它按需换行。
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton(
                    onPressed: () => HostBridge.instance.openPath(p.join(DroidShellPaths.vm.path, 'qemu.log')),
                    child: Text(t('show_log')),
                  ),
                  OutlinedButton(
                    onPressed: () => HostBridge.instance.openPath(p.join(DroidShellPaths.vm.path, 'console.log')),
                    child: Text(t('show_android_console')),
                  ),
                  OutlinedButton(
                    onPressed: () => HostBridge.instance.revealPath(DroidShellPaths.support.path),
                    child: Text(t('show_data_folder')),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(
            footer: t('removes_every_android_app_and_all_their_data'),
            children: [
              Row(
                children: [
                  OutlinedButton(
                    style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFFF3B30)),
                    onPressed: () => _confirmReset(context),
                    child: Text(t('reset_android')),
                  ),
                  if (controller.image != null) ...[
                    const SizedBox(width: 8),
                    OutlinedButton(
                      style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFFFF3B30)),
                      onPressed: () => _confirmDeleteImage(context),
                      child: Text(t('delete_image')),
                    ),
                  ],
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Future<void> _useImage(BuildContext context) async {
    // 允许选择目录：用户可能已经解开了 .utm 包，直接指向目录即可。
    final paths = await HostBridge.instance.openFiles(
      extensions: const ['zip', 'utm'],
      allowDirectories: true,
      multiple: false,
    );
    if (paths.isNotEmpty) {
      await DroidShellController.instance.installImage(paths.first);
    }
  }

  Future<void> _confirmReset(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final reset = await showDialog<bool>(
      context: context,
      // 标题栏是原生层绘制的，不会被 Flutter 遮罩压暗；遮罩统一用很淡的一层，
      // 避免弹窗时标题栏和内容区出现一条明显的色差。
      barrierColor: AppTheme.barrierColor,
      builder: (context) => AlertDialog(
        title: Text(t('reset_android_2')),
        content: Text(t('all_android_apps_and_their_data_will_be')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t('cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFFF3B30)),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t('reset')),
          ),
        ],
      ),
    );
    if (reset == true) await DroidShellController.instance.resetAndroid();
  }

  Future<void> _confirmDeleteImage(BuildContext context) async {
    final t = AppLocalizations.of(context);
    final delete = await showDialog<bool>(
      context: context,
      barrierColor: AppTheme.barrierColor,
      builder: (context) => AlertDialog(
        title: Text(t('delete_android_image')),
        content: Text(t('removes_the_installed_android_image_and')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t('cancel'))),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFFFF3B30)),
            onPressed: () => Navigator.pop(context, true),
            child: Text(t('delete')),
          ),
        ],
      ),
    );
    if (delete == true) await DroidShellController.instance.deleteImage();
  }
}

// MARK: - 关于

class AboutPage extends StatelessWidget {
  const AboutPage({super.key});

  @override
  Widget build(BuildContext context) {
    final controller = DroidShellController.instance;
    final t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) => ListView(
        padding: const EdgeInsets.all(AppTheme.pagePadding),
        children: [
          SettingsSectionCard(children: [
            Column(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(21),
                  child: Image.asset('assets/app_icon.png', width: 96, height: 96),
                ),
                const SizedBox(height: 10),
                Text(AppConfig.displayName, style: const TextStyle(fontSize: 20, fontWeight: FontWeight.w600)),
                Text(t.format('version', [AppConfig.version]), style: TextStyle(fontSize: 12, color: context.secondaryText)),
              ],
            ),
          ]),
          const SizedBox(height: AppTheme.sectionGap),
          SettingsSectionCard(children: [
            SettingRow(title: t('device_name'), trailing: Text(AppConfig.deviceName, style: const TextStyle(fontSize: 12))),
            SettingRow(
              title: t('android'),
              trailing: Text(
                controller.androidVersion ?? controller.image?.displayName ?? t('not_set_up'),
                style: const TextStyle(fontSize: 12),
              ),
            ),
            SettingRow(
                title: t('computer_app'),
                trailing: Text(t.format('version', [AppConfig.version]), style: const TextStyle(fontSize: 12))),
          ]),
        ],
      ),
    );
  }
}

// MARK: - Android 画面
//
// 这一页不渲染 Android：画面仍由 emulator 自己的窗口绘制，这里只留出一块与客人机
// 同比例的空位，把位置上报给原生层，由原生把 emulator 窗口无边框地贴在这个空位上。
// 页面不可见、Android 未运行或盖着忙碌遮罩时，让原生把那个窗口藏起来。

class AndroidScreenPage extends StatefulWidget {
  const AndroidScreenPage({super.key});

  @override
  State<AndroidScreenPage> createState() => _AndroidScreenPageState();
}

class _AndroidScreenPageState extends State<AndroidScreenPage> {
  final DroidShellController controller = DroidShellController.instance;
  final GlobalKey _stage = GlobalKey();

  @override
  void dispose() {
    // 离开这一页就恢复成没有画面的状态，否则 emulator 窗口会浮在别的页面上。
    controller.undockAndroid();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final running = controller.state == DroidShellState.running;
        final docked = running && controller.busy == null;
        // 用 LayoutBuilder 包一层：窗口被收成手机尺寸时约束会变，这里要跟着重测，
        // 否则贴合区域还停在旧窗口里的位置。
        return LayoutBuilder(
          builder: (context, _) {
            // 布局完成后再量：只有这时候 RenderBox 才有真实位置和尺寸。
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (!mounted) return;
              if (docked) {
                _reportRegion();
              } else {
                controller.undockAndroid();
              }
            });
            if (!running) {
              final t = AppLocalizations.of(context);
              return _Placeholder(
                icon: Icons.phone_iphone_rounded,
                title: t('android_is_off'),
                message: t('android_screen_inside_this_window'),
                action: FilledButton(onPressed: controller.start, child: Text(t('start_android'))),
              );
            }
            return Center(
              child: Padding(
                padding: const EdgeInsets.all(AppTheme.compactPadding),
                child: AspectRatio(
                  aspectRatio: VmProfile.displayWidth / VmProfile.displayHeight,
                  child: Container(
                    key: _stage,
                    decoration: BoxDecoration(
                      color: Colors.black,
                      borderRadius: BorderRadius.circular(AppTheme.cardRadius),
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  void _reportRegion() {
    final box = _stage.currentContext?.findRenderObject() as RenderBox?;
    if (box == null || !box.attached || !box.hasSize) {
      controller.undockAndroid();
      return;
    }
    // 相对主窗口内容区左上角的逻辑像素，原生层自己换算成屏幕坐标。
    final origin = box.localToGlobal(Offset.zero);
    controller.dockAndroid(
      x: origin.dx,
      y: origin.dy,
      width: box.size.width,
      height: box.size.height,
      scale: MediaQuery.of(context).devicePixelRatio,
    );
  }
}

// MARK: - 共用

class _Placeholder extends StatelessWidget {
  const _Placeholder({required this.icon, required this.title, required this.message, this.action});

  final IconData icon;
  final String title;
  final String message;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 44, color: context.secondaryText),
            const SizedBox(height: 12),
            Text(title, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
            const SizedBox(height: 6),
            Text(message, textAlign: TextAlign.center, style: TextStyle(fontSize: 12, color: context.secondaryText)),
            if (action != null) ...[const SizedBox(height: 14), action!],
          ],
        ),
      ),
    );
  }
}
