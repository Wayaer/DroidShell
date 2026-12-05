// Android 启动完成之后要做的事。
//
//  1. 等 sys.boot_completed。
//  2. 首次启动：标记设备已设置、保持常亮，并把显示密度校正为默认（288 dpi）。
//  3. 安装 bridge app，由它上报已安装应用与通知。
//
// 这些命令全部“尽力而为”：单条失败不中断启动流程，只是少一点便利。

import 'dart:io';

import 'package:droidshell/l10n/l10n.dart';
import 'package:droidshell/core/adb/adb_connection.dart';
import 'package:droidshell/core/vm/vm_profile.dart';

class AndroidSetup {
  static Future<String> boot(AdbConnection adb, {File? bridge, void Function(String)? progress}) async {
    progress?.call(tr('waiting_for_android_to_finish_starting'));
    // adbd 可连不代表系统起完，必须轮询 sys.boot_completed（最多等 3 分钟）。
    final deadline = DateTime.now().add(const Duration(minutes: 3));
    while (DateTime.now().isBefore(deadline)) {
      try {
        final value = await adb.execString('getprop sys.boot_completed', timeout: const Duration(seconds: 5));
        if (value.trim() == '1') break;
      } catch (_) {}
      await Future<void>.delayed(const Duration(seconds: 2));
    }

    progress?.call(tr('preparing_android'));
    // 跳过开机向导，否则系统会停在“欢迎使用”界面等用户点。
    await _quiet(adb, 'settings put global device_provisioned 1');
    await _quiet(adb, 'settings put secure user_setup_complete 1');
    // 个别镜像仍会在检测到输入设备时隐藏软键盘，这里兜底强制显示。
    await _quiet(adb, 'settings put secure show_ime_with_hard_keyboard 1');
    // 分辨率与密度由 AVD 的 config.ini 决定；这里只兜底密度，避免镜像自带值跑偏。
    await _quiet(adb, 'wm density ${VmProfile.displayDensity}');
    await _quiet(adb, 'svc power stayon true');
    await _quiet(adb, 'input keyevent KEYCODE_WAKEUP');

    if (bridge != null && bridge.existsSync()) {
      try {
        progress?.call(tr('installing_the_bridge_app'));
        // cmd package install -S <size> 会从 stdin 按声明长度读字节，所以要边写边等结果。
        await adb.execWithFile('cmd package install -r -S ${await bridge.length()}', bridge);
      } catch (_) {}
    }

    String? version;
    try {
      version = await adb.execString('getprop ro.build.version.release');
      final sdk = await adb.execString('getprop ro.build.version.sdk');
      progress?.call(trf('android_sdk', [version.isEmpty ? '' : version, sdk]));
    } catch (_) {}
    return version ?? 'Android';
  }

  /// 执行一条可选命令：失败只吞掉异常，不影响后续步骤。
  static Future<void> _quiet(AdbConnection adb, String command) async {
    try {
      await adb.execString(command, timeout: const Duration(seconds: 10));
    } catch (_) {}
  }
}
