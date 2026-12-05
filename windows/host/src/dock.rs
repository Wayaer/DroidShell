//! 贴合（窗口合并）：把 emulator 的窗口无边框地摆到 Flutter 主窗口里预留的区域上。
//!
//! 画面仍由 emulator 自己渲染，这里只改"外壳"：去掉标题栏、按主窗口内容区里那块
//! 矩形摆好位置，并在主窗口移动/缩放/隐藏时持续跟随。Windows 允许跨进程
//! `MoveWindow`，所以不需要像 macOS 那样往 emulator 里注入 dylib。
//!
//! 跟随靠一个 120 ms 的轮询线程：Flutter 侧只在布局变化时上报一次矩形，窗口被
//! 拖动、最小化或切到前台都不会触发 Flutter 重新布局，只能在原生侧持续对齐。

use std::sync::{Mutex, Once};
use std::thread;
use std::time::Duration;

use serde_json::Value;
use windows::Win32::Foundation::{BOOL, HWND, LPARAM, POINT, RECT};
use windows::Win32::Graphics::Gdi::ClientToScreen;
use windows::Win32::UI::WindowsAndMessaging::{
    BringWindowToTop, EnumWindows, GetForegroundWindow, GetWindowLongPtrW, GetWindowRect,
    GetWindowThreadProcessId, IsIconic, IsWindowVisible, MoveWindow, SetWindowLongPtrW, ShowWindow,
    GWL_STYLE, SW_HIDE, SW_SHOWNOACTIVATE, WS_CAPTION, WS_THICKFRAME,
};

use crate::vm;
use crate::window;

/// Dart 下发的最近一次贴合请求。坐标是相对主窗口内容区左上角的逻辑像素。
#[derive(Clone, Copy)]
struct Request {
    visible: bool,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    scale: f64,
}

static REQUEST: Mutex<Option<Request>> = Mutex::new(None);
static WATCHER: Once = Once::new();

/// 收到新的贴合请求：记下来并立刻对齐一次，之后由轮询线程负责跟随。
pub fn apply(args: &Value) {
    let request = Request {
        visible: args["visible"].as_bool().unwrap_or(false),
        x: args["x"].as_f64().unwrap_or(0.0),
        y: args["y"].as_f64().unwrap_or(0.0),
        width: args["width"].as_f64().unwrap_or(0.0),
        height: args["height"].as_f64().unwrap_or(0.0),
        scale: args["scale"].as_f64().unwrap_or(1.0),
    };
    if let Ok(mut slot) = REQUEST.lock() {
        *slot = Some(request);
    }
    ensure_watcher();
    tick();
}

fn ensure_watcher() {
    WATCHER.call_once(|| {
        thread::spawn(|| loop {
            thread::sleep(Duration::from_millis(120));
            tick();
        });
    });
}

/// 对齐一次：计算目标屏幕矩形，和现状不同才动窗口，避免每 120 ms 抖动。
fn tick() {
    let request = match REQUEST.lock() {
        Ok(slot) => match *slot {
            Some(value) => value,
            None => return,
        },
        Err(_) => return,
    };
    let Some(pid) = vm::pid() else {
        return;
    };
    let Some(emulator) = find_emulator_window(pid) else {
        return;
    };
    let Some(main) = window::main_window() else {
        return;
    };

    unsafe {
        // 主窗口不可见（收到托盘）、最小化或者页面不在 Android 上：把画面收起来。
        if !request.visible || !IsWindowVisible(main).as_bool() || IsIconic(main).as_bool() {
            if IsWindowVisible(emulator).as_bool() {
                let _ = ShowWindow(emulator, SW_HIDE);
            }
            return;
        }

        // 无边框只需要做一次：偶尔被系统重设后再补一遍，代价很小。
        let style = GetWindowLongPtrW(emulator, GWL_STYLE) as u32;
        if style & WS_CAPTION.0 != 0 || style & WS_THICKFRAME.0 != 0 {
            SetWindowLongPtrW(
                emulator,
                GWL_STYLE,
                (style & !(WS_CAPTION.0 | WS_THICKFRAME.0)) as isize,
            );
            // 样式变化要重新显示一次才会立即生效，否则还留着旧的边框尺寸。
            let _ = ShowWindow(emulator, SW_HIDE);
        }

        let mut origin = POINT::default();
        if !ClientToScreen(main, &mut origin).as_bool() {
            return;
        }
        let scale = if request.scale > 0.0 { request.scale } else { 1.0 };
        let x = origin.x + (request.x * scale).round() as i32;
        let y = origin.y + (request.y * scale).round() as i32;
        let width = (request.width * scale).round() as i32;
        let height = (request.height * scale).round() as i32;
        if width <= 0 || height <= 0 {
            return;
        }

        let mut current = RECT::default();
        let same = GetWindowRect(emulator, &mut current).is_ok()
            && current.left == x
            && current.top == y
            && current.right - current.left == width
            && current.bottom - current.top == height;
        if !same || !IsWindowVisible(emulator).as_bool() {
            // SW_SHOWNOACTIVATE：贴合只是摆位置，不能把焦点从主窗口抢走。
            let _ = MoveWindow(emulator, x, y, width, height, BOOL(1));
            let _ = ShowWindow(emulator, SW_SHOWNOACTIVATE);
        }

        // 主窗口是前台窗口时把画面压在它上面；切到别的应用后不再抢层级。
        if GetForegroundWindow() == main {
            let _ = BringWindowToTop(emulator);
        }
    }
}

struct Search {
    pid: u32,
    found: isize,
    area: i64,
}

unsafe extern "system" fn find(window: HWND, parameter: LPARAM) -> BOOL {
    let search = &mut *(parameter.0 as *mut Search);
    let mut pid = 0u32;
    let _ = GetWindowThreadProcessId(window, Some(&mut pid as *mut u32));
    if pid != search.pid {
        return BOOL(1);
    }
    // 不看可见性：被我们藏起来的窗口也要能找回来。emulator 进程里还有零尺寸的
    // 辅助窗口，用面积挑最大的一定是显示窗口。
    let mut rect = RECT::default();
    if GetWindowRect(window, &mut rect).is_err() {
        return BOOL(1);
    }
    let area = (rect.right - rect.left) as i64 * (rect.bottom - rect.top) as i64;
    if area > search.area {
        search.area = area;
        search.found = window.0;
    }
    BOOL(1)
}

fn find_emulator_window(pid: u32) -> Option<HWND> {
    let mut search = Search {
        pid,
        found: 0,
        area: 0,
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
