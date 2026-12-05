import Cocoa
import ServiceManagement

/// "登录时启动"直接交给系统的 SMAppService（macOS 13 起可用），
/// 不再自己往 LaunchAgents 里写 plist：注册状态由系统托管，卸载 app 时也会一并清掉。
extension HostBridge {
  var autostartEnabled: Bool {
    if #available(macOS 13.0, *) {
      return SMAppService.mainApp.status == .enabled
    }
    // 老系统没有对应 API，只能报告"未启用"，避免给 Dart 一个无法兑现的开关。
    return false
  }

  func setAutostart(_ value: Bool) throws {
    // 版本检查必须在调用 API 之前完成，否则会因符号缺失直接崩溃；
    // 抛出带 code 的 HostError，让 Dart 能把原因展示到设置页。
    guard #available(macOS 13.0, *) else {
      throw HostError(
        code: "autostart",
        message: "Starting at login requires macOS 13 or later.")
    }
    do {
      if value { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
    } catch {
      throw HostError(code: "autostart", message: error.localizedDescription)
    }
  }
}
