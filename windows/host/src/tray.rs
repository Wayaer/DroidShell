//! 通知区域图标及其菜单。
//!
//! Dart 持有模型（`items`、`iconStyle`），本模块只把它映射成一棵 `HMENU`，点击
//! 后以 `tray.menu` 事件回报。所有 Win32 shell 调用都跑在同一个线程上，且该线程
//! 自带消息循环：`Shell_NotifyIcon` 的回调消息和 `TrackPopupMenu` 都是投递给窗口
//! 的消息，没有消息泵就不会被处理。

use std::collections::HashMap;
use std::sync::{Mutex, Once};

use serde_json::{json, Value};
use windows::core::PCWSTR;
use windows::Win32::Foundation::{HICON, HINSTANCE, HWND, LPARAM, LRESULT, POINT, WPARAM};
use windows::Win32::System::LibraryLoader::GetModuleHandleW;
use windows::Win32::UI::Shell::{
    Shell_NotifyIconW, NIF_ICON, NIF_INFO, NIF_MESSAGE, NIF_TIP, NIIF_INFO, NIM_ADD, NIM_MODIFY,
    NOTIFYICONDATAW,
};
use windows::Win32::UI::WindowsAndMessaging::{
    AppendMenuW, CreatePopupMenu, CreateWindowExW, DefWindowProcW, DestroyMenu, DispatchMessageW,
    GetCursorPos, GetMessageW, HMENU, LoadIconW, LoadImageW, PostMessageW, RegisterClassW,
    SetForegroundWindow, TrackPopupMenu, TranslateMessage, IDI_APPLICATION, IMAGE_ICON, LR_SHARED,
    MF_CHECKED, MF_DISABLED, MF_GRAYED, MF_POPUP, MF_SEPARATOR, MF_STRING, MSG, TPM_NONOTIFY,
    TPM_RETURNCMD, TPM_RIGHTBUTTON, WM_LBUTTONUP, WM_RBUTTONUP, WNDCLASSW, WS_OVERLAPPED,
};

use crate::events;
use crate::util;

// 自定义消息统一放在 WM_APP（0x8000）之后：这一段区间是留给应用私用的，系统不会
// 占用，因此不会和标准窗口消息冲突。
const WM_TRAY: u32 = 0x8000 + 1;
const WM_REFRESH: u32 = 0x8000 + 2;
const WM_BALLOON: u32 = 0x8000 + 3;
// 同一个窗口上可以挂多个图标，uID 用来区分；这里只需要一个图标。
const TRAY_ID: u32 = 1;
const TOOLTIP: &str = "DroidShell";
/// 对应 windows/runner/resource.h 里的 `IDI_APP_ICON`。
const APP_ICON_RESOURCE: usize = 101;

// MODEL/BALLOON 保存 Dart 最近一次下发的数据，等托盘线程收到消息后再取用：跨线程
// 不能直接改 UI 状态，只能先落到共享变量里，由托盘线程自己消费。
static MODEL: Mutex<Option<Value>> = Mutex::new(None);
static BALLOON: Mutex<Option<Value>> = Mutex::new(None);
// 托盘窗口句柄用 isize 存放，0 表示还没创建完成；其他线程靠它投递消息。
static TRAY_WINDOW: Mutex<isize> = Mutex::new(0);
static START: Once = Once::new();

/// 启动托盘线程，只启动一次；可以安全地在 `los_init` 里调用。
pub fn ensure() {
    START.call_once(|| {
        std::thread::spawn(run);
    });
}

pub fn set(model: &Value) {
    if let Ok(mut current) = MODEL.lock() {
        *current = Some(model.clone());
    }
    post(WM_REFRESH);
}

/// 在托盘图标上弹出气泡提示。Windows 没有“按 id 撤回单条通知”的能力，所以
/// `notify.remove` 在本平台是空实现。
pub fn balloon(args: &Value) {
    if let Ok(mut current) = BALLOON.lock() {
        *current = Some(args.clone());
    }
    post(WM_BALLOON);
}

fn tray_window() -> Option<HWND> {
    let value = *TRAY_WINDOW.lock().ok()?;
    if value == 0 {
        None
    } else {
        Some(HWND(value))
    }
}

/// 用 PostMessage 而不是直接调用 refresh：状态属于托盘线程，跨线程只能投递消息。
fn post(message: u32) {
    if let Some(window) = tray_window() {
        unsafe {
            let _ = PostMessageW(window, message, WPARAM(0), LPARAM(0));
        }
    }
}

/// 托盘线程主体：注册一个不可见窗口，挂上图标，然后进入消息循环。
///
/// 这个窗口不显示（尺寸 0、WS_OVERLAPPED），唯一作用是给 `Shell_NotifyIcon`
/// 和 `TrackPopupMenu` 提供一个能接收消息的 hWnd；循环会一直跑到线程结束，
/// 期间所有托盘相关的 Win32 调用都在这里串行执行，天然避免并发问题。
fn run() {
    unsafe {
        let instance = GetModuleHandleW(None).unwrap_or_default();
        let host = HINSTANCE(instance.0);
        let class_name = util::wide("droidshell_tray_window");
        let class = WNDCLASSW {
            lpfnWndProc: Some(wndproc),
            hInstance: host,
            lpszClassName: PCWSTR(class_name.as_ptr()),
            ..Default::default()
        };
        RegisterClassW(&class);

        let window = CreateWindowExW(
            Default::default(),
            PCWSTR(class_name.as_ptr()),
            PCWSTR(class_name.as_ptr()),
            WS_OVERLAPPED,
            0,
            0,
            0,
            0,
            None,
            None,
            host,
            None,
        );
        let Ok(window) = window else {
            return;
        };
        if let Ok(mut current) = TRAY_WINDOW.lock() {
            *current = window.0;
        }
        // NIM_ADD 首次把图标放进通知区域；随后 NIM_MODIFY 再刷一次，让工具提示和
        // 图标与刚下发的模型保持一致。
        add_icon(window);
        refresh(window);

        // GetMessageW 返回 0（FALSE）表示收到 WM_QUIT，循环随线程结束；不做退出
        // 分发是因为托盘线程没有需要收尾的资源。
        let mut message = MSG::default();
        while GetMessageW(&mut message, None, 0, 0).as_bool() {
            let _ = TranslateMessage(&message);
            DispatchMessageW(&message);
        }
    }
}

/// 托盘窗口的消息处理函数。
///
/// 未处理的消息必须交回 DefWindowProcW，否则窗口的一些默认行为（如销毁清理）会
/// 失效。
unsafe extern "system" fn wndproc(
    window: HWND,
    message: u32,
    wparam: WPARAM,
    lparam: LPARAM,
) -> LRESULT {
    match message {
        WM_TRAY => {
            // 通知图标回调时 lParam 低字是鼠标事件类型，这里只关心左右键抬起。
            let event = lparam.0 as u32;
            if event == WM_RBUTTONUP || event == WM_LBUTTONUP {
                show_menu(window);
            }
            LRESULT(0)
        }
        WM_REFRESH => {
            refresh(window);
            LRESULT(0)
        }
        WM_BALLOON => {
            show_balloon(window);
            LRESULT(0)
        }
        _ => DefWindowProcW(window, message, wparam, lparam),
    }
}

/// 取 exe 内嵌的应用图标，取不到时退回系统默认图标。
///
/// 资源用 `PCWSTR(101 as *const u16)` 这种“整数伪装成指针”的写法传递，是 Win32
/// 加载资源 ID 的约定（MAKEINTRESOURCE）。LR_SHARED 表示共享句柄，不需要也不允许
/// 由调用方 DestroyIcon。
unsafe fn app_icon() -> HICON {
    let instance = GetModuleHandleW(None).unwrap_or_default();
    let resource = PCWSTR(APP_ICON_RESOURCE as *const u16);
    match LoadImageW(
        Some(HINSTANCE(instance.0)),
        resource,
        IMAGE_ICON,
        0,
        0,
        LR_SHARED,
    ) {
        Ok(handle) => HICON(handle.0),
        Err(_) => LoadIconW(None, IDI_APPLICATION).unwrap_or_default(),
    }
}

/// 组装一个完整的 NOTIFYICONDATAW。
///
/// cbSize 必须等于结构体大小，否则 Shell_NotifyIcon 会直接失败；uFlags 决定本次
/// 调用要写哪些字段：NIF_MESSAGE（要回调消息）、NIF_ICON（有图标）、NIF_TIP
/// （有工具提示）。
unsafe fn icon_data(window: HWND) -> NOTIFYICONDATAW {
    let mut data = NOTIFYICONDATAW {
        cbSize: std::mem::size_of::<NOTIFYICONDATAW>() as u32,
        hWnd: window,
        uID: TRAY_ID,
        ..Default::default()
    };
    data.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    data.uCallbackMessage = WM_TRAY;
    data.hIcon = app_icon();
    util::copy_into(&mut data.szTip, TOOLTIP);
    data
}

/// 首次注册图标（NIM_ADD）。
unsafe fn add_icon(window: HWND) {
    let data = icon_data(window);
    let _ = Shell_NotifyIconW(NIM_ADD, &data);
}

/// 已注册的图标用 NIM_MODIFY 更新；如果之前没注册成功，这里会失败，但图标本身
/// 不影响功能，所以忽略返回值。
unsafe fn refresh(window: HWND) {
    let data = icon_data(window);
    let _ = Shell_NotifyIconW(NIM_MODIFY, &data);
}

/// 弹出气泡通知：必须把 uFlags 换成 NIF_INFO，并填 szInfo/szInfoTitle 才会显示
/// 气泡内容；dwInfoFlags 里的 NIIF_INFO 决定气泡用“信息”样式（带信息图标）。
unsafe fn show_balloon(window: HWND) {
    let Some(args) = BALLOON.lock().ok().and_then(|current| current.clone()) else {
        return;
    };
    let mut data = icon_data(window);
    data.uFlags = NIF_INFO;
    util::copy_into(&mut data.szInfo, args["body"].as_str().unwrap_or_default());
    util::copy_into(
        &mut data.szInfoTitle,
        args["title"].as_str().unwrap_or_default(),
    );
    data.dwInfoFlags = NIIF_INFO;
    let _ = Shell_NotifyIconW(NIM_MODIFY, &data);
}

/// 在鼠标位置弹出托盘菜单，并把用户点击转成 `tray.menu` 事件。
///
/// TPM_RETURNCMD 让 TrackPopupMenu 直接返回被点击项的 id（而不是发 WM_COMMAND），
/// 省掉一个命令分发分支；TPM_RIGHTBUTTON 保证右键也能选中菜单项；TPM_NONOTIFY
/// 抑制菜单发出的通知消息。先 SetForegroundWindow 是托盘菜单的经典要求，否则
/// 点击菜单外部时菜单不会自动消失。
unsafe fn show_menu(window: HWND) {
    let Some(model) = MODEL.lock().ok().and_then(|current| current.clone()) else {
        return;
    };
    let items = model["items"]
        .as_array()
        .cloned()
        .unwrap_or_default();

    let mut ids: HashMap<usize, String> = HashMap::new();
    let mut next = 1usize;
    let menu = build_menu(&items, &mut next, &mut ids);
    if menu.0 == 0 {
        return;
    }

    let mut point = POINT::default();
    let _ = GetCursorPos(&mut point);
    let _ = SetForegroundWindow(window);
    let chosen = TrackPopupMenu(
        menu,
        TPM_RETURNCMD | TPM_RIGHTBUTTON | TPM_NONOTIFY,
        point.x,
        point.y,
        0,
        window,
        None,
    )
    .0 as usize;
    let _ = DestroyMenu(menu);

    // 返回 0 表示用户点了菜单外部，不算一次选择。
    if chosen != 0 {
        if let Some(id) = ids.get(&chosen) {
            events::push(json!({"event": "tray.menu", "id": id}));
        }
    }
}

/// 把 Dart 的菜单模型递归映射成 Win32 菜单。
///
/// 菜单项只认数字 id，而 Dart 侧用的是字符串 id，因此这里一边分配递增的命令 id，
/// 一边把映射记在 `ids` 里，点击后再翻译回字符串。`next` 在线程内跨层级共用，
/// 保证子菜单的命令 id 也不会重复。
unsafe fn build_menu(items: &[Value], next: &mut usize, ids: &mut HashMap<usize, String>) -> HMENU {
    let menu = CreatePopupMenu().unwrap_or_default();
    for entry in items {
        match entry["type"].as_str().unwrap_or_default() {
            "separator" => {
                // 分隔线不需要标签，也不需要命令 id。
                let _ = AppendMenuW(menu, MF_SEPARATOR, 0, PCWSTR::null());
            }
            "text" => {
                // 纯文本条目只是展示用：MF_DISABLED 让它不响应点击，
                // MF_GRAYED 再把它画成灰色，两者要一起用才是常见的“不可点”外观。
                let label = util::wide(entry["label"].as_str().unwrap_or_default());
                let _ = AppendMenuW(
                    menu,
                    MF_STRING | MF_DISABLED | MF_GRAYED,
                    0,
                    PCWSTR(label.as_ptr()),
                );
            }
            "submenu" => {
                // MF_POPUP 表示这一项挂的是子菜单句柄而不是命令 id；子菜单句柄由
                // 父菜单负责销毁，所以这里不再单独 DestroyMenu。
                let label = util::wide(entry["label"].as_str().unwrap_or_default());
                let empty: Vec<Value> = Vec::new();
                let children = entry["items"].as_array().unwrap_or(&empty);
                let submenu = build_menu(children, next, ids);
                let _ = AppendMenuW(menu, MF_POPUP, submenu.0 as usize, PCWSTR(label.as_ptr()));
            }
            "item" => {
                let label = util::wide(entry["label"].as_str().unwrap_or_default());
                let mut flags = MF_STRING;
                // MF_CHECKED 对应 Dart 模型里的 checked，用于开关类菜单项。
                if entry["checked"].as_bool().unwrap_or(false) {
                    flags |= MF_CHECKED;
                }
                if !entry["enabled"].as_bool().unwrap_or(true) {
                    flags |= MF_DISABLED | MF_GRAYED;
                }
                let id = *next;
                *next += 1;
                if let Some(value) = entry["id"].as_str() {
                    ids.insert(id, value.to_string());
                }
                let _ = AppendMenuW(menu, flags, id, PCWSTR(label.as_ptr()));
            }
            // 未知类型（例如新版本 Dart 新增的条目）直接跳过，保证宿主对前向兼容
            // 的模型不至于整块菜单失效。
            _ => {}
        }
    }
    menu
}
