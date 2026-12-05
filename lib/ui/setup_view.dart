// 首次运行：获取 Android 镜像（下载或选择本地文件）。

import 'package:material_ui/material_ui.dart';

import 'package:droidshell/core/host/config.dart';
import 'package:droidshell/core/controller.dart';
import 'package:droidshell/core/status.dart';
import 'package:droidshell/host/host_bridge.dart';
import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/ui/theme.dart';
import 'package:droidshell/ui/widgets.dart';

class SetupView extends StatefulWidget {
  const SetupView({super.key});

  @override
  State<SetupView> createState() => _SetupViewState();
}

class _SetupViewState extends State<SetupView> {
  /// 下载哪个 Android 版本；架构由 AppConfig.hostImageArch 按本机自动决定。
  String _version = AppConfig.preferredImageVersion;

  Future<void> _pickImage() async {
    final paths = await HostBridge.instance.openFiles(
      extensions: const ['zip'],
      allowDirectories: true,
      multiple: false,
    );
    if (paths.isNotEmpty) {
      await DroidShellController.instance.installImage(paths.first);
    }
  }

  Future<void> _download() async {
    await DroidShellController.instance.downloadImage(version: _version);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(40),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const AndroidBadge(state: DroidShellState.off, size: 96),
            const SizedBox(height: 22),
            Text(
              t.format('set_up', [AppConfig.displayName]),
              style: const TextStyle(fontSize: 26, fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: 520,
              child: Text(
                t('android_apps_on_your_computer_droidshell_runs'),
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 15, color: context.secondaryText, height: 1.4),
              ),
            ),
            const SizedBox(height: 22),
            SizedBox(
              width: 520,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  _Bullet(
                      icon: Icons.download_rounded,
                      text: t('downloads_android_15_aosp_no_google')),
                  const SizedBox(height: 10),
                  _Bullet(
                      icon: Icons.bolt_rounded,
                      text: t('android_runs_in_a_lightweight_virtual_machine')),
                  const SizedBox(height: 10),
                  _Bullet(
                      icon: Icons.lock_outline_rounded,
                      text: t('everything_stays_on_this_computer_android_only')),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(t('android_version'),
                    style: TextStyle(fontSize: 13, color: context.secondaryText)),
                const SizedBox(width: 8),
                SettingMenuButton<String>(
                  valueLabel: 'Android $_version',
                  items: [
                    for (final v in AppConfig.imageVersions)
                      PopupMenuItem(value: v, child: Text('Android $v')),
                  ],
                  onSelected: (v) => setState(() => _version = v),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                OutlinedButton(onPressed: _pickImage, child: Text(t('use_an_image_file'))),
                const SizedBox(width: 12),
                FilledButton(onPressed: _download, child: Text(t('download_android'))),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

class _Bullet extends StatelessWidget {
  const _Bullet({required this.icon, required this.text});

  final IconData icon;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 20, color: Theme.of(context).colorScheme.primary),
        const SizedBox(width: 10),
        Expanded(child: Text(text, style: const TextStyle(fontSize: 13, height: 1.35))),
      ],
    );
  }
}
