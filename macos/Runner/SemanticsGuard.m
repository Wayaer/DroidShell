// Flutter macOS 引擎无障碍桥的定点兼容补丁。
//
// 崩溃证据（用户机上的 .ips + 反汇编对照）：
//
//   * 崩溃栈：updateSemantics: → AccessibilityBridge::CommitUpdates
//     → AccessibilityBridgeMac::OnAccessibilityEvent → MacOSEventsFromAXEvent
//     → doesNotRecognizeSelector → __cxa_throw → std::terminate → SIGABRT
//   * 异常原文：-[AXPlatformNodeCocoa startEditing]: unrecognized selector
//   * 反汇编：AccessibilityBridgeMac::MacOSEventsFromAXEvent 在 +0x4b8 处取到
//     AX 元素后，+0x4b8 之后直接 `[element startEditing]`，没有像同函数另一条
//     分支（+0x340 附近）那样先判断 `isKindOfClass:[FlutterTextField class]`。
//
// 也就是说：引擎把"角色是文本框"的语义节点当成 FlutterTextField 去调用
// startEditing，而该节点的原生 AX 对象其实是 AXPlatformNodeCocoa，方法不存在，
// 于是抛出 NSException。这个异常没法在上层接住——引擎的 C++ 帧没有异常展开表
// （FlutterMacOS 里 __eh_frame 只有 600 字节，全部 C++ 代码都是 -fno-exceptions
// 编译的），@try/@catch 到不了，只能 terminate。
//
// 唯一可行的做法是在抛异常之前把方法补上：给 AXPlatformNodeCocoa 加一个空的
// startEditing。这个调用只用于让原生文本框进入编辑态，对普通 AX 元素本就无意义，
// 空实现等价于"这一帧无障碍事件被忽略"，界面与业务不受影响。

#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>
#import <stdio.h>

/// 补上去的空实现。只在第一次命中时打一行日志，方便以后确认引擎是否已修好。
static void losIgnoreStartEditing(id self, SEL _cmd) {
  static BOOL reported = NO;
  if (reported) return;
  reported = YES;
  fprintf(stderr, "[DroidShell] ignored -startEditing on %s\n", class_getName([self class]));
}

@interface LOSSemanticsGuard : NSObject
@end

@implementation LOSSemanticsGuard

/// 在 main 之前完成补丁，保证第一帧语义更新就已经安全。
+ (void)load {
  SEL selector = NSSelectorFromString(@"startEditing");
  // 优先只打在真正的病灶类上；类名若随引擎版本变化而查不到，退回 NSObject，
  // 让所有对象都能响应这个选择子——多出来的是一个无副作用空方法，比闪退划算。
  Class target = NSClassFromString(@"AXPlatformNodeCocoa") ?: [NSObject class];
  // 返回 NO 说明已经有实现（引擎后续版本修好了），此时什么都不用做。
  class_addMethod(target, selector, (IMP)losIgnoreStartEditing, "v@:");
}

@end
