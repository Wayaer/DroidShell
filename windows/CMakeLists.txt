# 工程级配置。
cmake_minimum_required(VERSION 3.14)
project(droidshell LANGUAGES CXX)

# 应用可执行文件的名字。改动这里会改变最终生成的文件名（也是 Dart 侧打包和
# Rust 宿主探测 exe 目录的基准）。
set(BINARY_NAME "droidshell")

# 显式启用较新的 CMake 行为，避免在新版本 CMake 下出现兼容性告警。
cmake_policy(VERSION 3.14...3.25)

# 定义构建配置项：多配置生成器（Visual Studio）由生成器决定 Debug/Profile/Release，
# 单配置生成器（Ninja 等）则需要显式给出 CMAKE_BUILD_TYPE，缺省按 Debug 处理。
get_property(IS_MULTICONFIG GLOBAL PROPERTY GENERATOR_IS_MULTI_CONFIG)
if(IS_MULTICONFIG)
  set(CMAKE_CONFIGURATION_TYPES "Debug;Profile;Release"
    CACHE STRING "" FORCE)
else()
  if(NOT CMAKE_BUILD_TYPE AND NOT CMAKE_CONFIGURATION_TYPES)
    set(CMAKE_BUILD_TYPE "Debug" CACHE
      STRING "Flutter build mode" FORCE)
    set_property(CACHE CMAKE_BUILD_TYPE PROPERTY STRINGS
      "Debug" "Profile" "Release")
  endif()
endif()
# Profile 构建模式的设置：Flutter 的 Profile 需要近似 Release 的优化，但不是
# 分发用的最终版本，因此直接复用 Release 的编译与链接参数。
set(CMAKE_EXE_LINKER_FLAGS_PROFILE "${CMAKE_EXE_LINKER_FLAGS_RELEASE}")
set(CMAKE_SHARED_LINKER_FLAGS_PROFILE "${CMAKE_SHARED_LINKER_FLAGS_RELEASE}")
set(CMAKE_C_FLAGS_PROFILE "${CMAKE_C_FLAGS_RELEASE}")
set(CMAKE_CXX_FLAGS_PROFILE "${CMAKE_CXX_FLAGS_RELEASE}")

# 所有工程统一使用 Unicode：此后 TCHAR/字符串宏展开为宽字符版本，与 Rust 宿主
# 使用的 W 系列 API 保持一致。
add_definitions(-DUNICODE -D_UNICODE)

# 适用于大多数目标的编译设置。
#
# 谨慎在这里追加新选项：插件默认也会通过这个函数继承这些设置。多数情况下应当把
# 新选项加在具体目标上，而不是改这个函数。
function(APPLY_STANDARD_SETTINGS TARGET)
  target_compile_features(${TARGET} PUBLIC cxx_std_17)
  # 源码里的注释是 UTF-8 中文：MSVC 默认按系统代码页解析无 BOM 的文件，
  # 在中文 Windows（936）上会报 C4819，而 /WX 会把它升级成错误。
  # 显式声明源文件与执行字符集都是 UTF-8，Windows 构建才能稳定通过。
  target_compile_options(${TARGET} PRIVATE /utf-8)
  target_compile_options(${TARGET} PRIVATE /W4 /WX /wd4100)
  target_compile_options(${TARGET} PRIVATE /EHsc)
  target_compile_definitions(${TARGET} PRIVATE "_HAS_EXCEPTIONS=0")
  target_compile_definitions(${TARGET} PRIVATE "$<$<CONFIG:Debug>:_DEBUG>")
endfunction()

# Flutter 库与工具的构建规则。
set(FLUTTER_MANAGED_DIR "${CMAKE_CURRENT_SOURCE_DIR}/flutter")
add_subdirectory(${FLUTTER_MANAGED_DIR})

# 应用构建；详见 runner/CMakeLists.txt。
add_subdirectory("runner")


# 生成的插件构建规则，负责构建插件并把它们加入应用。
include(flutter/generated_plugins.cmake)


# === 安装 ===
# 支撑文件会直接复制到可执行文件旁边，使其可以就地运行。这里不采用 Linux 那样的
# 独立 bundle 目录，是为了让“在 Visual Studio 里构建并运行”可以直接工作。
set(BUILD_BUNDLE_DIR "$<TARGET_FILE_DIR:${BINARY_NAME}>")
# 把 "install" 设为默认构建的一部分：不执行安装就没有可运行的产物目录。
set(CMAKE_VS_INCLUDE_INSTALL_TO_DEFAULT_BUILD 1)
if(CMAKE_INSTALL_PREFIX_INITIALIZED_TO_DEFAULT)
  set(CMAKE_INSTALL_PREFIX "${BUILD_BUNDLE_DIR}" CACHE PATH "..." FORCE)
endif()

set(INSTALL_BUNDLE_DATA_DIR "${CMAKE_INSTALL_PREFIX}/data")
set(INSTALL_BUNDLE_LIB_DIR "${CMAKE_INSTALL_PREFIX}")

install(TARGETS ${BINARY_NAME} RUNTIME DESTINATION "${CMAKE_INSTALL_PREFIX}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_ICU_DATA_FILE}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  COMPONENT Runtime)

install(FILES "${FLUTTER_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)

if(PLUGIN_BUNDLED_LIBRARIES)
  install(FILES "${PLUGIN_BUNDLED_LIBRARIES}"
    DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
    COMPONENT Runtime)
endif()

# 从所有包的 hook/build.dart 复制原生资源（native assets）。
set(NATIVE_ASSETS_DIR "${PROJECT_BUILD_DIR}native_assets/windows/")
install(DIRECTORY "${NATIVE_ASSETS_DIR}"
   DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
   COMPONENT Runtime)

# 每次构建都整体重拷 assets 目录，避免上一次安装留下的旧文件干扰（Flutter 不会
# 帮忙删除已经不再生成的资源）。
set(FLUTTER_ASSET_DIR_NAME "flutter_assets")
install(CODE "
  file(REMOVE_RECURSE \"${INSTALL_BUNDLE_DATA_DIR}/${FLUTTER_ASSET_DIR_NAME}\")
  " COMPONENT Runtime)
install(DIRECTORY "${PROJECT_BUILD_DIR}/${FLUTTER_ASSET_DIR_NAME}"
  DESTINATION "${INSTALL_BUNDLE_DATA_DIR}" COMPONENT Runtime)

# 只在 Profile/Release 构建安装 AOT 库；Debug 走 JIT，不需要它。
install(FILES "${AOT_LIBRARY}" DESTINATION "${INSTALL_BUNDLE_DATA_DIR}"
  CONFIGURATIONS Profile;Release
  COMPONENT Runtime)

# === Rust 宿主 ===
# 所有 Win32 调用（进程、托盘、气泡、注册表、对话框、Shell）都放在 windows/host
# 里，编译成 Rust cdylib，由 Dart 通过 dart:ffi 加载。C++ runner 保持 Flutter
# 脚手架原样，因此这里新增的构建步骤是整个工程唯一的原生扩展。
#
# 没有 cargo 就直接报错而不是跳过：缺少 droidshell_host.dll 时应用虽然能启动，但
# 所有宿主功能都会静默失效（托盘、开机自启、VM 启停），这种问题在运行期极难定位，
# 因此在配置阶段就显式失败。
find_program(CARGO_EXECUTABLE cargo)
if(NOT CARGO_EXECUTABLE)
  message(FATAL_ERROR
    "cargo not found. Install the Rust toolchain (https://rustup.rs) to build "
    "the Windows host in windows/host.")
endif()

# cargo 的产物目录指向构建目录下的 rust/，避免污染源码树；cdylib 的名字由
# Cargo.toml 的 [package] name 决定，所以这里是 droidshell_host.dll。
set(RUST_HOST_DIR "${CMAKE_CURRENT_SOURCE_DIR}/host")
set(RUST_TARGET_DIR "${CMAKE_BINARY_DIR}/rust")
set(RUST_HOST_DLL "${RUST_TARGET_DIR}/release/droidshell_host.dll")

# 用自定义目标调用 cargo，而不是给 CMake 增加 Rust 语言支持：宿主没有任何 CMake
# 需要感知的依赖，ALL 保证默认构建就会产出 dll；CARGO_TARGET_DIR 通过环境变量
# 传入，才能和上面的 RUST_HOST_DLL 路径对上。
add_custom_target(droidshell_host ALL
  COMMAND ${CMAKE_COMMAND} -E env "CARGO_TARGET_DIR=${RUST_TARGET_DIR}"
          "${CARGO_EXECUTABLE}" build --release
          --manifest-path "${RUST_HOST_DIR}/Cargo.toml"
  COMMENT "Building droidshell_host.dll (Rust)"
  VERBATIM)
add_dependencies(${BINARY_NAME} droidshell_host)

# dll 必须和 exe 安装在同一目录：Dart 侧按可执行文件所在目录加载它，放错位置会
# 导致 DynamicLibrary.open 失败。
install(FILES "${RUST_HOST_DLL}" DESTINATION "${INSTALL_BUNDLE_LIB_DIR}"
  COMPONENT Runtime)
