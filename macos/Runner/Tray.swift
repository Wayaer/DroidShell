import Cocoa

/// 菜单栏图标。模型（标题、可用状态、子菜单）完全由 Dart 持有，
/// 这里只负责把它映射成 AppKit 的 NSMenu，并把点击结果以 id 形式回传。
///
/// 之所以每次都整棵重建菜单而不是做增量更新：菜单项数量很少，重建的代价远小于
/// 维护"新旧模型的差异同步"逻辑，也不会出现菜单项与 Dart 模型不同步的鬼影。
extension HostBridge {
  func installStatusItem() {
    // 窗口重建等场景会再次调用这里：先移除旧图标，避免菜单栏出现两个 DroidShell。
    if let existing = statusItem {
      NSStatusBar.system.removeStatusItem(existing)
    }
    let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    item.button?.image = trayImage(style: "outline")
    statusItem = item
  }

  /// 用模型重建整个菜单。四种条目类型（分隔线、纯文本、子菜单、可点项）之外
  /// 一律忽略，这样 Dart 侧新增类型时旧版本 app 只会"少显示"而不会崩。
  func setTray(_ model: [String: Any]) {
    guard let items = model["items"] as? [[String: Any]] else { return }
    let menu = NSMenu()
    for entry in items {
      switch entry["type"] as? String {
      case "separator":
        menu.addItem(.separator())
      case "text":
        let item = NSMenuItem(title: entry["label"] as? String ?? "", action: nil, keyEquivalent: "")
        item.isEnabled = false
        menu.addItem(item)
      case "submenu":
        let item = NSMenuItem(title: entry["label"] as? String ?? "", action: nil, keyEquivalent: "")
        let submenu = NSMenu()
        for child in entry["items"] as? [[String: Any]] ?? [] {
          submenu.addItem(menuItem(child))
        }
        item.submenu = submenu
        menu.addItem(item)
      case "item":
        menu.addItem(menuItem(entry))
      default:
        break
      }
    }
    statusItem?.menu = menu
    statusItem?.button?.image = trayImage(style: model["iconStyle"] as? String ?? "outline")
  }

  /// 用 `representedObject` 挂住条目 id，点击时直接取出回传；
  /// 这比按下标回查模型更稳，因为模型随时可能被 Dart 换掉。
  private func menuItem(_ entry: [String: Any]) -> NSMenuItem {
    let item = NSMenuItem(title: entry["label"] as? String ?? "",
                          action: #selector(menuItemSelected(_:)),
                          keyEquivalent: "")
    item.target = self
    item.representedObject = entry["id"] as? String
    item.isEnabled = entry["enabled"] as? Bool ?? true
    if entry["checked"] as? Bool == true {
      item.state = .on
    }
    return item
  }

  @objc private func menuItemSelected(_ sender: NSMenuItem) {
    guard let id = sender.representedObject as? String else { return }
    sendEvent(["event": "tray.menu", "id": id])
  }

  /// 用模板图（template image）：`isTemplate = true` 后系统只取图形的 alpha 通道
  /// 自行着色，深色菜单栏自动变白、浅色自动变黑。如果换成彩色位图，
  /// 切换外观时图标就会和菜单栏撞色而看不见。
  /// 四种 style 靠线宽/填充/透明度区分，全部由代码绘制，省掉图片资源。
  private func trayImage(style: String) -> NSImage {
    let size: CGFloat = 18
    let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
      let s: CGFloat = 1
      let centre = NSPoint(x: 9 * s, y: 3.5 * s)
      let radius = 7.2 * s
      let dome = NSBezierPath()
      dome.move(to: NSPoint(x: centre.x - radius, y: centre.y))
      dome.appendArc(withCenter: centre, radius: radius, startAngle: 180, endAngle: 0, clockwise: true)
      dome.close()

      let antennae = NSBezierPath()
      for side: CGFloat in [-1, 1] {
        let angle: CGFloat = .pi / 180 * (side < 0 ? 122 : 58)
        antennae.move(to: NSPoint(x: centre.x + cos(angle) * (radius - 1.2 * s), y: centre.y + sin(angle) * (radius - 1.2 * s)))
        antennae.line(to: NSPoint(x: centre.x + cos(angle) * (radius + 3.2 * s), y: centre.y + sin(angle) * (radius + 3.2 * s)))
      }
      antennae.lineWidth = 1.5 * s
      antennae.lineCapStyle = .round

      let alpha: CGFloat = style == "dimmed" ? 0.45 : 1
      let colour = NSColor.black.withAlphaComponent(alpha)
      colour.set()
      if style == "outline" || style == "warning" {
        dome.lineWidth = 1.2 * s
        dome.stroke()
        antennae.stroke()
      } else {
        dome.fill()
        antennae.stroke()
      }
      if style == "warning" {
        let mark = NSBezierPath()
        mark.move(to: NSPoint(x: centre.x, y: centre.y + 2.2 * s))
        mark.line(to: NSPoint(x: centre.x, y: centre.y + 4.4 * s))
        mark.lineWidth = 1.4 * s
        mark.lineCapStyle = .round
        mark.stroke()
      }
      return true
    }
    image.isTemplate = true
    return image
  }
}
