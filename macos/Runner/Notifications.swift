import Cocoa
import UserNotifications

/// 安装/下载完成后的横幅通知。点一下会把窗口叫回前台，并把 package 回传给 Dart。
extension HostBridge {
  /// 请求通知授权。结果故意不做处理：用户拒绝时后续的 add 会静默失败，
  /// 应用不需要为此改变行为，也不值得为它弹一个二次提示。
  func requestNotificationAuthorization() {
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
  }

  func showNotification(_ args: [String: Any]) {
    let content = UNMutableNotificationContent()
    content.title = args["title"] as? String ?? ""
    let subtitle = args["subtitle"] as? String ?? ""
    // 副标题留空时干脆不设，否则通知里会多出一条空白行。
    if !subtitle.isEmpty { content.subtitle = subtitle }
    content.body = args["body"] as? String ?? ""
    content.sound = .default
    // 把 package 塞进 userInfo 是点击回传的唯一通道：通知被点击时已经拿不到
    // 原始请求参数，只能靠随通知一起持久化的 userInfo 找回"是哪一次操作"。
    // threadIdentifier 让同一个包的多次通知归到一组，避免刷屏。
    if let package = args["package"] as? String {
      content.userInfo = ["package": package]
      content.threadIdentifier = package
    }
    let id = args["id"] as? String ?? UUID().uuidString
    // trigger 传 nil 表示立即投递；否则系统会按触发时间排队。
    UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
  }

  /// 按 id 撤掉已经展示出来的通知（例如对应的任务在界面里被取消了）。
  func removeNotifications(_ ids: [String]) {
    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ids)
  }

  // MARK: UNUserNotificationCenterDelegate

  func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                              withCompletionHandler completionHandler: @escaping () -> Void) {
    let package = response.notification.request.content.userInfo["package"] as? String
    if let package {
      sendEvent(["event": "notification.clicked", "package": package])
    }
    // 点击通知的语义就是"我要看这个任务"，所以回报事件之后把窗口叫回前台。
    showWindow()
    // completionHandler 必须调用，否则系统会认为这次通知处理卡住并减少后续投递。
    completionHandler()
  }
}
