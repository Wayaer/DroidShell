//! Flutter 顶层窗口由 C++ 脚手架创建并持有，Rust 侧拿不到它的句柄，因此改为按
//! 窗口类名在当前进程里查找。

use std::sync::Mutex;

use serde_json::Value;
use windows::Win32::Foundation::{BOOL, HWND, LPARAM, RECT};
use windows::Win32::UI::WindowsAndMessaging::{
    EnumWindows, GetClassNameW, GetClientRect, GetWindowRect, GetWindowThreadProcessId,
    MoveWindow, PostMessageW, SetForegroundWindow, ShowWindow, SW_HIDE, SW_SHOW, WPARAM,
};

use crate::util;

/// 由 `windows/runner/win32_window.cpp` 注册。
const WINDOW_CLASS: &str = "FLUTTER_RUNNER_WIN32_WINDOW";

/// 由 `windows/runner/flutter_window.cpp` 处理：销毁窗口并结束进程；与之相对，
/// WM_CLOSE 只会把窗口隐藏起来。
const WM_QUIT_APP: u32 = 0x8000 + 100;

struct Search {
    pid: u32,
    found: isize,
}

/// EnumWindows 的回调：只认“属于本进程且类名匹配”的窗口。
///
/// 返回 FALSE 让枚举提前结束（已经找到就不必继续遍历）；状态通过 `parameter`
/// 传进来的裸指针读写，因为 Win32 回调签名不支持闭包捕获。
unsafe extern "system" fn find(window: HWND, parameter: LPARAM) -> BOOL {
    let search = &mut *(parameter.0 as *mut Search);
    let mut pid = 0u32;
    let _ = GetWindowThreadProcessId(window, Some(&mut pid as *mut u32));
    if pid == search.pid {
        let mut class = [0u16; 64];
        let length = GetClassNameW(window, &mut class);
        if length > 0 && util::from_wide(&class[..length as usize]) == WINDOW_CLASS {
            search.found = window.0;
            return BOOL(0);
        }
    }
    BOOL(1)
}

/// 查找本进程的主窗口，找不到返回 None（例如窗口还没创建完成）。
pub fn main_window() -> Option<HWND> {
    let mut search = Search {
        // 只在本进程内查找：EnumWindows 会遍历全系统的顶层窗口，限制 pid 才不会
        // 误判别的应用（同类名窗口可能同时存在多个实例）。
        pid: unsafe { windows::Win32::System::Threading::GetCurrentProcessId() },
        found: 0,
    };
    unsafe {
        let _ = EnumWindows(Some(find), LPARAM(&mut search as *mut Search as isize));
    }
    if search.found == 0 {
        None
    } else {
        Some(HWND(search.found))
    }
}

/// 显示窗口并切到前台（托盘菜单“显示”走这里）。
pub fn show() {
    if let Some(window) = main_window() {
        unsafe {
            let _ = ShowWindow(window, SW_SHOW);
            let _ = SetForegroundWindow(window);
        }
    }
}

/// 隐藏窗口但保留进程：托盘图标常驻，等同 macOS 上关闭窗口不退出应用的行为。
/// SW_HIDE 只改可见性，不会触发 WM_CLOSE 或销毁窗口。
pub fn hide() {
    if let Some(window) = main_window() {
        unsafe {
            let _ = ShowWindow(window, SW_HIDE);
        }
    }
}

/// 进入 Android 页前的窗口矩形（物理像素），离开这一页时恢复。
static SAVED: Mutex<Option<RECT>> = Mutex::new(None);

/// 进出 Android 页时把主窗口切成竖屏尺寸（enabled=true），或者恢复进入前的尺寸。
///
/// 尺寸由 Dart 按逻辑像素算好，这里乘缩放、补上边框厚度再改窗口：窗口尺寸是
/// 含边框的，直接按内容尺寸设会让 Flutter 那边少掉一圈可见区域。
pub fn compact(args: &Value) {
    let Some(window) = main_window() else {
        return;
    };
    unsafe {
        if !args["enabled"].as_bool().unwrap_or(false) {
            let saved = SAVED.lock().ok().and_then(|mut slot| slot.take());
            if let Some(rect) = saved {
                let _ = MoveWindow(
                    window,
                    rect.left,
                    rect.top,
                    rect.right - rect.left,
                    rect.bottom - rect.top,
                    BOOL(1),
                );
            }
            return;
        }

        let mut outer = RECT::default();
        if GetWindowRect(window, &mut outer).is_err() {
            return;
        }
        // 只记第一次：重复进入时不能把手机尺寸当成"原来的尺寸"存下来。
        if let Ok(mut slot) = SAVED.lock() {
            slot.get_or_insert(outer);
        }

        let scale = args["scale"].as_f64().unwrap_or(1.0).max(1.0);
        let width = args["width"].as_f64().unwrap_or(421.0) * scale;
        let height = args["height"].as_f64().unwrap_or(751.0) * scale;
        let mut client = RECT::default();
        if GetClientRect(window, &mut client).is_err() {
            return;
        }
        let border_width = (outer.right - outer.left) - (client.right - client.left);
        let border_height = (outer.bottom - outer.top) - (client.bottom - client.top);
        let _ = MoveWindow(
            window,
            outer.left,
            outer.top,
            width.round() as i32 + border_width,
            height.round() as i32 + border_height,
            BOOL(1),
        );
    }
}

/// 真正退出应用：投递自定义消息而不是直接 DestroyWindow，让处理逻辑留在拥有窗口
/// 的那个线程上执行。
pub fn quit() {
    if let Some(window) = main_window() {
        unsafe {
            let _ = PostMessageW(window, WM_QUIT_APP, WPARAM(0), LPARAM(0));
        }
    }
}
