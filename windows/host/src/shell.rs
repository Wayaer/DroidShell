//! Shell 集成：用默认程序打开文件/目录，或在资源管理器中定位文件。
//!
//! 全部走 `ShellExecuteW` 而不是自己拼 CreateProcess，因为“用什么程序打开”应当
//! 由用户的文件关联决定。
use windows::core::PCWSTR;
use windows::Win32::Foundation::HWND;
use windows::Win32::UI::Shell::ShellExecuteW;
use windows::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;

use crate::util;

/// 用文件的默认处理程序打开文件或文件夹（`open` 动词等价于双击）。
///
/// SW_SHOWNORMAL 表示按常规大小显示目标窗口；hwndOwner 传 0，因此打开失败时只
/// 有系统级提示，不会往 Flutter 窗口上挂模态错误框。
pub fn open(path: &str) {
    if path.is_empty() {
        return;
    }
    let operation = util::wide("open");
    let file = util::wide(path);
    unsafe {
        ShellExecuteW(
            HWND(0),
            PCWSTR(operation.as_ptr()),
            PCWSTR(file.as_ptr()),
            PCWSTR::null(),
            PCWSTR::null(),
            SW_SHOWNORMAL,
        );
    }
}

/// 在资源管理器里选中该文件（对应 macOS 的“在访达中显示”）。
///
/// `/select,"路径"` 是 explorer.exe 的约定参数，路径必须加引号，否则含空格的路径
/// 会被拆成多个参数，变成打开错误的目录。
pub fn reveal(path: &str) {
    if path.is_empty() {
        return;
    }
    let operation = util::wide("open");
    let explorer = util::wide("explorer.exe");
    let parameters = util::wide(&format!("/select,\"{path}\""));
    unsafe {
        ShellExecuteW(
            HWND(0),
            PCWSTR(operation.as_ptr()),
            PCWSTR(explorer.as_ptr()),
            PCWSTR(parameters.as_ptr()),
            PCWSTR::null(),
            SW_SHOWNORMAL,
        );
    }
}
