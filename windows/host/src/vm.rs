//! QEMU 作为子进程启动，输出重定向到 `droidshell.log`，退出时通过 `vm.exited` 事件
//! 回报。命令行仍由 Dart 决定（本模块只负责按 Windows 规则拼引用）。
//!
//! 待补（Job Object）：目前没有把子进程放进 Job Object，所以一旦宿主进程被任务
//! 管理器强杀，QEMU 不会被内核连带结束，可能残留孤儿进程；这也是 kill_stale 要
//! 依赖 `qemu.pid` 文件做弥补的原因。后续可在 CreateProcessW 成功后
//! CreateJobObject + AssignProcessToJobObject（并设置
//! JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE），让内核负责级联清理。

use std::path::Path;
use std::sync::Mutex;
use std::thread;

use serde_json::{json, Value};
use windows::core::{PCWSTR, PWSTR};
use windows::Win32::Foundation::{CloseHandle, HANDLE};
use windows::Win32::Security::SECURITY_ATTRIBUTES;
use windows::Win32::Storage::FileSystem::{
    CreateFileW, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, FILE_GENERIC_WRITE, FILE_SHARE_READ,
};
use windows::Win32::System::Threading::{
    CreateProcessW, GetExitCodeProcess, OpenProcess, TerminateProcess, WaitForSingleObject,
    INFINITE, PROCESS_INFORMATION, PROCESS_QUERY_LIMITED_INFORMATION, PROCESS_TERMINATE,
    STARTF_USESTDHANDLES, STARTUPINFOW,
};

use crate::events;
use crate::util;

/// `STILL_ACTIVE`，取值来自 processthreadsapi.h。进程存活期间
/// GetExitCodeProcess 恒定返回 259，退出后才返回真实退出码，因此用它判断存活
/// 而不是把返回值直接当作“是否成功”。
const STILL_ACTIVE: u32 = 259;

struct Child {
  pid: u32,
  handle: isize,
}

// 用普通 Mutex 保存子进程句柄：写者只有 start/stop 与等待线程，读者只有
// is_running，锁竞争可以忽略。句柄存 isize 而不是 HANDLE，是因为 HANDLE 内部
// 是裸指针，不能放在 static 里直接共享。
static CHILD: Mutex<Option<Child>> = Mutex::new(None);

/// 按 `CommandLineToArgvW` 的规则给单个参数加引号。
///
/// 自己拼而不是用 `std::process::Command`，是因为要把 stdout/stderr 接到同一个
/// 日志句柄上；而 Windows 的命令行是一整条字符串，任何含空格或引号的路径都必须
/// 先按这套转义规则处理，否则 QEMU 收到的参数会被拆错。
fn quote(argument: &str) -> String {
    if !argument.is_empty() && !argument.contains([' ', '\t', '"']) {
        return argument.to_string();
    }
    let mut out = String::from("\"");
    let mut backslashes = 0usize;
    for character in argument.chars() {
        match character {
            '\\' => backslashes += 1,
            '"' => {
                out.push_str(&"\\".repeat(backslashes * 2 + 1));
                out.push('"');
                backslashes = 0;
            }
            _ => {
                if backslashes > 0 {
                    out.push_str(&"\\".repeat(backslashes));
                    backslashes = 0;
                }
                out.push(character);
            }
        }
    }
    if backslashes > 0 {
        out.push_str(&"\\".repeat(backslashes * 2));
    }
    out.push('"');
    out
}

/// 工作目录必填：QEMU 的磁盘镜像、变量存储等相对路径都按这个目录解析。
fn working_directory(args: &Value) -> Result<String, String> {
    args["workingDirectory"]
        .as_str()
        .map(str::to_string)
        .ok_or_else(|| "missing workingDirectory".to_string())
}

/// 打开（并清空）`<工作目录>/droidshell.log`，作为子进程的 stdout/stderr。
///
/// 两个要点：句柄必须可继承（`bInheritHandle = TRUE`），否则 CreateProcessW 的
/// `bInheritHandles` 传 true 也无法把它交给子进程；失败时返回 None，调用方退回
/// “不重定向”的模式，而不是让整个启动失败。
fn open_log(directory: &str) -> Option<HANDLE> {
    let path = Path::new(directory).join("droidshell.log");
    let wide = util::wide(&path.to_string_lossy());
    let attributes = SECURITY_ATTRIBUTES {
        nLength: std::mem::size_of::<SECURITY_ATTRIBUTES>() as u32,
        lpSecurityDescriptor: std::ptr::null_mut(),
        bInheritHandle: windows::Win32::Foundation::BOOL(1),
    };
    unsafe {
        CreateFileW(
            PCWSTR(wide.as_ptr()),
            FILE_GENERIC_WRITE.0,
            FILE_SHARE_READ,
            Some(&attributes),
            CREATE_ALWAYS,
            FILE_ATTRIBUTE_NORMAL,
            None,
        )
        .ok()
    }
}

/// 启动 QEMU，返回子进程 pid。退出由后台等待线程异步回报，这里不阻塞。
pub fn start(args: &Value) -> Result<Value, String> {
    let executable = args["executable"]
        .as_str()
        .ok_or_else(|| "missing executable".to_string())?;
    let directory = working_directory(args)?;
    let list: Vec<String> = args["arguments"]
        .as_array()
        .map(|items| {
            items
                .iter()
                .filter_map(|item| item.as_str().map(str::to_string))
                .collect()
        })
        .unwrap_or_default();

    let mut command_line = quote(executable);
    for argument in &list {
        command_line.push(' ');
        command_line.push_str(&quote(argument));
    }

    let executable_wide = util::wide(executable);
    let directory_wide = util::wide(&directory);
    let mut command_wide = util::wide(&command_line);
    let log = open_log(&directory);

    // cb 必须填结构体大小，Windows 靠它区分 STARTUPINFOW/STARTUPINFOEXW。
    let mut startup = STARTUPINFOW {
        cb: std::mem::size_of::<STARTUPINFOW>() as u32,
        ..Default::default()
    };
    // STARTF_USESTDHANDLES 表示要忽略默认的标准句柄，改用下面 hStdOutput/hStdError
    // 显式给出的句柄；把两者指向同一个日志文件句柄，QEMU 的 stderr 才不会丢。
    if let Some(handle) = log {
        startup.dwFlags = STARTF_USESTDHANDLES;
        startup.hStdOutput = handle;
        startup.hStdError = handle;
    }
    let mut process = PROCESS_INFORMATION::default();

    unsafe {
        // 第 6 个参数（bInheritHandles）跟随日志句柄是否存在：只有需要继承日志句柄
        // 时才开启句柄继承。dwCreationFlags 用默认值 0，即不加 CREATE_NO_WINDOW
        // （0x08000000）；若以后要启动控制台子系统程序，必须显式加这个标志，否则
        // 会额外弹出一个黑色控制台窗口。
        CreateProcessW(
            Some(PCWSTR(executable_wide.as_ptr())),
            Some(PWSTR(command_wide.as_mut_ptr())),
            None,
            None,
            log.is_some(),
            Default::default(),
            None,
            Some(PCWSTR(directory_wide.as_ptr())),
            &startup,
            &mut process,
        )
        .map_err(|error| format!("CreateProcessW: {error}"))?;
    }

    let pid = process.dwProcessId;
    let handle = process.hProcess.0;
    let thread_handle = process.hThread;
    // 主线程句柄这里用不到（宿主不会去改子进程的线程），立即关掉以免句柄泄漏。
    unsafe {
        let _ = CloseHandle(thread_handle);
    }
    if let Ok(mut child) = CHILD.lock() {
        *child = Some(Child { pid, handle });
    }

    // 等待线程负责两件事：等 QEMU 退出后回收句柄并向 Dart 发 vm.exited 事件。
    // 之所以放到独立线程，是因为 CreateProcessW 之后 Dart 立即需要拿到 pid 继续做
    // UI 状态切换，不能在这里阻塞到进程结束。
    let log_directory = directory.clone();
    thread::spawn(move || {
        unsafe {
            WaitForSingleObject(HANDLE(handle), INFINITE);
        }
        let mut code = 0u32;
        unsafe {
            let _ = GetExitCodeProcess(HANDLE(handle), &mut code);
            let _ = CloseHandle(HANDLE(handle));
        }
        if let Ok(mut child) = CHILD.lock() {
            *child = None;
        }
        // 正常退出时清掉 pid 文件，这样下次启动的 killStale 不会误杀别的进程
        // （pid 可能已被系统复用）。
        let _ = std::fs::remove_file(Path::new(&log_directory).join("qemu.pid"));
        events::push(json!({"event": "vm.exited", "pid": pid, "code": code as i32}));
    });

    Ok(json!(pid))
}

fn live_child() -> Option<(u32, isize)> {
    CHILD
        .lock()
        .ok()
        .and_then(|child| child.as_ref().map(|value| (value.pid, value.handle)))
}

/// 当前正在运行的 QEMU 进程 pid。贴合需要按 pid 找它的窗口，没有进程时返回 None。
pub fn pid() -> Option<u32> {
    live_child().map(|(pid, _)| pid)
}

fn exit_code(handle: isize) -> Option<u32> {
    let mut code = 0u32;
    unsafe { GetExitCodeProcess(HANDLE(handle), &mut code).ok()? };
    Some(code)
}

/// 请求停止 QEMU：先优雅等待，超时才强杀。
///
/// Windows 没有 POSIX 的 SIGTERM：能“通知”子进程的手段只有控制台控制事件
/// （CTRL_C/CTRL_BREAK），它要求双方共享同一个控制台，对这类 GUI 子进程不适用。
/// 剩下的只有 TerminateProcess——它不给 QEMU 任何收尾机会，磁盘缓存可能来不及刷。
/// 因此策略是：先等 `graceMs`（默认 8 s）让 QEMU 自行退出，只有超时才强杀。等待
/// 放在独立线程里，接口本身立即返回，Dart 不必阻塞。
pub fn stop(args: &Value) -> Result<Value, String> {
    let pid = args["pid"].as_u64().unwrap_or(0) as u32;
    let grace = args["graceMs"].as_u64().unwrap_or(8000).min(u32::MAX as u64) as u32;

    // 只对自己启动且仍存活的句柄做等待+强杀：句柄是 start 时留下的，能保证 pid
    // 没有被系统复用到别的进程上。
    if let Some((child_pid, handle)) = live_child() {
        if child_pid == pid && exit_code(handle) == Some(STILL_ACTIVE) {
            thread::spawn(move || unsafe {
                if WaitForSingleObject(HANDLE(handle), grace)
                    == windows::Win32::System::Threading::WAIT_TIMEOUT
                {
                    let _ = TerminateProcess(HANDLE(handle), 0);
                }
            });
            return Ok(Value::Null);
        }
    }

    // pid 可能来自上一次运行（没有句柄可用），只能按 pid 直接强杀。
    if pid != 0 {
        unsafe {
            if let Ok(handle) = OpenProcess(PROCESS_TERMINATE, false, pid) {
                let _ = TerminateProcess(handle, 0);
                let _ = CloseHandle(handle);
            }
        }
    }
    Ok(Value::Null)
}

/// 判断给定 pid 是否仍在运行。
///
/// 优先用 start 时保存的句柄判断，避免 pid 被系统复用后误判；没有句柄时（pid 来自
/// 上次运行）退化为 OpenProcess，并只申请
/// `PROCESS_QUERY_LIMITED_INFORMATION` 这一最小权限，普通用户权限也能打开。
pub fn is_running(args: &Value) -> bool {
    let pid = args["pid"].as_u64().unwrap_or(0) as u32;
    if let Some((child_pid, handle)) = live_child() {
        if child_pid == pid {
            return exit_code(handle) == Some(STILL_ACTIVE);
        }
    }
    if pid == 0 {
        return false;
    }
    unsafe {
        match OpenProcess(PROCESS_QUERY_LIMITED_INFORMATION, false, pid) {
            Ok(handle) => {
                let running = exit_code(handle.0) == Some(STILL_ACTIVE);
                let _ = CloseHandle(handle);
                running
            }
            Err(_) => false,
        }
    }
}

/// 清理上次异常退出残留的 QEMU 进程。
///
/// 进程崩溃或宿主被强杀时等不到收尾代码，`qemu.pid` 会留下来；下次启动先把文件里
/// 记录的 pid 杀掉并删除该文件，避免残留的 QEMU 继续占着磁盘镜像。
pub fn kill_stale(args: &Value) {
    let Some(path) = args["pidFile"].as_str() else {
        return;
    };
    let Ok(text) = std::fs::read_to_string(path) else {
        return;
    };
    if let Ok(pid) = text.trim().parse::<u32>() {
        unsafe {
            if let Ok(handle) = OpenProcess(PROCESS_TERMINATE, false, pid) {
                let _ = TerminateProcess(handle, 0);
                let _ = CloseHandle(handle);
            }
        }
    }
    let _ = std::fs::remove_file(path);
}
