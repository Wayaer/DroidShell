import Cocoa

/// Android emulator 以子进程方式启动：这样它继承本 app 的沙箱、受同一份生命周期管辖，
/// app 结束时不会留下孤儿进程。命令行本身由 Dart 拼装，原生侧只负责"跑起来"。
extension HostBridge {
  var vmIsRunning: Bool { vmProcess?.isRunning ?? false }

  func startVM(_ args: [String: Any]) throws -> Int {
    guard let executable = args["executable"] as? String,
          let arguments = args["arguments"] as? [String],
          let workingDirectory = args["workingDirectory"] as? String else {
      throw HostError(code: "bad-arguments", message: "Missing VM arguments")
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory, isDirectory: true)
    process.qualityOfService = .userInteractive

    // 把 app 自身的环境变量带下去，再让 Dart 传来的键值覆盖。
    // 用覆盖（而不是合并成数组）是为了让 Dart 能改掉继承来的同名变量。
    var merged = ProcessInfo.processInfo.environment
    if let environment = args["environment"] as? [String: String] {
      merged.merge(environment) { _, new in new }
    }
    // emulator 的窗口是它自己的原生窗口，会把自己当成"常规 App"，在 Dock 里多出一个
    // 图标。这里注入辅助 dylib：DYLD_INSERT_LIBRARIES 让 emulator 启动时加载它，
    // 它再把 activation policy 钉成 accessory（无 Dock 图标/菜单栏），并把窗口标题、
    // 退出确认框换成 app 的文案。其余 DS_* 变量就是传给那个 dylib 的文案参数。
    //
    // 注意：注入要求 emulator 可执行文件不是带 library-validation 的 hardened runtime，
    // 因此 bundle-runtime.sh 会对随包分发的副本重新做 ad-hoc 签名。
    if arguments.contains("-avd") {
      let dylib = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/NoDockIcon.dylib")
      if FileManager.default.fileExists(atPath: dylib.path) {
        merged["DYLD_INSERT_LIBRARIES"] = dylib.path
        merged["DS_WINDOW_TITLE"] = "DroidShell"
        merged["DS_QUIT_MESSAGE"] = "Are you sure you want to quit DroidShell?"
        merged["DS_CANCEL_TITLE"] = "Cancel"
        merged["DS_QUIT_TITLE"] = "Quit"
        merged["DS_APP_BUNDLE"] = Bundle.main.bundlePath
      }
    }
    // sdl2-compat（随包的 libSDL2-2.0.0.dylib）运行时用裸文件名 dlopen("libSDL3.dylib")，
    // 裸名只查 DYLD_LIBRARY_PATH 和当前工作目录，不会按 @loader_path 解析，于是
    // 麦克风走 SDL 音频后端时必然加载失败，QEMU 弹 "Failed loading SDL3 library"
    // 的致命错误然后退出。这里把随包分发的 Contents/Frameworks/qemu 补进搜索路径。
    let frameworks = Bundle.main.bundleURL.appendingPathComponent("Contents/Frameworks/qemu")
    if FileManager.default.fileExists(atPath: frameworks.path) {
      var paths = [frameworks.path]
      if let existing = merged["DYLD_LIBRARY_PATH"], !existing.isEmpty {
        paths.append(existing)
      }
      merged["DYLD_LIBRARY_PATH"] = paths.joined(separator: ":")
      merged["DYLD_FALLBACK_LIBRARY_PATH"] = paths.joined(separator: ":")
    }
    process.environment = merged

    // 把 emulator 的命令行和输出留在磁盘旁边，出问题时能直接看到原因，
    // 也不必让它的日志混进 app 自身的 stdout。
    let logURL = URL(fileURLWithPath: workingDirectory, isDirectory: true).appendingPathComponent("droidshell.log")
    FileManager.default.createFile(atPath: logURL.path, contents: nil)
    if let handle = try? FileHandle(forWritingTo: logURL) {
      logHandle = handle
      handle.write(Data((([executable] + arguments).joined(separator: " ") + "\n\n").utf8))
      process.standardOutput = handle
      process.standardError = handle
    }

    // 无论 QEMU 是正常退出还是崩溃，都要收尾：关日志、删 pid 文件、清空引用，
    // 最后发一个 vm.exited 事件让 Dart 更新界面状态。
    // pid 文件必须在这里删：它代表"还有一个 QEMU 在跑"，留着会让下次启动时的
    // killStale 去处理一个已经不存在的进程。
    process.terminationHandler = { [weak self] finished in
      try? self?.logHandle?.close()
      self?.logHandle = nil
      let pidFile = URL(fileURLWithPath: workingDirectory, isDirectory: true).appendingPathComponent("qemu.pid")
      try? FileManager.default.removeItem(at: pidFile)
      self?.vmProcess = nil
      self?.sendEvent(["event": "vm.exited", "pid": Int(finished.processIdentifier), "code": Int(finished.terminationStatus)])
    }
    do {
      try process.run()
      vmProcess = process
      return Int(process.processIdentifier)
    } catch {
      throw HostError(code: "launch", message: error.localizedDescription)
    }
  }

  /// 先礼后兵：`terminate()` 发 SIGTERM，让 QEMU 有机会关窗口、刷盘、正常退出；
  /// 超过 graceMs（默认 8 秒）还活着就 SIGKILL 强杀，避免关机流程被卡死。
  ///
  /// 用后台队列延时而不是阻塞主线程，是因为这段等待要跨越好几秒，
  /// 而 UI 和后续的 FFI 调用都还在主线程上排队。
  func stopVM(_ args: [String: Any]) {
    guard let process = vmProcess, process.isRunning else {
      return
    }
    let pid = process.processIdentifier
    let grace = (args["graceMs"] as? Int ?? 8000)
    process.terminate()
    DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(grace)) {
      if process.isRunning { kill(pid, SIGKILL) }
    }
  }

  /// Cmd-Q 等任何绕过 Dart 托盘菜单的退出路径，也必须顺手把 QEMU 带走。
  ///
  /// 这里是同步等待（每 50ms 轮询，最多 5 秒）而不是像 stopVM 那样异步：
  /// 应用马上就要终止了，异步的 SIGKILL 定时器根本不会被触发，只能在此刻
  /// 阻塞等出结果，否则 QEMU 就成了孤儿进程继续占着磁盘和端口。
  func terminateVMForQuit() {
    guard let process = vmProcess, process.isRunning else { return }
    let pid = process.processIdentifier
    process.terminate()
    let deadline = Date().addingTimeInterval(5)
    while process.isRunning && Date() < deadline {
      usleep(50_000)
    }
    if process.isRunning {
      kill(pid, SIGKILL)
    }
  }

  /// 把 QEMU 的显示窗口带到最前。QEMU 自己是 accessory 进程，但按 pid 激活
  /// 仍然会把它已有的窗口抬到最上层，不需要改动它的 activation policy。
  func raiseEmulator() {
    guard let pid = vmProcess?.processIdentifier else { return }
    NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows])
  }

  // MARK: 贴合（窗口合并）

  /// Dart 下发 Android 画面应在主窗口里占据的矩形：逻辑像素、以内容区左上角为原点。
  /// 这里换算成 AppKit 的自下而上坐标存起来，屏幕坐标每次实时重算。
  func dockEmulator(_ args: [String: Any]) {
    dockVisible = args["visible"] as? Bool ?? false
    if dockVisible, let content = window?.contentView {
      let x = (args["x"] as? NSNumber)?.doubleValue ?? 0
      let y = (args["y"] as? NSNumber)?.doubleValue ?? 0
      let width = (args["width"] as? NSNumber)?.doubleValue ?? 0
      let height = (args["height"] as? NSNumber)?.doubleValue ?? 0
      // Flutter 的 y 从内容区顶部往下算，AppKit 从底部往上，这里翻一次。
      dockRegion = NSRect(x: x, y: content.bounds.height - y - height, width: width, height: height)
    }
    pushDock(raise: true)
  }

  /// 把贴合状态发给 QEMU 里注入的 dylib，由它改自己的窗口（跨进程只能这么做）。
  ///
  /// 屏幕坐标每次都从主窗口现算：主窗口移动、缩放之后 Dart 不会重新上报，
  /// 靠这里重算才能让画面跟着走。
  func pushDock(raise: Bool = false) {
    guard let window = window, let content = window.contentView else { return }
    var payload: [String: Any] = [
      "visible": dockVisible && window.isVisible && !window.isMiniaturized,
      "raise": raise,
    ]
    if dockVisible, let region = dockRegion {
      let windowRect = content.convert(region, to: nil)
      let screenRect = window.convertToScreen(windowRect)
      payload["x"] = screenRect.origin.x
      payload["y"] = screenRect.origin.y
      payload["width"] = screenRect.size.width
      payload["height"] = screenRect.size.height
    }
    DistributedNotificationCenter.default().postNotificationName(
      Notification.Name("com.droidshell.dock"),
      object: nil,
      userInfo: payload,
      deliverImmediately: true
    )
  }

  /// 主窗口移动/缩放/最小化、以及重新激活应用时都要重发一次贴合指令。
  func observeDocking() {
    guard dockObservers.isEmpty else { return }
    let center = NotificationCenter.default
    let names: [Notification.Name] = [
      NSWindow.didMoveNotification,
      NSWindow.didResizeNotification,
      NSWindow.didMiniaturizeNotification,
      NSWindow.didDeminiaturizeNotification,
      NSWindow.didBecomeKeyNotification,
    ]
    for name in names {
      let token = center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
        self?.pushDock(raise: true)
      }
      dockObservers.append(token)
    }
    let active = center.addObserver(
      forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main
    ) { [weak self] _ in
      self?.pushDock(raise: true)
    }
    dockObservers.append(active)
    // 应用刚启动时先同步一次“没有画面”，QEMU 之后新建的窗口就不会单独冒出来。
    pushDock()
  }

  /// 注入 QEMU 的 dylib 截获 Ctrl+滚轮 / Ctrl+拖动后，会以分布式通知的形式把
  /// 已换算成客机像素的锚点送回来。这里只做转发：真正的双指注入在 Dart 侧，
  /// 因为它需要走 QMP，而 QMP 端口的生命周期由 Dart 管理。
  func observePinchGestures() {
    guard gestureObserver == nil else { return }
    gestureObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.droidshell.gesture"),
      object: nil,
      queue: .main
    ) { [weak self] note in
      guard let info = note.userInfo else { return }
      let x = (info["x"] as? NSNumber)?.doubleValue ?? 0
      let y = (info["y"] as? NSNumber)?.doubleValue ?? 0
      let direction = (info["direction"] as? NSNumber)?.intValue ?? 1
      self?.sendEvent(["event": "gesture.pinch", "x": x, "y": y, "direction": direction])
    }
  }

  /// QEMU 窗口右侧的导航键由注入的 dylib 绘制，点击后发来需要发送的按键名；
  /// 这里转发给 Dart，由它通过 adb keyevent 触发（不依赖客人机的键位映射）。
  func observeNavKeys() {
    guard navObserver == nil else { return }
    navObserver = DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name("com.droidshell.nav"),
      object: nil,
      queue: .main
    ) { [weak self] note in
      guard let key = note.userInfo?["key"] as? String else { return }
      self?.sendEvent(["event": "nav.key", "key": key])
    }
  }

  /// 崩溃退出会留下 qemu.pid，下次启动时由这里清掉。
  ///
  /// 流程是 SIGTERM -> 最多等 4 秒 -> SIGKILL：残留进程可能正占着磁盘镜像的锁，
  /// 直接 SIGKILL 有损坏镜像的风险，所以先给它退出机会。`kill(pid, 0)` 只做权限
  /// 与存在性探测、不真的发信号，用来轮询进程是否还在。
  /// 无论进程是否还活着，最后都把 pid 文件删掉；否则这条残留记录会一直留着，
  /// 让每次启动都得重新走一遍清理流程。
  func killStale(_ args: [String: Any]) {
    guard let path = args["pidFile"] as? String,
          let text = try? String(contentsOfFile: path, encoding: .utf8),
          let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
    if kill(pid, 0) == 0 {
      kill(pid, SIGTERM)
      for _ in 0..<40 where kill(pid, 0) == 0 { usleep(100_000) }
      if kill(pid, 0) == 0 { kill(pid, SIGKILL) }
    }
    try? FileManager.default.removeItem(atPath: path)
  }
}
