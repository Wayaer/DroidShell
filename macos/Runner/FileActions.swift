import Cocoa
import UniformTypeIdentifiers

/// 宿主与文件系统打交道的几个边角：选文件面板、用默认程序打开路径、
/// 在 Finder 中显示。三者都只能由原生实现，Dart 拿到的只是最终路径。
extension HostBridge {
  func openFiles(_ args: [String: Any]) -> [String] {
    let panel = NSOpenPanel()
    panel.canChooseFiles = true
    panel.canChooseDirectories = args["allowDirectories"] as? Bool ?? false
    panel.allowsMultipleSelection = args["multiple"] as? Bool ?? true
    // 用白名单限制可选扩展名；macOS 11 起 UTType 取代了已废弃的 allowedFileTypes，
    // 老系统仍走旧字段，两条分支行为等价。无法识别的扩展名会被 compactMap 丢掉。
    if let extensions = args["extensions"] as? [String], !extensions.isEmpty {
      if #available(macOS 11.0, *) {
        panel.allowedContentTypes = extensions.compactMap { UTType(filenameExtension: $0) }
      } else {
        panel.allowedFileTypes = extensions
      }
    }
    // 先抢焦点再弹面板：应用常以 accessory 身份藏在菜单栏，不激活的话
    // 面板会被压在其他窗口下面，看起来像"点了没反应"。
    NSApp.activate(ignoringOtherApps: true)
    if panel.runModal() == .OK {
      return panel.urls.map { $0.path }
    }
    // 用户取消时返回空数组而不是抛错，Dart 侧据此区分"没选"和"出错"。
    return []
  }

  /// 交给系统决定用什么程序打开，原生侧不猜测文件类型。
  func openPath(_ path: String) {
    NSWorkspace.shared.open(URL(fileURLWithPath: path))
  }

  /// 在 Finder 中定位并选中该文件（而不是只打开所在目录），
  /// 这样用户能立刻看到具体是哪一项。
  func revealPath(_ path: String) {
    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
  }
}
