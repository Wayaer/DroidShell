// DroidShell - QEMU 的 Cocoa 显示窗口外观定制。
//
// QEMU 的 Cocoa 界面会把进程变成"常规 App"，盖掉 helper bundle 的 LSUIElement
// 设置，于是在 Dock 里多出一个 QEMU 图标。这个库通过 DYLD_INSERT_LIBRARIES
// 注入 QEMU，做四件事：
//
//   * 把 activation policy 钉死成 accessory：没有 Dock 图标、没有独立菜单栏、
//     也不出现在 ⌘-Tab 列表里（用户看到的应当只有一个应用，而不是 app + QEMU）；
//   * 把 QEMU 的窗口标题换成 "DroidShell"，去掉前缀 "QEMU" 和
//     "(Press ^⌥G to release Mouse)" 这句提示；
//   * 把 QEMU 硬编码英文的 "Are you sure you want to quit QEMU?" 确认框本地化，
//     并换成 app 自己的图标；
//   * 截获窗口里的 ⌘+滚轮 / ⌘+拖动，换算成客机坐标后交给 app 注入双指捏合
//     （QEMU 窗口不经过 Flutter，这是唯一能拿到这些事件的地方）。
//
// 它刻意不去调整窗口尺寸：QEMU 会把每一次窗口缩放当作新的显示尺寸转发给客户机，
// 缩小窗口会让 Android 离开配置好的分辨率（甚至可能让 virtio-gpu 失去活动的
// scanout）。而 QEMU 自己已经按显示器的 backing scale 做过换算。
//
// 采用 GPLv3 或更新版本授权。

#import <Cocoa/Cocoa.h>
#import <objc/runtime.h>

// 保存被替换掉的原始 IMP，替换后的函数处理完再转调它们，
// 这样 QEMU 自身的逻辑不受影响，只是我们多塞了一点定制。
static IMP originalSetActivationPolicy = NULL;
static IMP originalSetTitle = NULL;
static IMP originalRunModal = NULL;

// ---- 贴合状态（函数定义在后面，状态要提前声明，导航键那边也要读）----
static NSWindow *dockWindow = nil;
static BOOL dockKnown = NO;
static BOOL dockVisible = NO;
static BOOL dockRaise = NO;
static BOOL dockApplied = NO;
static NSRect dockFrame;
static NSRect dockSavedFrame;
static NSUInteger dockSavedMask = 0;

// 文案统一从环境变量读取：宿主进程（AppDelegate / VirtualMachine.swift）在启动
// QEMU 时注入 DS_*，改名字或做多语言时不必重新编译这个 dylib。
// 变量缺失或为空时退回调用方给的默认值。
static NSString *envString(const char *name, NSString *fallback) {
    const char *value = getenv(name);
    return value != NULL && value[0] != '\0' ? @(value) : fallback;
}

/// app 通过 DS_WINDOW_TITLE 传入自己的名字，改名时窗口标题一起跟着变。
static NSString *windowTitle(void) {
    return envString("DS_WINDOW_TITLE", @"DroidShell");
}

// 无论 QEMU 请求什么 policy，都强制成 accessory。
// 注意原始 IMP 仍然要被调用：跳过它会让 NSApplication 内部状态与实际 policy 不一致。
static BOOL forceAccessory(id self, SEL _cmd, NSApplicationActivationPolicy policy) {
    return ((BOOL (*)(id, SEL, NSApplicationActivationPolicy))originalSetActivationPolicy)
        (self, _cmd, NSApplicationActivationPolicyAccessory);
}

static void forceTitle(id self, SEL _cmd, NSString *title) {
    ((void (*)(id, SEL, NSString *))originalSetTitle)(self, _cmd, windowTitle());
}

/// QEMU 的退出确认框是用硬编码英文字符串拼出来的，没法从外部改；
/// 这里在 runModal 之前把文案换成环境变量里传入的本地化版本，并换上 app 图标。
/// 用 messageText 里的 "quit QEMU" 做识别，是为了只改这一个对话框，
/// 不影响 QEMU 可能弹出的其他警告。
static NSInteger localizedRunModal(NSAlert *alert, SEL _cmd) {
    if ([alert.messageText containsString:@"quit QEMU"]) {
        NSString *message = envString("DS_QUIT_MESSAGE", nil);
        if (message.length > 0) alert.messageText = message;

        NSArray<NSButton *> *buttons = alert.buttons;
        if (buttons.count >= 2) {
            buttons[0].title = envString("DS_CANCEL_TITLE", @"Cancel");
            buttons[1].title = envString("DS_QUIT_TITLE", @"Quit");
        }

        NSString *bundle = envString("DS_APP_BUNDLE", nil);
        if (bundle.length > 0) {
            NSImage *icon = [[NSWorkspace sharedWorkspace] iconForFile:bundle];
            if (icon != nil) alert.icon = icon;
        }
    }
    return ((NSInteger (*)(id, SEL))originalRunModal)(alert, _cmd);
}

static void installNavBar(NSWindow *window);
static void applyDockIfPossible(void);

static void styleWindow(NSWindow *window) {    // 用关联对象打一个"已处理"标记：窗口可能在 key/main/启动完成几个通知里
    // 被重复命中，只处理第一次即可，避免反复覆盖 QEMU 后续自己设置的属性。
    static char styledKey;
    if (objc_getAssociatedObject(window, &styledKey) != nil) return;
    objc_setAssociatedObject(window, &styledKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    window.title = windowTitle();
    // 黑色底：客户机的画面四周通常留黑边，底色一致才不会出现突兀的浅色边框。
    window.backgroundColor = NSColor.blackColor;
    installNavBar(window);
    // 贴合指令可能早于这个窗口创建，窗口一出现就补上。
    applyDockIfPossible();
}

static void styleAllWindows(void) {
    for (NSWindow *window in NSApp.windows) styleWindow(window);
}

// ---- 导航键：标题栏右侧的 返回 / 桌面 / 菜单 / 最近任务 ----
// 按钮必须画在 QEMU 自己的窗口里（Flutter 管不到这个窗口），点击后再由 app 通过
// adb 发送 keyevent，这样不依赖客人机把某个按键映射成导航动作。

@interface DSNavTarget : NSObject
- (void)fire:(NSButton *)sender;
@end

static DSNavTarget *navTarget = nil;

static void postNavKey(NSString *key) {
    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:@"com.droidshell.nav"
                      object:nil
                    userInfo:@{@"key": key}
          deliverImmediately:YES];
}

@implementation DSNavTarget
- (void)fire:(NSButton *)sender {
    postNavKey(sender.identifier);
}
@end

static NSButton *navButton(NSString *symbol, NSString *title, NSString *key) {
    NSButton *button = [[NSButton alloc] init];
    button.translatesAutoresizingMaskIntoConstraints = NO;
    button.bordered = NO;
    button.identifier = key;
    button.toolTip = title;
    if (@available(macOS 11.0, *)) {
        NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:title];
        if (image != nil) {
            button.image = image;
            button.imageScaling = NSImageScaleProportionallyDown;
            button.imagePosition = NSImageOnly;
        }
    }
    if (button.image == nil) {
        button.title = title;
        button.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    }
    button.target = navTarget;
    button.action = @selector(fire:);
    // 标题栏会跟随浅色/深色外观变化，用 labelColor 才能两边都看得清。
    button.contentTintColor = [[NSColor labelColor] colorWithAlphaComponent:0.8];
    [NSLayoutConstraint activateConstraints:@[
        [button.widthAnchor constraintEqualToConstant:22],
        [button.heightAnchor constraintEqualToConstant:22],
    ]];
    return button;
}

static NSStackView *navStack = nil;

/// 排一遍导航键：贴标题栏右侧，垂直方向与红绿灯按钮对齐。
///
/// 这里刻意用 frame + autoresizingMask 而不是 Auto Layout。之前挂在 QEMU 的
/// contentView 上的约束没有生效（QEMU 自己会重设视图的 frame 与子视图布局），
/// 四个键于是飘到了窗口中间；标题栏那一层（NSThemeFrame）不会被 QEMU 重排，
/// frame 定位是稳的。
static void layoutNavBar(void) {
    NSStackView *stack = navStack;
    if (stack == nil) return;
    NSWindow *window = stack.window;
    NSView *host = stack.superview;
    if (window == nil || host == nil) return;

    NSSize size = stack.fittingSize;
    if (size.width <= 0 || size.height <= 0) return;
    NSRect bounds = host.bounds;

    // 以关闭按钮的中心线为基准，按钮就正好和红绿灯同一水平位置；
    // 拿不到标准按钮时退回"距顶 28pt 的标题栏中线"。
    CGFloat centerY = bounds.size.height - 14;
    NSButton *close = [window standardWindowButton:NSWindowCloseButton];
    if (close != nil) centerY = NSMidY([close convertRect:close.bounds toView:nil]);

    CGFloat y = [host isFlipped] ? bounds.size.height - centerY - size.height / 2
                                 : centerY - size.height / 2;
    stack.frame = NSMakeRect(bounds.size.width - size.width - 10, round(y), size.width, size.height);
}

/// QEMU 弹出退出确认框这类模态窗口时，导航键不该压在它上面：
/// 只要有别的窗口成为 key（或存在模态窗口）就先藏起来，回到 QEMU 窗口再显示。
/// 全屏时标题栏本身是隐藏的，这些键也跟着收起来，免得浮在 Android 画面上。
static void updateNavVisibility(void) {
    if (navStack == nil) return;
    // 贴合后标题栏整个没了，导航键所在的那层视图不可见，直接藏掉。
    if (dockApplied) {
        navStack.hidden = YES;
        return;
    }
    NSWindow *host = navStack.window;
    if (host == nil) return;
    NSWindow *key = NSApp.keyWindow;
    BOOL blocked = NSApp.modalWindow != nil || (key != nil && key != host) || host.attachedSheet != nil
        || (host.styleMask & NSWindowStyleMaskFullScreen) != 0;
    navStack.hidden = blocked;
}

static void installNavBar(NSWindow *window) {
    static char installedKey;
    if (objc_getAssociatedObject(window, &installedKey) != nil) return;
    NSView *content = window.contentView;
    // contentView 的父视图就是标题栏所在的那层（标准标题栏窗口里是 NSThemeFrame）。
    NSView *host = content.superview;
    if (host == nil) return;
    objc_setAssociatedObject(window, &installedKey, @YES, OBJC_ASSOCIATION_RETAIN_NONATOMIC);

    if (navTarget == nil) navTarget = [[DSNavTarget alloc] init];

    NSStackView *stack = [[NSStackView alloc] init];
    stack.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    stack.spacing = 6;
    stack.alignment = NSLayoutAttributeCenterY;
    [stack addArrangedSubview:navButton(@"chevron.backward", @"Back", @"back")];
    [stack addArrangedSubview:navButton(@"house", @"Home", @"home")];
    [stack addArrangedSubview:navButton(@"line.3.horizontal", @"Menu", @"menu")];
    [stack addArrangedSubview:navButton(@"square.grid.2x2", @"Recents", @"recents")];
    [host addSubview:stack];
    navStack = stack;

    // 右上角固定边距：窗口变宽变窄时按钮始终跟着右边和顶边走。
    stack.autoresizingMask = NSViewMinXMargin | NSViewMinYMargin;
    layoutNavBar();
    // QEMU 建窗口时可能随后再调一次自己的布局，下一轮 runloop 再对齐一次。
    dispatch_async(dispatch_get_main_queue(), ^{
        layoutNavBar();
    });

    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (NSNotificationName name in @[
                 NSWindowDidBecomeKeyNotification,
                 NSWindowDidResignKeyNotification,
                 NSWindowDidEndSheetNotification,
                 NSWindowDidEnterFullScreenNotification,
                 NSWindowDidExitFullScreenNotification,
             ]) {
            [[NSNotificationCenter defaultCenter] addObserverForName:name
                                                              object:nil
                                                               queue:[NSOperationQueue mainQueue]
                                                          usingBlock:^(NSNotification *note) {
                layoutNavBar();
                updateNavVisibility();
            }];
        }
    });
    updateNavVisibility();
}

// ---- 贴合：把窗口无边框地摆到主窗口预留的区域上 ----
//
// 画面仍由 QEMU 自己渲染，这里只改"外壳"：去掉标题栏与阴影，把 frame 精确设成
// 宿主算好的屏幕矩形；宿主说不需要显示时恢复原样式并收起窗口。
// 跨进程改不了别人的窗口，只能由注入到 QEMU 进程里的这份 dylib 动手。

static NSWindow *dockTargetWindow(void) {
    if (dockWindow != nil) return dockWindow;
    // QEMU 可能还有隐藏的辅助窗口；新版 emulator 还有一个「工具条」小窗口，
    // 也带标题栏，所以只在带标题栏的窗口里挑面积最大的那个当显示窗口。
    CGFloat bestArea = 0;
    for (NSWindow *candidate in NSApp.windows) {
        if (candidate.contentView == nil) continue;
        if ((candidate.styleMask & NSWindowStyleMaskTitled) == 0) continue;
        NSRect frame = candidate.frame;
        CGFloat area = frame.size.width * frame.size.height;
        if (dockWindow == nil || area > bestArea) {
            dockWindow = candidate;
            bestArea = area;
        }
    }
    return dockWindow;
}

// ---- 辅助窗口：贴合期间收起 QEMU 自己的工具条 ----
//
// 新版 emulator 把电源/音量/旋转这些按钮放进一个独立的小窗口，主画面被贴到
// 设置页之后它不会跟着走，会孤零零浮在画面旁边。这个窗口只在 QEMU 自己的
// 窗口单独显示时才有意义，而贴合的显示窗口离开页面就会收起，所以这里收起来
// 就不再放回；按「窄而高」认它，避免误伤错误对话框。

static NSMutableArray<NSWindow *> *hiddenAuxWindows = nil;

static BOOL isAuxiliaryWindow(NSWindow *window, NSWindow *host) {
    if (window == nil || window == host || !window.isVisible) return NO;
    if (window.contentView == nil) return NO;
    // Qt 的工具条窗口通常没有标题栏，只按「窄而高」认：对话框都是横向的。
    NSSize size = window.frame.size;
    return size.width < 120 && size.height > 120;
}

static void hideAuxiliaryWindows(NSWindow *host) {
    if (hiddenAuxWindows == nil) hiddenAuxWindows = [NSMutableArray array];
    for (NSWindow *window in NSApp.windows) {
        if (!isAuxiliaryWindow(window, host)) continue;
        if ([hiddenAuxWindows containsObject:window]) continue;
        [hiddenAuxWindows addObject:window];
        [window orderOut:nil];
    }
}

/// 工具条窗口可能比贴合指令晚创建：贴合刚开始的几秒里补几次。
static void scheduleAuxiliaryHide(void) {
    for (NSNumber *delay in @[@0.5, @1.5, @3.0]) {
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            if (dockVisible) hideAuxiliaryWindows(dockTargetWindow());
        });
    }
}

static void applyDockIfPossible(void) {
    NSWindow *window = dockTargetWindow();
    if (window == nil) return;

    if (dockKnown && !dockVisible) {
        if (dockApplied) {
            // 恢复成 QEMU 自己的窗口，免得之后某个流程需要它单独显示时没有标题栏。
            window.styleMask = dockSavedMask;
            window.hasShadow = YES;
            [window setFrame:dockSavedFrame display:YES];
            dockApplied = NO;
            layoutNavBar();
            updateNavVisibility();
        }
        [window orderOut:nil];
        return;
    }
    // 还没收到过任何指令：保持 QEMU 原本的样子。
    if (!dockVisible) return;
    if (dockFrame.size.width <= 0 || dockFrame.size.height <= 0) return;

    if (!dockApplied) {
        dockSavedMask = window.styleMask;
        dockSavedFrame = window.frame;
        dockApplied = YES;
        // 无边框之后红绿灯、标题栏都没了，窗口就剩一块画面。
        window.styleMask = NSWindowStyleMaskBorderless;
        window.hasShadow = NO;
        window.backgroundColor = NSColor.blackColor;
        // 标题栏那一层整个没了，导航键跟着收起来，免得浮在画面边上。
        if (navStack != nil) navStack.hidden = YES;
        // 工具条窗口可能比贴合指令晚一点才创建出来，补几次。
        scheduleAuxiliaryHide();
    }
    [window setFrame:dockFrame display:YES animate:NO];
    // orderFrontRegardless 不受"本应用是否激活"影响，宿主点回主窗口后画面仍在上面。
    if (dockRaise) [window orderFrontRegardless];
    // 工具条小窗口不会跟着主画面走，贴合时收起来。
    hideAuxiliaryWindows(window);
}

/// 宿主经分布式通知下发的贴合指令：屏幕坐标（左下角原点）与是否显示。
static void handleDock(NSDictionary *info) {
    dockKnown = YES;
    dockVisible = [info[@"visible"] boolValue];
    dockRaise = [info[@"raise"] boolValue];
    if (dockVisible) {
        dockFrame = NSMakeRect([info[@"x"] doubleValue],
                               [info[@"y"] doubleValue],
                               [info[@"width"] doubleValue],
                               [info[@"height"] doubleValue]);
    }
    applyDockIfPossible();
}

// ---- 双指手势：⌘ + 滚轮 / ⌘ + 拖动 / ⌘ + 单击 ----
// QEMU 的显示窗口是它自己的原生窗口，Flutter 收不到里面的鼠标事件，所以只能
// 在这里截获，把窗口坐标换算成客机像素后经分布式通知交给 app，由 Dart 通过
// QMP 的 input-send-event 注入两点触控。

static NSWindow *gestureWindow = nil;
static NSPoint gestureStart = {0, 0};
static double gestureAnchorX = 0;
static double gestureAnchorY = 0;

static double guestWidth(void) {
    return [envString("DS_GUEST_WIDTH", @"720") doubleValue];
}

static double guestHeight(void) {
    return [envString("DS_GUEST_HEIGHT", @"1520") doubleValue];
}

/// 窗口内坐标 → 客机像素。QEMU 按比例缩放并居中显示，先扣掉黑边再除以缩放比。
static BOOL guestPointForEvent(NSEvent *event, double *gx, double *gy) {
    NSView *view = event.window.contentView;
    if (view == nil) return NO;
    NSSize bounds = view.bounds.size;
    double width = guestWidth();
    double height = guestHeight();
    if (width <= 0 || height <= 0) return NO;

    double scale = MIN(bounds.width / width, bounds.height / height);
    if (scale <= 0) return NO;

    NSPoint point = [view convertPoint:event.locationInWindow fromView:nil];
    double x = (point.x - (bounds.width - width * scale) / 2) / scale;
    double y = (point.y - (bounds.height - height * scale) / 2) / scale;
    if (x < 0 || y < 0 || x > width || y > height) return NO;

    *gx = x;
    *gy = height - y; // 窗口 y 轴向上，客机 y 轴向下
    return YES;
}

static void postGesture(double x, double y, NSInteger direction) {
    [[NSDistributedNotificationCenter defaultCenter]
        postNotificationName:@"com.droidshell.gesture"
                      object:nil
                    userInfo:@{@"x": @(x), @"y": @(y), @"direction": @(direction)}
          deliverImmediately:YES];
}

static void installGestureMonitors(void) {
    // ⌘+滚轮：以光标为中心放大/缩小，向上滚为放大（与浏览器一致）。
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskScrollWheel
                                          handler:^NSEvent *(NSEvent *event) {
        if ((event.modifierFlags & NSEventModifierFlagCommand) == 0) return event;
        double x = 0, y = 0;
        if (!guestPointForEvent(event, &x, &y)) return event;
        postGesture(x, y, event.scrollingDeltaY >= 0 ? 1 : -1);
        return nil;
    }];

    // ⌘+拖动：按下时记住锚点，抬起时按上下拖动方向决定放大或缩小；
    // 只想缩一下时可以直接 ⌘+单击（不拖动），按一次捏合处理。
    // 拖动过程中的移动事件一并吞掉，避免光标同时带着 Android 指针跑。
    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDown
                                          handler:^NSEvent *(NSEvent *event) {
        if ((event.modifierFlags & NSEventModifierFlagCommand) == 0) return event;
        double x = 0, y = 0;
        if (!guestPointForEvent(event, &x, &y)) return event;
        gestureWindow = event.window;
        gestureStart = event.locationInWindow;
        gestureAnchorX = x;
        gestureAnchorY = y;
        return nil;
    }];

    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseDragged
                                          handler:^NSEvent *(NSEvent *event) {
        return gestureWindow != nil ? nil : event;
    }];

    [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskLeftMouseUp
                                          handler:^NSEvent *(NSEvent *event) {
        if (gestureWindow == nil) return event;
        double dy = event.locationInWindow.y - gestureStart.y;
        gestureWindow = nil;
        // 没有拖动（或距离过短）就当成一次捏合缩小，方便在桌面用 ⌘+单击 触发；
        // 有拖动则按方向放大/缩小。
        postGesture(gestureAnchorX, gestureAnchorY, fabs(dy) > 8 && dy > 0 ? 1 : -1);
        return nil;
    }];
}

// constructor：dylib 被 dyld 加载时立刻执行，此时 QEMU 自己的 main 还没开始跑，
// 所以能赶在它设置 activation policy 之前完成方法替换（swizzling）。
// 只替换这三处就够：setActivationPolicy: 决定 Dock 图标的有无，
// setTitle: 决定窗口标题，runModal 决定退出确认框的文案与图标。
__attribute__((constructor))
static void install(void) {
    Class app = objc_getClass("NSApplication");
    Method policy = app ? class_getInstanceMethod(app, @selector(setActivationPolicy:)) : NULL;
    if (policy != NULL) {
        originalSetActivationPolicy = method_getImplementation(policy);
        method_setImplementation(policy, (IMP)forceAccessory);
    }

    Method title = class_getInstanceMethod([NSWindow class], @selector(setTitle:));
    if (title != NULL) {
        originalSetTitle = method_getImplementation(title);
        method_setImplementation(title, (IMP)forceTitle);
    }

    Method runModal = class_getInstanceMethod([NSAlert class], @selector(runModal));
    if (runModal != NULL) {
        originalRunModal = method_getImplementation(runModal);
        method_setImplementation(runModal, (IMP)localizedRunModal);
    }

    // 窗口变成 key/main 时才真正出现在屏幕上；只监听这三个通知，
    // 足以覆盖 QEMU 首次显示窗口、切换全屏、以及应用启动完成这几种时刻。
    NSArray<NSNotificationName> *names = @[
        NSWindowDidBecomeKeyNotification,
        NSWindowDidBecomeMainNotification,
        NSApplicationDidFinishLaunchingNotification,
    ];
    for (NSNotificationName name in names) {
        [[NSNotificationCenter defaultCenter] addObserverForName:name object:nil queue:[NSOperationQueue mainQueue]
                                                      usingBlock:^(NSNotification *note) {
            if ([note.object isKindOfClass:[NSWindow class]]) {
                styleWindow(note.object);
            } else {
                styleAllWindows();
            }
        }];
    }

    // 工具条窗口在贴合期间又冒出来时也收掉。
    [[NSNotificationCenter defaultCenter] addObserverForName:NSWindowDidUpdateNotification
                                                      object:nil
                                                       queue:[NSOperationQueue mainQueue]
                                                  usingBlock:^(NSNotification *note) {
        if (!dockVisible) return;
        if ([note.object isKindOfClass:[NSWindow class]] && note.object != dockTargetWindow()) {
            hideAuxiliaryWindows(dockTargetWindow());
        }
    }];

    // QEMU 在启动过程中自己会设置 policy，可能晚于 constructor 抢回 regular。
    // 这里等它有了 run loop 之后（延时 2 秒）再强制改一次，并把已存在的窗口都上色。
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 2 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        styleAllWindows();
        // styleWindow 只会处理每个窗口一次，如果那一刻 contentView 还没挂到
        // 窗口上，导航键会装不上；这里再补一次（装过就会自己跳过）。
        for (NSWindow *window in NSApp.windows) installNavBar(window);
    });

    installGestureMonitors();

    // 宿主（HostBridge.swift）通过分布式通知下发贴合指令，这里只负责执行。
    [[NSDistributedNotificationCenter defaultCenter]
        addObserverForName:@"com.droidshell.dock"
                    object:nil
                     queue:[NSOperationQueue mainQueue]
                usingBlock:^(NSNotification *note) {
        handleDock(note.userInfo ?: @{});
    }];
}
