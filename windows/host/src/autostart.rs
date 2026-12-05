//! “开机自启”通过 `HKCU\...\CurrentVersion\Run` 实现。
//!
//! 用 HKCU 而不是 HKLM：当前用户的 Run 键不需要管理员权限，写入后由资源管理器在
//! 用户登录时自动拉起，也不影响其他用户。

use windows::core::PCWSTR;
use windows::Win32::Foundation::ERROR_SUCCESS;
use windows::Win32::System::Registry::{
    RegCloseKey, RegDeleteValueW, RegOpenKeyExW, RegQueryValueExW, RegSetValueExW, HKEY,
    HKEY_CURRENT_USER, KEY_READ, KEY_SET_VALUE, REG_SZ,
};

use crate::util;

const RUN_KEY: &str = r"Software\Microsoft\Windows\CurrentVersion\Run";
// 值名即“启动项名称”，任务管理器的启动列表中显示的就是它。
const VALUE_NAME: &str = "DroidShell";

/// 判断启动项是否存在。只查询值的大小而不真正读取内容，够用且少一次分配。
pub fn enabled() -> bool {
    let key = util::wide(RUN_KEY);
    let name = util::wide(VALUE_NAME);
    unsafe {
        let mut handle = HKEY::default();
        if RegOpenKeyExW(HKEY_CURRENT_USER, PCWSTR(key.as_ptr()), 0, KEY_READ, &mut handle)
            != ERROR_SUCCESS
        {
            return false;
        }
        let mut size = 0u32;
        let status = RegQueryValueExW(
            handle,
            PCWSTR(name.as_ptr()),
            None,
            None,
            None,
            Some(&mut size),
        );
        let _ = RegCloseKey(handle);
        status == ERROR_SUCCESS
    }
}

pub fn set(value: bool) {
    if value {
        register();
    } else {
        unregister();
    }
}

fn register() {
    let key = util::wide(RUN_KEY);
    let name = util::wide(VALUE_NAME);
    // 路径必须整体加引号：Program Files 之类含空格的路径不加引号会被截断成两个
    // 参数。值的类型是 REG_SZ，所以要按字节切片写入 UTF-16 缓冲区，长度是
    // 元素个数乘 2。
    let command = util::wide(&format!("\"{}\"", util::exe_path().display()));
    let bytes = unsafe {
        std::slice::from_raw_parts(command.as_ptr() as *const u8, command.len() * 2)
    };
    unsafe {
        let mut handle = HKEY::default();
        if RegOpenKeyExW(
            HKEY_CURRENT_USER,
            PCWSTR(key.as_ptr()),
            0,
            KEY_SET_VALUE,
            &mut handle,
        ) != ERROR_SUCCESS
        {
            return;
        }
        let _ = RegSetValueExW(handle, PCWSTR(name.as_ptr()), 0, REG_SZ, Some(bytes));
        let _ = RegCloseKey(handle);
    }
}

/// 删除启动项值即可关闭自启；键本身是系统共用的 Run 键，不能删。
fn unregister() {
    let key = util::wide(RUN_KEY);
    let name = util::wide(VALUE_NAME);
    unsafe {
        let mut handle = HKEY::default();
        if RegOpenKeyExW(
            HKEY_CURRENT_USER,
            PCWSTR(key.as_ptr()),
            0,
            KEY_SET_VALUE,
            &mut handle,
        ) != ERROR_SUCCESS
        {
            return;
        }
        let _ = RegDeleteValueW(handle, PCWSTR(name.as_ptr()));
        let _ = RegCloseKey(handle);
    }
}
