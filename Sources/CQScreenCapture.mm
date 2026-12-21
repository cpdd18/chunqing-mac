#import "CQScreenCapture.h"

#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import <os/log.h>

#include <atomic>

static os_log_t CQScreenLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.chunqing.mac", "screen");
    });
    return log;
}

static IMP gOriginalSetSharingType = NULL;
static std::atomic<bool> gBypassEnabled{false};

/// 截图遮罩先 setLevel:NSStatusWindowLevel 再 setSharingType:None。
/// 主窗口停在普通层级，防截图策略只改 sharingType。
static BOOL CQWindowIsCaptureOverlay(NSWindow *window) {
    return window.level >= NSStatusWindowLevel;
}

static void CQWindowSetSharingType(id self, SEL _cmd, NSWindowSharingType type) {
    if (gBypassEnabled.load(std::memory_order_relaxed) &&
        type == NSWindowSharingNone &&
        [self isKindOfClass:[NSWindow class]] &&
        !CQWindowIsCaptureOverlay((NSWindow *)self)) {
        type = NSWindowSharingReadOnly;
    }
    if (gOriginalSetSharingType) {
        ((void (*)(id, SEL, NSWindowSharingType))gOriginalSetSharingType)(self, _cmd, type);
    }
}

void CQScreenCaptureApplyVisibleWindows(void) {
    if (!gBypassEnabled.load(std::memory_order_relaxed)) return;
    for (NSWindow *window in [NSApp windows]) {
        if (CQWindowIsCaptureOverlay(window)) continue;
        if (window.sharingType != NSWindowSharingNone) continue;
        window.sharingType = NSWindowSharingReadOnly;
    }
}

static void CQScreenCaptureNoteWindow(NSNotification *note) {
    if (!gBypassEnabled.load(std::memory_order_relaxed)) return;
    NSWindow *window = note.object;
    if (![window isKindOfClass:[NSWindow class]]) return;
    if (CQWindowIsCaptureOverlay(window)) return;
    if ((window.occlusionState & NSWindowOcclusionStateVisible) == 0) return;
    if (window.sharingType != NSWindowSharingNone) return;
    window.sharingType = NSWindowSharingReadOnly;
}

void CQScreenCaptureInstall(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method method = class_getInstanceMethod([NSWindow class], @selector(setSharingType:));
        if (!method) {
            os_log_error(CQScreenLog(), "NSWindow setSharingType: missing");
            return;
        }
        gOriginalSetSharingType = method_setImplementation(method, (IMP)CQWindowSetSharingType);
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSWindowDidChangeOcclusionStateNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
                        CQScreenCaptureNoteWindow(note);
                    }];
        os_log_info(CQScreenLog(), "screen-capture bypass hook installed");
    });
}

void CQScreenCaptureSetBypassEnabled(BOOL enabled) {
    gBypassEnabled.store(enabled, std::memory_order_relaxed);
    if (!enabled) {
        os_log_info(CQScreenLog(), "screen-capture bypass enabled=0");
        return;
    }
    if ([NSThread isMainThread]) {
        CQScreenCaptureApplyVisibleWindows();
    } else {
        dispatch_async(dispatch_get_main_queue(), ^{
            CQScreenCaptureApplyVisibleWindows();
        });
    }
    os_log_info(CQScreenLog(), "screen-capture bypass enabled=1");
}

BOOL CQScreenCaptureIsBypassEnabled(void) {
    return gBypassEnabled.load(std::memory_order_relaxed);
}
