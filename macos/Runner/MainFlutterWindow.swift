import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  /// 由 xib 唤醒后接管窗口：挂上 Flutter 的 contentViewController、设定初始尺寸，
  /// 再把自己的窗口引用交给 HostBridge，后续的显示/隐藏、通知点击都通过它进行。
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.setContentSize(NSSize(width: 840, height: 600))
    // 设最小尺寸，避免用户把窗口拖到 Flutter 布局无法维持的尺寸。
    self.minSize = NSSize(width: 700, height: 480)
    self.title = "DroidShell"
    // 窗口圆角处会露出窗口自身的底色：不显式设置就是系统窗口色，会和 Flutter 的
    // 深/浅背景（#1E1E1E / #F2F2F7）在四角形成一圈色差。用动态色跟随外观切换。
    self.backgroundColor = NSColor(name: nil) { appearance in
      let dark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
      return dark
        ? NSColor(srgbRed: 0x1E / 255.0, green: 0x1E / 255.0, blue: 0x1E / 255.0, alpha: 1)
        : NSColor(srgbRed: 0xF2 / 255.0, green: 0xF2 / 255.0, blue: 0xF7 / 255.0, alpha: 1)
    }
    // 标题栏与内容融合：透明标题栏直接露出上面那个背景色，再去掉标题栏下方的
    // 分割线，红黄绿按钮和标题就像落在内容背景上，而不是独立的一条窗体栏。
    self.titlebarAppearsTransparent = true
    self.titlebarSeparatorStyle = .none

    RegisterGeneratedPlugins(registry: flutterViewController)
    HostBridge.shared.register(window: self)

    super.awakeFromNib()
  }
}

/// 应用平时以菜单栏附属（accessory）身份运行：隐藏设置窗口就撤掉 Dock 图标，
/// 重新显示时再装回去。
///
/// 切换 activationPolicy 而不是简单地 orderOut，是因为 Dock 图标的有无完全由
/// activation policy 决定：`.accessory` 下进程没有 Dock 图标、不参与 Cmd-Tab，
/// 但仍能显示窗口和菜单栏图标；`.regular` 才是一个"正常"的桌面应用。
/// 这样做的效果是：后台跑虚拟机时只留菜单栏图标，用户打开设置页时才出现 Dock 图标。
extension HostBridge {
  func showWindow() {
    // 先升到 regular 再显示窗口：反过来的话窗口会出现一瞬没有 Dock 图标/菜单栏的
    // 中间态，而且部分版本的 makeKeyAndOrderFront 在 accessory 下不保证抢到焦点。
    NSApp.setActivationPolicy(.regular)
    window?.makeKeyAndOrderFront(nil)
    NSApp.activate(ignoringOtherApps: true)
    // 主窗口回来时 Android 画面也要跟着回来，并压在它上面。
    pushDock(raise: true)
  }

  func hideWindow() {
    // 先收起窗口再降级 policy，避免窗口消失的瞬间系统还在按"活跃应用"处理它。
    window?.orderOut(nil)
    NSApp.setActivationPolicy(.accessory)
    // 贴合的画面挂在主窗口里，主窗口没了它也得一起收起来。
    pushDock()
  }

  /// 进入 Android 页时把窗口收成竖屏手机尺寸，离开时恢复进入前的 frame。
  ///
  /// 尺寸由 Dart 侧按画面比例与图标栏宽度算好（内容区逻辑像素）；这里换算成
  /// frame 尺寸，保持右上角不动并夹在屏幕可见范围内，窗口不会跑出屏幕。
  func compactWindow(_ args: [String: Any]) {
    guard let window = window else { return }
    guard args["enabled"] as? Bool ?? false else {
      if let frame = savedWindowFrame {
        window.setFrame(frame, display: true)
      }
      if let size = savedWindowMinSize { window.minSize = size }
      savedWindowFrame = nil
      savedWindowMinSize = nil
      return
    }
    // 只记第一次：重复进入时不能把手机尺寸当成"原来的尺寸"存下来。
    if savedWindowFrame == nil {
      savedWindowFrame = window.frame
      savedWindowMinSize = window.minSize
    }
    let width = (args["width"] as? NSNumber)?.doubleValue ?? 421
    let height = (args["height"] as? NSNumber)?.doubleValue ?? 751
    let frame = window.frameRect(forContentRect: NSRect(x: 0, y: 0, width: width, height: height))
    // 固定左上角：收窄时右边缘往左收，恢复时再从左边往右展开。
    // 固定右上角的话窗口会整体左移，看起来像换了一个窗口。
    var origin = NSPoint(x: window.frame.minX, y: window.frame.maxY - frame.height)
    if let visible = window.screen?.visibleFrame {
      origin.x = min(max(origin.x, visible.minX), visible.maxX - frame.width)
      origin.y = min(max(origin.y, visible.minY), visible.maxY - frame.height)
    }
    // 原来的最小宽度 700 装不下手机尺寸，临时放宽，恢复时换回原值。
    window.minSize = NSSize(width: 320, height: 480)
    window.setFrame(NSRect(origin: origin, size: frame.size), display: true)
  }
}
