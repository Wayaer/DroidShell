//! 启动时的环境探测：告诉 Dart 打包后的 QEMU、qemu-img 和固件在哪、版本是多少。
use serde_json::{json, Value};

use crate::util;

/// Windows 侧的目录布局与 `lib/core/vm_profile.dart` 期望的一致：都相对可执行
/// 文件所在目录解析。
///
/// 之所以全部按 exe 目录推算，是因为安装包会把 exe、Helpers 和 share 一起铺到同一
/// 层，按相对路径找就不依赖注册表或环境变量。
pub fn info() -> Value {
    let directory = util::exe_dir();
    let helper = directory.join("Helpers");
    let qemu = helper.join("droidshell.exe");
    let qemu_img = helper.join("qemu-img.exe");
    // 固件名按目标架构选择：x86_64 用 edk2-x86_64-code.fd，ARM64 用
    // edk2-aarch64-code.fd，与 QEMU 的 -bios/-drive 参数保持一致。
    let firmware_name = if cfg!(target_arch = "x86_64") {
        "edk2-x86_64-code.fd"
    } else {
        "edk2-aarch64-code.fd"
    };
    let firmware = directory.join("share").join("qemu").join(firmware_name);

    // 先判断存在性，再决定返回路径还是空串：Dart 侧靠空串判断“未打包”。
    let qemu_exists = qemu.is_file();
    let qemu_img_exists = qemu_img.is_file();
    let firmware_exists = firmware.is_file();

    json!({
        "platform": "windows",
        "qemuPath": util::path_or_empty(qemu, qemu_exists),
        "qemuImgPath": util::path_or_empty(qemu_img, qemu_img_exists),
        "firmwarePath": util::path_or_empty(firmware, firmware_exists),
        "bundlePath": directory.to_string_lossy(),
        // 版本号在编译期从 Cargo.toml 注入，运行时不依赖额外文件。
        "version": env!("CARGO_PKG_VERSION"),
    })
}
