//! 进程内的事件队列，由 Dart 每 200 ms 拉取（drain）一次。事件的结构与 macOS
//! EventChannel 发出的完全一致。
//!
//! 用“轮询 + 队列”而不是回调，是为了让 FFI 边界保持只有 4 个函数；代价是最多
//! 200 ms 的延迟，对托盘点击、VM 退出这类低频事件可以忽略。

use std::sync::Mutex;

use serde_json::Value;

// 事件由多个线程写入（VM 等待线程、托盘线程），只由 Dart 轮询线程读取，用一把
// Mutex 足够，不需要更低层的同步原语。
static QUEUE: Mutex<Vec<Value>> = Mutex::new(Vec::new());

pub fn push(event: Value) {
    if let Ok(mut queue) = QUEUE.lock() {
        queue.push(event);
    }
}

/// 取出并清空当前队列。
///
/// 用 `mem::take` 一次性换出新 Vec，避免逐条移除；锁中毒时返回空数组，让上层的
/// 轮询继续跑，而不是让 Dart 侧抛异常。
pub fn drain() -> Vec<Value> {
    match QUEUE.lock() {
        Ok(mut queue) => std::mem::take(&mut *queue),
        Err(_) => Vec::new(),
    }
}
