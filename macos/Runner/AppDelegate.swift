import Cocoa
import FlutterMacOS

@main
class AppDelegate: FlutterAppDelegate {
  /// 这是一个菜单栏应用：关闭设置窗口不能导致应用退出。
  ///
  /// AppKit 默认在最后一个窗口关闭时退出进程，但这里的窗口只是"设置页"，
  /// 虚拟机可能还在后台跑，所以必须返回 false，只把窗口隐藏起来。
  override func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    return false
  }

  /// 支持窗口状态的安全恢复（系统在重启后还原窗口位置等）。
  override func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool {
    return true
  }

  /// 本应用以 `LSUIElement` 启动（菜单栏应用，默认没有 Dock 图标），窗口不会随
  /// 激活自己回来：启动模拟器时 QEMU 抢走 active，本应用的窗口会被系统收起，
  /// 于是停在"进程还活着、菜单栏图标也在，但一个窗口都看不到"的状态。
  /// 这里在每次重新激活时兜一下：窗口不在屏幕上就摆回来，用户点图标就有窗口。
  override func applicationDidBecomeActive(_ notification: Notification) {
    super.applicationDidBecomeActive(notification)
    if let window = HostBridge.shared.window, !window.isVisible {
      HostBridge.shared.showWindow()
    }
  }

  /// 点 Dock 图标重新打开应用时，把模拟器窗口一起叫到最前面。
  ///
  /// 这一个应用对应两个窗口：设置页（Flutter）和 Android 画面（QEMU）。
  /// 只激活设置页会让用户以为虚拟机没在跑，所以运行中就把 QEMU 一起抬起来，
  /// 并且放在最后激活，让它落在最前面。
  override func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
    if !flag {
      HostBridge.shared.showWindow()
    }
    if HostBridge.shared.vmIsRunning {
      HostBridge.shared.raiseEmulator()
    }
    return true
  }

  /// Cmd-Q 会绕过 Dart 的托盘"退出"菜单，所以这里必须再兜一次：QEMU 不能比 app 活得久。
  ///
  /// 这是双保险——Dart 侧的退出流程本应自己停虚拟机，但用户直接按 Cmd-Q、
  /// 或 Dart 侧还没来得及处理时，只有这个系统级的终止回调一定会被调用。
  override func applicationWillTerminate(_ notification: Notification) {
    HostBridge.shared.terminateVMForQuit()
  }

  /// 处理 `los://` 链接和拖到应用图标上的文件。
  override func application(_ application: NSApplication, open urls: [URL]) {
    var files: [String] = []
    // 文件与自定义 scheme 走两种事件：文件交给 Dart 的"打开文件"流程，
    // 其余当成深链接只传原始 URI 字符串，由 Dart 自己解析。
    for url in urls {
      if url.isFileURL {
        files.append(url.path)
      } else {
        HostBridge.shared.sendEvent(["event": "links.uriOpened", "uri": url.absoluteString])
      }
    }
    if !files.isEmpty {
      HostBridge.shared.sendEvent(["event": "files.opened", "paths": files])
    }
  }
}
