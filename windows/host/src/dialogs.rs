//! 系统原生选择器。选文件用 `GetOpenFileNameW`，选目录用 `SHBrowseForFolderW`，
//! 因为同一个对话框无法同时支持这两种语义。
//!
//! 两个对话框都以主窗口为 owner（因此是应用模态、居中于主窗口），取消时统一返回
//! 空列表，让 Dart 侧不必区分“用户取消”和“选择失败”。

use serde_json::{json, Value};
use windows::core::{PCWSTR, PWSTR};
use windows::Win32::UI::Controls::{
    GetOpenFileNameW, OPENFILENAMEW, OFN_ALLOWMULTISELECT, OFN_EXPLORER, OFN_FILEMUSTEXIST,
    OFN_NOCHANGEDIR, OFN_PATHMUSTEXIST,
};
use windows::Win32::UI::Shell::{
    SHBrowseForFolderW, SHGetPathFromIDListW, BIF_NEWDIALOGSTYLE, BIF_RETURNONLYFSDIRS, BROWSEINFOW,
};

use crate::util;
use crate::window;

pub fn open_files(args: &Value) -> Result<Value, String> {
    // 需要目录时直接走目录选择器，不再叠加“选文件”分支。
    if args["allowDirectories"].as_bool().unwrap_or(false) {
        return Ok(json!(pick_folder()));
    }
    Ok(json!(pick_files(args)))
}

/// 构造 GetOpenFileNameW 需要的过滤器串。
///
/// 格式是成对的“显示名\0通配符\0”，整体再以额外的 0 结束；因此这里手工拼接带
/// 内嵌 NUL 的字符串后统一编成 UTF-16，不能直接用 `util::wide`（它只在末尾追加
/// 一个 0，无法表达中间的 NUL）。
fn filter(extensions: &[String]) -> Vec<u16> {
    let mut text = String::new();
    if extensions.is_empty() {
        text.push_str("All files\0*.*\0");
    } else {
        let patterns: Vec<String> = extensions
            .iter()
            .map(|extension| format!("*.{}", extension.trim_start_matches('.')))
            .collect();
        text.push_str("DroidShell files\0");
        text.push_str(&patterns.join(";"));
        text.push('\0');
        text.push_str("All files\0*.*\0");
    }
    let mut encoded: Vec<u16> = text.encode_utf16().collect();
    encoded.push(0);
    encoded
}

fn pick_files(args: &Value) -> Vec<String> {
    let multiple = args["multiple"].as_bool().unwrap_or(true);
    let extensions: Vec<String> = args["extensions"]
        .as_array()
        .map(|items| {
            items
                .iter()
                .filter_map(|item| item.as_str().map(str::to_string))
                .collect()
        })
        .unwrap_or_default();

    let filter = filter(&extensions);
    let title = util::wide("Select files");
    // 缓冲区给到 65536 个 u16：多选时所有路径都会写进同一块内存，取小了会被截断。
    let mut buffer = vec![0u16; 65536];

    let mut dialog = OPENFILENAMEW {
        lStructSize: std::mem::size_of::<OPENFILENAMEW>() as u32,
        // owner 取主窗口，对话框因此是应用模态的，不会跑到其他程序后面。
        hwndOwner: window::main_window().unwrap_or_default(),
        lpstrFilter: PCWSTR(filter.as_ptr()),
        nFilterIndex: 1,
        lpstrFile: PWSTR(buffer.as_mut_ptr()),
        nMaxFile: buffer.len() as u32,
        lpstrTitle: PCWSTR(title.as_ptr()),
        ..Default::default()
    };
    // OFN_EXPLORER：使用新版资源管理器风格对话框；OFN_PATHMUSTEXIST 与
    // OFN_FILEMUSTEXIST 要求用户只能选择已存在的路径；OFN_NOCHANGEDIR 阻止对话框
    // 顺手改掉本进程的当前目录（宿主是多线程的，改当前目录会波及其他逻辑）。
    dialog.Flags = OFN_EXPLORER | OFN_PATHMUSTEXIST | OFN_FILEMUSTEXIST | OFN_NOCHANGEDIR;
    if multiple {
        dialog.Flags |= OFN_ALLOWMULTISELECT;
    }

    if !unsafe { GetOpenFileNameW(&mut dialog) }.as_bool() {
        return Vec::new();
    }
    split_selection(&buffer)
}

/// 多选时返回格式是 `目录\0文件名\0文件名\0\0`，单选时则是一条完整路径。
///
/// 判断依据很直接：第一段之后若还有内容就是多选，需要把目录与每个文件名重新拼成
/// 绝对路径；否则第一段本身就是完整路径。
fn split_selection(buffer: &[u16]) -> Vec<String> {
    let end = buffer.iter().position(|&c| c == 0).unwrap_or(buffer.len());
    if end == 0 {
        return Vec::new();
    }
    let first = String::from_utf16_lossy(&buffer[..end]);
    let rest = &buffer[end + 1..];

    let mut names = Vec::new();
    let mut start = 0usize;
    let mut index = 0usize;
    while index < rest.len() {
        if rest[index] == 0 {
            if index == start {
                break;
            }
            names.push(String::from_utf16_lossy(&rest[start..index]));
            start = index + 1;
        }
        index += 1;
    }

    if names.is_empty() {
        vec![first]
    } else {
        names
            .iter()
            .map(|name| std::path::Path::new(&first).join(name).to_string_lossy().into_owned())
            .collect()
    }
}

/// 用老式“浏览文件夹”对话框选目录。
///
/// BIF_RETURNONLYFSDIRS 只允许选文件系统目录（排除“我的电脑”这类虚拟节点）；
/// BIF_NEWDIALOGSTYLE 换成可调整大小、可新建文件夹的新式界面。返回的 PIDL 由 COM
/// 分配，取出路径后必须用 CoTaskMemFree 释放，否则每次选目录都会泄漏。
fn pick_folder() -> Vec<String> {
    let title = util::wide("Select a folder");
    let mut display = [0u16; 260];
    let browse = BROWSEINFOW {
        hwndOwner: window::main_window().unwrap_or_default(),
        pszDisplayName: PWSTR(display.as_mut_ptr()),
        lpszTitle: PCWSTR(title.as_ptr()),
        ulFlags: BIF_RETURNONLYFSDIRS | BIF_NEWDIALOGSTYLE,
        ..Default::default()
    };

    unsafe {
        let item = SHBrowseForFolderW(&browse);
        if item.is_null() {
            return Vec::new();
        }
        let mut path = [0u16; 1024];
        let resolved = SHGetPathFromIDListW(item, PWSTR(path.as_mut_ptr())).as_bool();
        windows::Win32::System::Com::CoTaskMemFree(Some(item as *const _));
        if resolved {
            vec![util::from_wide(&path)]
        } else {
            Vec::new()
        }
    }
}
