// 在电脑上打开 Android 应用（走 adb shell 的 am/monkey）。
//
// 与 DroidShellController 的分工：controller 负责状态与错误提示，
// 这里只关心“怎么把一个包启动起来”。

import 'package:droidshell/core/adb/adb_connection.dart';

class AppCatalog {
  static Future<void> open(String package, {String? activity, required AdbConnection adb}) async {
    // 优先用精确的组件名启动；失败（或没有组件名）时退回 monkey 的 LAUNCHER 查询，
    // 因为不少应用导出的入口 activity 与 bridge 记录的不一致。
    if (activity != null && activity.isNotEmpty) {
      final output = await adb.execString('am start -n $activity');
      if (!output.contains('Error')) return;
    }
    await adb.execString('monkey -p $package -c android.intent.category.LAUNCHER 1');
  }
}
