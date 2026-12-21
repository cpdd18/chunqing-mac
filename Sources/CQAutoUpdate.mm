#import "CQAutoUpdate.h"

#import <objc/runtime.h>
#import <objc/message.h>
#import <os/log.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>

#include <atomic>

static os_log_t CQUpdateLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.chunqing.mac", "update");
    });
    return log;
}

static NSString *const kSparkleAutomaticChecks = @"SUEnableAutomaticChecks";
static NSString *const kSparkleAutomaticDownload = @"SUAutomaticallyUpdate";
static NSString *const kSparkleBackupPresent = @"ChunqingSparkleBackupPresent";
static NSString *const kSparkleChecksBackup = @"ChunqingSparkleChecksBackup";
static NSString *const kSparkleDownloadBackup = @"ChunqingSparkleDownloadBackup";

static std::atomic<bool> gBlocked{false};
static bool gHooksReady = false;
static __weak id gUpdater = nil;

static IMP gSPUBackground = NULL;
static IMP gSUBackground = NULL;
static IMP gSPUTimer = NULL;
static IMP gSPUChecks = NULL;
static IMP gSUChecks = NULL;
static IMP gSPUSetChecks = NULL;
static IMP gSUSetChecks = NULL;
static IMP gSPUDownloads = NULL;
static IMP gSUDownloads = NULL;
static IMP gSPUSetDownloads = NULL;
static IMP gSUSetDownloads = NULL;
static IMP gSPUStart = NULL;
static IMP gSUInstall = NULL;
static IMP gControllerStart = NULL;
static IMP gSPUManual = NULL;
static IMP gSUManual = NULL;
static IMP gControllerManual = NULL;
static IMP gSPUManualArg = NULL;
static IMP gSUManualArg = NULL;
static IMP gControllerManualArg = NULL;

static BOOL CQBlocked(void) {
    return gBlocked.load(std::memory_order_relaxed);
}

static void CQRemember(id object) {
    if (!object) return;
    Class updaterClass = NSClassFromString(@"SPUUpdater");
    if (updaterClass && [object isKindOfClass:updaterClass]) {
        gUpdater = object;
    }
}

static BOOL CQIsLegacyUpdater(id object) {
    Class legacy = NSClassFromString(@"SUUpdater");
    return legacy && [object isKindOfClass:legacy];
}

static void CQHook(Class cls, SEL sel, IMP replacement, IMP *slot) {
    if (!cls || !sel || !slot || *slot) return;
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) {
        os_log_error(CQUpdateLog(), "missing %{public}s %{public}s",
                     class_getName(cls), sel_getName(sel));
        return;
    }
    *slot = method_setImplementation(method, replacement);
}

/// SUUpdater 和控制器不一定有 checkForUpdates。缺了就跳过，不打错误日志。
static void CQHookOptional(Class cls, SEL sel, IMP replacement, IMP *slot) {
    if (!cls || !sel || !slot || *slot) return;
    Method method = class_getInstanceMethod(cls, sel);
    if (!method) return;
    *slot = method_setImplementation(method, replacement);
}

static BOOL CQIsController(id object) {
    Class controller = NSClassFromString(@"SPUStandardUpdaterController");
    return controller && [object isKindOfClass:controller];
}

static void CQManual(id self, SEL _cmd) {
    CQRemember(self);
    if (CQBlocked()) {
        os_log_info(CQUpdateLog(), "manual update check blocked");
        return;
    }
    IMP original = CQIsLegacyUpdater(self) ? gSUManual
        : (CQIsController(self) ? gControllerManual : gSPUManual);
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static void CQManualArg(id self, SEL _cmd, id sender) {
    CQRemember(self);
    if (CQBlocked()) {
        os_log_info(CQUpdateLog(), "manual update check blocked");
        return;
    }
    IMP original = CQIsLegacyUpdater(self) ? gSUManualArg
        : (CQIsController(self) ? gControllerManualArg : gSPUManualArg);
    if (original) ((void (*)(id, SEL, id))original)(self, _cmd, sender);
}

static void CQBackground(id self, SEL _cmd) {
    CQRemember(self);
    if (CQBlocked()) return;
    IMP original = CQIsLegacyUpdater(self) ? gSUBackground : gSPUBackground;
    if (original) ((void (*)(id, SEL))original)(self, _cmd);
}

static void CQTimer(id self, SEL _cmd) {
    CQRemember(self);
    if (CQBlocked()) return;
    if (gSPUTimer) ((void (*)(id, SEL))gSPUTimer)(self, _cmd);
}

static BOOL CQChecks(id self, SEL _cmd) {
    CQRemember(self);
    if (CQBlocked()) return NO;
    IMP original = CQIsLegacyUpdater(self) ? gSUChecks : gSPUChecks;
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static void CQSetChecks(id self, SEL _cmd, BOOL value) {
    CQRemember(self);
    if (CQBlocked()) value = NO;
    IMP original = CQIsLegacyUpdater(self) ? gSUSetChecks : gSPUSetChecks;
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, value);
}

static BOOL CQDownloads(id self, SEL _cmd) {
    CQRemember(self);
    if (CQBlocked()) return NO;
    IMP original = CQIsLegacyUpdater(self) ? gSUDownloads : gSPUDownloads;
    if (!original) return NO;
    return ((BOOL (*)(id, SEL))original)(self, _cmd);
}

static void CQSetDownloads(id self, SEL _cmd, BOOL value) {
    CQRemember(self);
    if (CQBlocked()) value = NO;
    IMP original = CQIsLegacyUpdater(self) ? gSUSetDownloads : gSPUSetDownloads;
    if (original) ((void (*)(id, SEL, BOOL))original)(self, _cmd, value);
}

static void CQSendVoid(id target, SEL sel) {
    if (!target || !sel || ![target respondsToSelector:sel]) return;
    ((void (*)(id, SEL))objc_msgSend)(target, sel);
}

static void CQSendBool(id target, SEL sel, BOOL value) {
    if (!target || !sel || ![target respondsToSelector:sel]) return;
    ((void (*)(id, SEL, BOOL))objc_msgSend)(target, sel, value);
}

static id CQSendId(id target, SEL sel) {
    if (!target || !sel || ![target respondsToSelector:sel]) return nil;
    return ((id (*)(id, SEL))objc_msgSend)(target, sel);
}

static void CQCancelCycle(id updater) {
    CQSendVoid(updater, @selector(cancelNextUpdateCycle));
}

static void CQPushOff(id updater) {
    if (!updater) return;
    CQRemember(updater);
    CQSendBool(updater, @selector(setAutomaticallyChecksForUpdates:), NO);
    CQSendBool(updater, @selector(setAutomaticallyDownloadsUpdates:), NO);
    CQCancelCycle(updater);
}

static BOOL CQStart(id self, SEL _cmd, NSError **error) {
    CQRemember(self);
    if (CQBlocked()) CQPushOff(self);
    BOOL ok = YES;
    if (gSPUStart) ok = ((BOOL (*)(id, SEL, NSError **))gSPUStart)(self, _cmd, error);
    if (CQBlocked()) CQPushOff(self);
    return ok;
}

static void CQInstallIfAvailable(id self, SEL _cmd) {
    CQRemember(self);
    if (CQBlocked()) return;
    if (gSUInstall) ((void (*)(id, SEL))gSUInstall)(self, _cmd);
}

static void CQControllerStart(id self, SEL _cmd) {
    id updater = CQSendId(self, @selector(updater));
    if (CQBlocked()) CQPushOff(updater);
    if (gControllerStart) ((void (*)(id, SEL))gControllerStart)(self, _cmd);
    updater = CQSendId(self, @selector(updater));
    CQRemember(updater);
    if (CQBlocked()) CQPushOff(updater);
}

static void CQBackupSparkleDefaults(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if ([defaults objectForKey:kSparkleBackupPresent]) return;
    id checks = [defaults objectForKey:kSparkleAutomaticChecks];
    id downloads = [defaults objectForKey:kSparkleAutomaticDownload];
    [defaults setBool:YES forKey:kSparkleBackupPresent];
    if (checks) [defaults setObject:checks forKey:kSparkleChecksBackup];
    else [defaults removeObjectForKey:kSparkleChecksBackup];
    if (downloads) [defaults setObject:downloads forKey:kSparkleDownloadBackup];
    else [defaults removeObjectForKey:kSparkleDownloadBackup];
}

static void CQRestoreSparkleDefaults(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (![defaults objectForKey:kSparkleBackupPresent]) return;
    id checks = [defaults objectForKey:kSparkleChecksBackup];
    id downloads = [defaults objectForKey:kSparkleDownloadBackup];
    if (checks) [defaults setObject:checks forKey:kSparkleAutomaticChecks];
    else [defaults removeObjectForKey:kSparkleAutomaticChecks];
    if (downloads) [defaults setObject:downloads forKey:kSparkleAutomaticDownload];
    else [defaults removeObjectForKey:kSparkleAutomaticDownload];
    [defaults removeObjectForKey:kSparkleChecksBackup];
    [defaults removeObjectForKey:kSparkleDownloadBackup];
    [defaults removeObjectForKey:kSparkleBackupPresent];
}

static void CQWriteBlockedDefaults(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults setBool:NO forKey:kSparkleAutomaticChecks];
    [defaults setBool:NO forKey:kSparkleAutomaticDownload];
}

static void CQInstallHooksNow(void) {
    if (gHooksReady) return;
    Class updater = NSClassFromString(@"SPUUpdater");
    if (!updater) return;

    SEL background = @selector(checkForUpdatesInBackground);
    SEL timer = @selector(updaterTimerDidFire);
    SEL checks = @selector(automaticallyChecksForUpdates);
    SEL setChecks = @selector(setAutomaticallyChecksForUpdates:);
    SEL downloads = @selector(automaticallyDownloadsUpdates);
    SEL setDownloads = @selector(setAutomaticallyDownloadsUpdates:);
    SEL start = @selector(startUpdater:);
    SEL install = @selector(installUpdatesIfAvailable);
    SEL controllerStart = @selector(startUpdater);

    CQHook(updater, background, (IMP)CQBackground, &gSPUBackground);
    CQHook(updater, timer, (IMP)CQTimer, &gSPUTimer);
    CQHook(updater, checks, (IMP)CQChecks, &gSPUChecks);
    CQHook(updater, setChecks, (IMP)CQSetChecks, &gSPUSetChecks);
    CQHook(updater, downloads, (IMP)CQDownloads, &gSPUDownloads);
    CQHook(updater, setDownloads, (IMP)CQSetDownloads, &gSPUSetDownloads);
    CQHook(updater, start, (IMP)CQStart, &gSPUStart);

    Class legacy = NSClassFromString(@"SUUpdater");
    CQHook(legacy, background, (IMP)CQBackground, &gSUBackground);
    CQHook(legacy, checks, (IMP)CQChecks, &gSUChecks);
    CQHook(legacy, setChecks, (IMP)CQSetChecks, &gSUSetChecks);
    CQHook(legacy, downloads, (IMP)CQDownloads, &gSUDownloads);
    CQHook(legacy, setDownloads, (IMP)CQSetDownloads, &gSUSetDownloads);
    CQHook(legacy, install, (IMP)CQInstallIfAvailable, &gSUInstall);

    Class controller = NSClassFromString(@"SPUStandardUpdaterController");
    CQHook(controller, controllerStart, (IMP)CQControllerStart, &gControllerStart);

    SEL manual = @selector(checkForUpdates);
    SEL manualArg = @selector(checkForUpdates:);
    CQHookOptional(updater, manual, (IMP)CQManual, &gSPUManual);
    CQHookOptional(updater, manualArg, (IMP)CQManualArg, &gSPUManualArg);
    CQHookOptional(legacy, manual, (IMP)CQManual, &gSUManual);
    CQHookOptional(legacy, manualArg, (IMP)CQManualArg, &gSUManualArg);
    CQHookOptional(controller, manual, (IMP)CQManual, &gControllerManual);
    CQHookOptional(controller, manualArg, (IMP)CQManualArg, &gControllerManualArg);

    gHooksReady = YES;
    os_log_info(CQUpdateLog(), "sparkle auto-update hooks installed");
}

static void CQOnImage(const struct mach_header *header, intptr_t slide) {
    (void)slide;
    Dl_info info;
    if (dladdr(header, &info) && info.dli_fname && !strstr(info.dli_fname, "Sparkle")) return;
    dispatch_async(dispatch_get_main_queue(), ^{
        CQInstallHooksNow();
        if (CQBlocked()) CQAutoUpdateApply();
    });
}

void CQAutoUpdateInstall(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        CQInstallHooksNow();
        _dyld_register_func_for_add_image(CQOnImage);
    });
}

static void CQResumeUpdater(void) {
    CQSendVoid(gUpdater, @selector(resetUpdateCycle));
}

void CQAutoUpdateSetEnabled(BOOL enabled) {
    gBlocked.store(enabled, std::memory_order_relaxed);
    if (enabled) {
        CQBackupSparkleDefaults();
        CQWriteBlockedDefaults();
        CQPushOff(gUpdater);
        os_log_info(CQUpdateLog(), "auto-update blocked=1");
        return;
    }
    CQRestoreSparkleDefaults();
    CQResumeUpdater();
    os_log_info(CQUpdateLog(), "auto-update blocked=0");
}

BOOL CQAutoUpdateIsEnabled(void) {
    return CQBlocked();
}

void CQAutoUpdateApply(void) {
    CQInstallHooksNow();
    if (!CQBlocked()) return;
    CQBackupSparkleDefaults();
    CQWriteBlockedDefaults();
    CQPushOff(gUpdater);
}
