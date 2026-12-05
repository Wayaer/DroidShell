//! 宽字符串与路径工具。
//!
//! Win32 的 `W` 系列 API 只接受 UTF-16（`u16` 序列），Rust 的 `String` 是 UTF-8，
//! 两者之间必须显式转换，且每个传给系统的缓冲都要以 NUL 结尾。
use std::ffi::OsString;
use std::os::windows::ffi::OsStringExt;
use std::path::PathBuf;

use windows::Win32::Foundation::HMODULE;
use windows::Win32::System::LibraryLoader::GetModuleFileNameW;

/// 转成带结尾 NUL 的 UTF-16，可直接交给 `W` 系列 API。
pub fn wide(text: &str) -> Vec<u16> {
    text.encode_utf16().chain(std::iter::once(0)).collect()
}

/// 把 `text` 写进固定长度的 Win32 缓冲区，超出部分截断并保证以 NUL 结尾。
///
/// 截断而不是报错：这类缓冲区（如托盘提示 `szTip`）只承载展示文本，长度不够时
/// 宁可显示不全也不能让 Shell_NotifyIcon 收到未终止的字符串。`buffer.len() - 1`
/// 是为结尾 0 预留的位置。
pub fn copy_into(buffer: &mut [u16], text: &str) {
    if buffer.is_empty() {
        return;
    }
    let encoded: Vec<u16> = text.encode_utf16().take(buffer.len() - 1).collect();
    buffer[..encoded.len()].copy_from_slice(&encoded);
    buffer[encoded.len()] = 0;
}

/// 从宽字符串读取到第一个 NUL 为止。
///
/// 用 `from_utf16_lossy`：系统可能返回非法代理对（例如损坏的文件名），此时替换成
/// 替换字符比让整条调用失败更合适。
pub fn from_wide(buffer: &[u16]) -> String {
    let end = buffer.iter().position(|&c| c == 0).unwrap_or(buffer.len());
    String::from_utf16_lossy(&buffer[..end])
}

/// 当前可执行文件的完整路径。
///
/// `HMODULE(0)` 表示当前进程的 exe；缓冲区按 Windows 的最大路径长度预留
/// （32768 个 u16 足够容纳长路径），返回值是实际写入的字符数，必须按它切片，
/// 否则会把尾部的一串 0 也当成路径内容。
pub fn exe_path() -> PathBuf {
    let mut buffer = vec![0u16; 32768];
    let length = unsafe { GetModuleFileNameW(HMODULE(0), &mut buffer) } as usize;
    PathBuf::from(OsString::from_wide(&buffer[..length]))
}

pub fn exe_dir() -> PathBuf {
    exe_path().parent().map(PathBuf::from).unwrap_or_default()
}

/// 存在的路径返回字符串，不存在返回空串，这样 Dart 侧判断 `hasQemu` 时只需检查
/// 是否为空，不用再维护一套“路径 + 布尔”的双字段协议。
pub fn path_or_empty(path: PathBuf, exists: bool) -> String {
    if exists {
        path.to_string_lossy().into_owned()
    } else {
        String::new()
    }
}
