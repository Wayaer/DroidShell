//! Flutter 应用的轻量 Win32 宿主。
//!
//! 所有决策都由 Dart 端做出（用哪个 QEMU 可执行文件、命令行怎么拼、托盘有哪些
//! 菜单项）。本 crate 只负责 Flutter 本身做不到的那些调用：启动子进程、持有托盘
//! 图标与气泡、开机自启项、文件对话框和 Shell 集成。
//!
//! ABI 被刻意设计得极小，这样 `dart:ffi` 不需要任何代码生成：
//!
//! ```text
//! int32  los_init()
//! char*  los_call(method, args_json)
//! char*  los_poll_events()
//! void   los_free(char*)
//! ```
//!
//! 为什么要压到 4 个函数：FFI 边界上只传 C 字符串和 JSON，不传结构体、不注册
//! 回调，就不会受两边编译器/结构体布局差异的影响；新增宿主方法时只改 dispatch
//! 的 match，Dart 侧的调用封装和 FFI 声明都不用动。
//!
//! 每个回复都是 UTF-8 JSON：`{"ok":true,"value":...}` 或
//! `{"ok":false,"message":"..."}`。事件与 macOS 通道发出的是同一批对象
//! （`vm.exited`、`tray.menu` …），因此 Dart 可以用同一套逻辑处理两个宿主。

// 只对 Windows 目标编译：其他平台上整个 crate 编译为空库，这样在 macOS/Linux 上
// 跑 flutter analyze 或 CI 时不必解析 win32 绑定（Cargo.toml 中的 windows 依赖
// 也只在 cfg(windows) 下引入）。
#![cfg(windows)]

mod autostart;
mod dialogs;
mod dock;
mod events;
mod info;
mod shell;
mod tray;
mod util;
mod vm;
mod window;

use std::ffi::{c_char, CStr, CString};

use serde_json::{json, Value};

/// 方法分发表：Dart 侧 `invoke(method, args)` 的方法名直接对应到这里的分支。
///
/// 没有做动态注册，因为方法数量固定且很少，一个 match 更直观，新增方法时漏写
/// 也会在编译期被发现。返回 `Err(String)` 会被 `los_call` 包装成
/// `{"ok":false,"message":...}`，Dart 侧统一抛异常即可。
fn dispatch(method: &str, args: &Value) -> Result<Value, String> {
    match method {
        "host.info" => Ok(info::info()),
        "vm.start" => vm::start(args),
        "vm.stop" => vm::stop(args),
        "vm.isRunning" => Ok(json!(vm::is_running(args))),
        "vm.killStale" => {
            vm::kill_stale(args);
            Ok(Value::Null)
        }
        // 贴合：把 emulator 窗口无边框地摆到主窗口预留的区域上（轮询线程持续跟随）。
        "vm.dock" => {
            dock::apply(args);
            Ok(Value::Null)
        }
        "tray.set" => {
            tray::set(args);
            Ok(Value::Null)
        }
        // 通知权限在 Windows 上不需要申请：托盘气泡由 Shell_NotifyIcon 直接投递，
        // 没有 macOS 那样的用户授权流程，所以这里只回成功。
        "notify.request" => Ok(Value::Null),
        "notify.show" => {
            tray::balloon(args);
            Ok(Value::Null)
        }
        // Windows 无法按 id 撤回单条气泡，交给系统自行消失，故此处为空实现。
        "notify.remove" => Ok(Value::Null),
        "autostart.get" => Ok(json!(autostart::enabled())),
        "autostart.set" => {
            autostart::set(args["value"].as_bool().unwrap_or(false));
            Ok(Value::Null)
        }
        "dialog.openFiles" => dialogs::open_files(args),
        "shell.openPath" => {
            shell::open(args["path"].as_str().unwrap_or(""));
            Ok(Value::Null)
        }
        "shell.revealPath" => {
            shell::reveal(args["path"].as_str().unwrap_or(""));
            Ok(Value::Null)
        }
        "window.show" => {
            window::show();
            Ok(Value::Null)
        }
        // Android 页把窗口收成手机尺寸；进入前的那份矩形由宿主自己保存和恢复。
        "window.compact" => {
            window::compact(args);
            Ok(Value::Null)
        }
        "window.hide" => {
            window::hide();
            Ok(Value::Null)
        }
        "app.quit" => {
            window::quit();
            Ok(Value::Null)
        }
        other => Err(format!("unknown method: {other}")),
    }
}

/// 把 Dart 传来的 C 字符串按借用方式读成 `String`。
///
/// 这里只读取、不接管指针所有权：这块内存由 Dart 侧用 `malloc` 分配（`toNativeUtf8`），
/// 也由 Dart 侧在调用返回后 free，所以 Rust 侧绝不能释放它，否则会二次释放。
unsafe fn read_string(pointer: *const c_char) -> Option<String> {
    if pointer.is_null() {
        return None;
    }
    CStr::from_ptr(pointer).to_str().ok().map(|text| text.to_string())
}

/// 把回复包装成由 C 侧接管所有权的字符串。
///
/// `CString` 负责保证内容以 NUL 结尾；`into_raw` 之后所有权转给 Dart，Rust 不再
/// 知道这块内存的存在，因此必须由 Dart 读完 JSON 后调用 `los_free`，在该函数里用
/// `CString::from_raw` 还给原来的分配器，否则每调用一次就泄漏一块内存。
fn to_c_string(text: String) -> *mut c_char {
    match CString::new(text) {
        Ok(value) => value.into_raw(),
        Err(_) => CString::new(r#"{"ok":false,"message":"interior nul"}"#)
            .map(|value| value.into_raw())
            .unwrap_or(std::ptr::null_mut()),
    }
}

/// 启动托盘线程。只调用一次，且必须早于任何其他宿主调用。
///
/// 托盘注册依赖一个持有消息循环的窗口，而 Dart 主 isolate 里没有 Win32 消息泵，
/// 所以托盘必须在 `los_init` 时就把自己的线程拉起来（内部用 Once 保证幂等）。
#[no_mangle]
pub extern "C" fn los_init() -> i32 {
    tray::ensure();
    0
}

/// 执行一个宿主方法。返回的指针必须用 `los_free` 释放。
///
/// 这里把参数解析失败一律降级为 `Value::Null`，让各方法自己决定缺字段时是否报错，
/// 避免 FFI 层再维护一套参数校验规则。
#[no_mangle]
pub unsafe extern "C" fn los_call(method: *const c_char, args: *const c_char) -> *mut c_char {
    let name = match read_string(method) {
        Some(value) => value,
        None => return to_c_string(json!({"ok": false, "message": "missing method"}).to_string()),
    };
    let arguments: Value = read_string(args)
        .and_then(|text| serde_json::from_str(&text).ok())
        .unwrap_or(Value::Null);

    let reply = match dispatch(&name, &arguments) {
        Ok(value) => json!({"ok": true, "value": value}),
        Err(message) => json!({"ok": false, "message": message}),
    };
    to_c_string(reply.to_string())
}

/// 把队列中已积累的事件以 JSON 数组一次性取空。队列为空时返回空指针。
///
/// 返回空指针而不是 `"[]"`，是为了让 Dart 侧用一次判空就能跳过解码开销；这是
/// 每 200 ms 轮询一次的热路径。取空（drain）而不是游标读取，可以避免队列无界增长。
#[no_mangle]
pub extern "C" fn los_poll_events() -> *mut c_char {
    let pending = events::drain();
    if pending.is_empty() {
        return std::ptr::null_mut();
    }
    to_c_string(Value::Array(pending).to_string())
}

/// 释放由 `los_call` 或 `los_poll_events` 返回的字符串。
///
/// 必须与 `to_c_string` 里的 `into_raw` 严格配对：Dart 侧在 `finally` 中调用它
/// （`_invoke` 与轮询循环都是这个写法），少调一次就泄漏一块堆内存。
#[no_mangle]
pub unsafe extern "C" fn los_free(pointer: *mut c_char) {
    if !pointer.is_null() {
        drop(CString::from_raw(pointer));
    }
}
