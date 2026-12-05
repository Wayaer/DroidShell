#include "flutter_window.h"

#include <flutter/generated_plugin_registrant.h>

#include <optional>

namespace {

// 由 Rust 宿主（windows/host/src/window.rs）在 Dart 请求退出时投递。
// 托盘图标让进程常驻，所以“退出”必须真的销毁窗口，而关闭按钮只是隐藏窗口。
// 选 WM_APP + 100 是因为 WM_APP 之后是应用私有的消息区，不会与系统消息冲突。
constexpr UINT kQuitAppMessage = WM_APP + 100;

}  // namespace

FlutterWindow::FlutterWindow(const flutter::DartProject& project)
    : project_(project) {}

FlutterWindow::~FlutterWindow() {}

bool FlutterWindow::OnCreate() {
  if (!Win32Window::OnCreate()) {
    return false;
  }

  RECT frame = GetClientArea();

  // 这里的尺寸必须与窗口的实际尺寸一致，否则启动过程中会多出一次 surface 的
  // 创建/销毁。
  flutter_controller_ = std::make_unique<flutter::FlutterViewController>(
      frame.right - frame.left, frame.bottom - frame.top, project_);
  // 确认 controller 的基本初始化是否成功。
  if (!flutter_controller_->engine() || !flutter_controller_->view()) {
    return false;
  }
  RegisterPlugins(flutter_controller_->engine());
  SetChildContent(flutter_controller_->view()->GetNativeWindow());

  flutter_controller_->engine()->SetNextFrameCallback([&]() {
    this->Show();
  });

  // Flutter 可能在“显示窗口”回调注册之前就完成首帧。下面这行确保仍有一帧待绘制，
  // 从而保证窗口会被显示出来；若首帧尚未完成，它是一次空操作。
  flutter_controller_->ForceRedraw();

  return true;
}

void FlutterWindow::OnDestroy() {
  if (flutter_controller_) {
    flutter_controller_ = nullptr;
  }

  Win32Window::OnDestroy();
}

LRESULT
FlutterWindow::MessageHandler(HWND hwnd, UINT const message,
                              WPARAM const wparam,
                              LPARAM const lparam) noexcept {
  // 关闭设置窗口只是隐藏它：托盘图标仍在，进程不退出，行为与 macOS 一致。
  // SW_HIDE 只改可见性，不会走默认的“销毁窗口并结束进程”流程。
  if (message == WM_CLOSE) {
    ShowWindow(hwnd, SW_HIDE);
    return 0;
  }
  // 真正的退出：DestroyWindow 之后主消息循环拿到 WM_QUIT，进程随之结束。
  if (message == kQuitAppMessage) {
    DestroyWindow(hwnd);
    return 0;
  }

  // 先给 Flutter（含插件）处理窗口消息的机会。
  if (flutter_controller_) {
    std::optional<LRESULT> result =
        flutter_controller_->HandleTopLevelWindowProc(hwnd, message, wparam,
                                                      lparam);
    if (result) {
      return *result;
    }
  }

  switch (message) {
    case WM_FONTCHANGE:
      flutter_controller_->engine()->ReloadSystemFonts();
      break;
  }

  return Win32Window::MessageHandler(hwnd, message, wparam, lparam);
}
