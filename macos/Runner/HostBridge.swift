import Cocoa
import UserNotifications

/// 回传给 Dart 的失败结果，序列化为 `{"ok": false, "code": ..., "message": ...}`。
///
/// 之所以单独定义错误类型而不是直接抛 `NSError`，是为了带一个机器可读的
/// `code`：Dart 侧靠它区分"参数错误 / 启动失败 / 不支持"等情形，而
/// `message` 只用于展示，可能会随文案调整而变化。
struct HostError: Error {
  let code: String
  let message: String
}

/// 极薄的 macOS 宿主层。其余逻辑（ADB、镜像、安装流程、托盘模型、通知内容）
/// 全部留在 Dart，这一层只做 AppKit / UserNotifications 必须由原生完成的部分。
///
/// Dart 通过 `HostFfi` 访问本类，它与 Windows 宿主（`windows/host`）暴露同样的
/// 四个 C 函数，因此两个平台共用一份 Dart 实现和同一套调用契约；平台差异被
/// 压到"方法名 + JSON 参数"这一层，Dart 侧无需按平台分叉。
final class HostBridge: NSObject, UNUserNotificationCenterDelegate {
  static let shared = HostBridge()

  /// 与相邻文件里的各扩展共享的状态。`vmProcess` / `logHandle` 由
  /// VirtualMachine.swift 维护，`statusItem` 由 Tray.swift 维护。
  weak var window: NSWindow?
  var statusItem: NSStatusItem?
  var vmProcess: Process?
  var logHandle: FileHandle?
  /// QEMU 里注入的 dylib 通过分布式通知送手势事件，注册一次即可。
  var gestureObserver: NSObjectProtocol?
  var navObserver: NSObjectProtocol?

  /// 贴合状态：Dart 给的是相对内容区左上角的矩形，这里存下来，
  /// 窗口移动/缩放时据此重算屏幕坐标再下发（见 VirtualMachine.swift）。
  var dockRegion: NSRect?
  var dockVisible = false
  var dockObservers: [NSObjectProtocol] = []

  /// 进入 Android 页前的窗口 frame 与最小尺寸，离开这一页时恢复。
  var savedWindowFrame: NSRect?
  var savedWindowMinSize: NSSize?

  /// 由 MainFlutterWindow 在第一帧之前调用一次。
  ///
  /// 通知中心的 delegate 必须这么早设置：应用启动早期（例如系统重放上次未处理的
  /// 通知）就可能回调，晚设会丢掉点击事件。
  func register(window: NSWindow) {
    self.window = window
    UNUserNotificationCenter.current().delegate = self
    installStatusItem()
    observePinchGestures()
    observeNavKeys()
    observeDocking()
  }

  /// 把事件放入队列，等下一次 `los_poll_events` 被 Dart 取走。
  ///
  /// 采用"生产-拉取"而不是直接回调 Dart，是因为原生回调（通知点击、菜单点击、
  /// 子进程退出）可能发生在任意线程、任意时刻，队列能让它们安全地跨线程传递，
  /// 并保证 Dart 侧的消费顺序稳定。
  func sendEvent(_ event: [String: Any]) {
    HostFfi.push(event)
  }

  /// 执行一个宿主方法。`HostFfi` 保证它永远在主线程被调用。
  ///
  /// 方法分发用字符串做键，是为了让 C ABI 保持封闭：新增能力只需在这里加一个
  /// case，Dart 侧发新的方法名即可，不必改动 `@_cdecl` 导出或 FFI 声明。
  func perform(_ method: String, _ args: [String: Any]) throws -> Any? {
    switch method {
    case "host.info":
      return info()
    case "vm.start":
      return try startVM(args)
    case "vm.stop":
      stopVM(args)
      return nil
    case "vm.isRunning":
      return vmIsRunning
    case "vm.killStale":
      killStale(args)
      return nil
    case "vm.showWindow":
      raiseEmulator()
      return nil
    case "vm.dock":
      dockEmulator(args)
      return nil
    case "tray.set":
      setTray(args)
      return nil
    case "notify.request":
      requestNotificationAuthorization()
      return nil
    case "notify.show":
      showNotification(args)
      return nil
    case "notify.remove":
      removeNotifications(args["ids"] as? [String] ?? [])
      return nil
    case "autostart.get":
      return autostartEnabled
    case "autostart.set":
      try setAutostart(args["value"] as? Bool ?? false)
      return nil
    case "dialog.openFiles":
      return openFiles(args)
    case "shell.openPath":
      if let path = args["path"] as? String { openPath(path) }
      return nil
    case "shell.revealPath":
      if let path = args["path"] as? String { revealPath(path) }
      return nil
    case "window.show":
      showWindow()
      return nil
    case "window.compact":
      compactWindow(args)
      return nil
    case "window.hide":
      hideWindow()
      return nil
    case "app.quit":
      NSApp.terminate(nil)
      return nil
    default:
      throw HostError(code: "unknown-method", message: method)
    }
  }

  // MARK: Environment

  /// 探测运行环境并回给 Dart：QEMU / qemu-img 的可执行文件位置、UEFI 固件、
  /// bundle 路径和版本号。Dart 拿到这些路径后自己拼命令行，原生侧不掺和参数。
  private func info() -> [String: Any] {
    let bundle = Bundle.main.bundleURL
    return [
      "platform": "macos",
      "qemuPath": locate("DroidShell", fallback: "/opt/homebrew/bin/qemu-system-aarch64") ?? "",
      "qemuImgPath": locate("qemu-img", fallback: "/opt/homebrew/bin/qemu-img") ?? "",
      "firmwarePath": firmware() ?? "",
      "bundlePath": bundle.path,
      "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0",
    ]
  }

  /// 查找可执行文件：先看 app 包内的 Contents/Helpers（随 app 一起分发的自带
  /// 副本），再退回 Homebrew 和 /usr/local 的常见路径。
  ///
  /// 只有"确实是可执行文件"才算命中，避免把同名普通文件误当成 QEMU，
  /// 否则错误会拖到真正启动时才暴露，且现场被日志冲淡。
  private func locate(_ name: String, fallback: String) -> String? {
    let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/\(name)")
    if FileManager.default.isExecutableFile(atPath: bundled.path) { return bundled.path }
    for candidate in [fallback, "/usr/local/bin/\(name)"] {
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    return nil
  }

  /// aarch64 虚拟机需要 edk2 提供的 UEFI 固件；查找顺序同样是"包内优先、
  /// 其次 Homebrew"，让分发包和开发机都能跑起来。
  private func firmware() -> String? {
    let candidates = [
      Bundle.main.resourceURL?.appendingPathComponent("qemu/edk2-aarch64-code.fd").path,
      "/opt/homebrew/share/qemu/edk2-aarch64-code.fd",
      "/usr/local/share/qemu/edk2-aarch64-code.fd",
    ].compactMap { $0 }
    return candidates.first { FileManager.default.fileExists(atPath: $0) }
  }
}

// MARK: - C ABI (dart:ffi)

/// `dart:ffi` 使用的 C ABI，与 `windows/host/src/lib.rs` 的契约逐字节一致：
///
///   int32  los_init()
///   char*  los_call(method, args_json)
///   char*  los_poll_events()
///   void   los_free(char*)
///
/// 应答是 UTF-8 JSON：`{"ok":true,"value":...}` 或
/// `{"ok":false,"code":"...","message":"..."}`。
///
/// 为什么只有这四个函数：C ABI 是跨语言边界上唯一需要长期稳定的部分，
/// 它一变，Dart 侧和 Windows 实现就得跟着改。所以这里只留"初始化、调一个方法、
/// 取事件、释放内存"四个原语；具体能力全部收敛进 `HostBridge.perform` 的方法名
/// 分发里，新增功能不动 ABI。
///
/// 为什么返回值必须 `strdup` 后由 Dart 调 `los_free` 释放：返回的指针要活得比
/// Swift 调用栈更久（Dart 是稍后才去读这段内存），因此不能用 Swift 字符串的
/// 内部缓冲区——`withCString` 给出的指针在闭包返回后立即失效。这里在堆上复制
/// 一份，并约定由 Dart 读完 JSON 后调 `los_free`，分配方与释放方明确分工，
/// 跨语言时最不容易漏。
///
/// 为什么每次调用都要跳主线程：Dart 在自己的 isolate 线程上调用这些函数，
/// 而 AppKit 和 UserNotifications 只允许在主线程操作，从后台线程动 UI 会直接
/// 崩溃或产生未定义行为，因此在触碰 `HostBridge` 之前统一 hop 到主线程。
///
/// 为什么符号不会被裁掉：这些 `@_cdecl` 函数在 Swift 侧没有任何调用者，
/// Debug 配置下它们被打进 `droidshell.debug.dylib`（Release 下在主可执行文件里），
/// 链接器看到"没人引用"就会把它们 dead-strip 掉，`dlsym` 于是找不到符号。
/// 所以 Runner/Configs/*.xcconfig 里用 `-Wl,-u,_los_init` 等参数把四个符号
/// 强制标记为"未定义但必须保留"，`DynamicLibrary.process()` 才能查到它们。
enum HostFfi {
  private static let lock = NSLock()
  private static var queue: [[String: Any]] = []

  /// 原生代码（delegate、退出回调）往这里追加事件；Dart 用 `los_poll_events` 取走。
  ///
  /// 加锁是因为写入方可能来自子进程的 terminationHandler 所在的后台队列，
  /// 而读取方是 FFI 调用线程。
  static func push(_ event: [String: Any]) {
    lock.lock()
    queue.append(event)
    lock.unlock()
  }

  /// 一次同步调用：解析参数 -> 在主线程执行 -> 序列化成 JSON。
  ///
  /// 失败也编码进 JSON 而不是返回错误码，是因为 C 签名没法同时表达"错误码 + 数据"，
  /// 这样 Dart 只需一个解析路径就能同时处理成功和失败。
  static func call(name: String, payload: String) -> String {
    let parsed = (try? JSONSerialization.jsonObject(with: Data(payload.utf8)))
    let args = parsed as? [String: Any] ?? [:]

    var reply = encode(["ok": false, "message": "no reply"])
    onMain {
      do {
        let value = try HostBridge.shared.perform(name, args)
        reply = encode(["ok": true, "value": value ?? NSNull()])
      } catch let error as HostError {
        reply = encode(["ok": false, "code": error.code, "message": error.message])
      } catch {
        reply = encode(["ok": false, "code": "unknown", "message": error.localizedDescription])
      }
    }
    return reply
  }

  /// 取走当前积累的全部事件并清空队列；没有事件时返回 nil，让调用方省一次解析。
  static func drainEvents() -> String? {
    lock.lock()
    let pending = queue
    queue.removeAll()
    lock.unlock()
    guard !pending.isEmpty else { return nil }
    return encode(pending)
  }

  static func encode(_ object: Any) -> String {
    guard
      let data = try? JSONSerialization.data(withJSONObject: object),
      let text = String(data: data, encoding: .utf8)
    else {
      return "{\"ok\":false,\"message\":\"json encode failed\"}"
    }
    return text
  }

  /// `los_free` 用 `free` 释放这块内存，所以这里必须是 `strdup` 出来的 C 字符串，
  /// 不能是 Swift 字符串缓冲区（Swift 管理的内存交给 `free` 会崩）。
  static func copy(_ text: String) -> UnsafeMutablePointer<CChar>? {
    text.withCString { strdup($0) }
  }

  /// 保证闭包在主线程执行。
  ///
  /// 已经在主线程时直接调用：`DispatchQueue.main.sync` 从主线程发起会自锁死。
  static func onMain(_ body: () -> Void) {
    if Thread.isMainThread {
      body()
    } else {
      DispatchQueue.main.sync(execute: body)
    }
  }
}

/// 初始化钩子，返回 0 表示宿主就绪。当前没有需要初始化的状态，
/// 保留它是为了让 Dart 用一个统一入口判断"原生宿主是否可用"（找不到符号时
/// Dart 会捕获异常并降级为无宿主模式）。
@_cdecl("los_init")
public func los_init() -> Int32 {
  0
}

/// Dart 调用的唯一入口。参数指针可能为空（没传参数时），这里兜底成空字符串和
/// `{}`，让下面的 JSON 解析逻辑不必到处判空。
@_cdecl("los_call")
public func los_call(
  _ method: UnsafePointer<CChar>?,
  _ args: UnsafePointer<CChar>?
) -> UnsafeMutablePointer<CChar>? {
  let name = method.map { String(cString: $0) } ?? ""
  let payload = args.map { String(cString: $0) } ?? "{}"
  return HostFfi.copy(HostFfi.call(name: name, payload: payload))
}

/// 取走本批事件；返回 NULL 表示没有事件，Dart 侧据此直接跳过解析。
@_cdecl("los_poll_events")
public func los_poll_events() -> UnsafeMutablePointer<CChar>? {
  guard let batch = HostFfi.drainEvents() else { return nil }
  return HostFfi.copy(batch)
}

/// 释放 `los_call` / `los_poll_events` 返回的内存，必须与 `copy` 里的 `strdup`
/// 配对；Dart 在读完 JSON 后调用它，原生侧因此不会持有任何需要回收的引用。
@_cdecl("los_free")
public func los_free(_ pointer: UnsafeMutablePointer<CChar>?) {
  guard let pointer else { return }
  free(pointer)
}
