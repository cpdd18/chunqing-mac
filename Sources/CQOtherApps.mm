#import "CQOtherApps.h"

#import <AppKit/AppKit.h>

NSString *const CQOtherAppsErrorDomain = @"com.chunqing.mac.other-apps";
static NSString *const kCQOtherAppsHostBundleIdentifier = @"com.chunqing.mac.sharehost";
static NSString *const kCQOtherAppsSyncURL = @"chunqing-share://sync";
static NSString *gCQOtherAppsLastSignature = nil;

static const CQOtherAppSpec kCQOtherAppSpecs[] = {
    {@"codex", @"Codex", @"com.openai.codex", @"ChatGPT"},
    {@"grok-bot", @"Grok Bot", @"com.anysphere.sand", @"Grok Bot"},
    {@"kimi", @"Kimi", @"com.moonshot.kimichat", @"Kimi"},
    {@"amp", @"Amp", @"com.ampcode.amp.macos", @"Amp"},
    {@"muse", @"Muse", @"com.facebook.hatch", @"Muse"},
    {@"qoder", @"Qoder", @"com.qoder.app", @"Qoder"},
    {@"qoder-cn", @"Qoder CN", @"com.qodercn.app", @"Qoder CN"},
    {@"zcode", @"ZCode", @"dev.zcode.app", @"ZCode"},
    // WorkBuddy 官方共享扩展已经出现在微信「其他应用」里，这里不再登记。
    {@"workbuddy-ai", @"WorkBuddy AI", @"com.workbuddy.workbuddy-ai", @"WorkBuddy AI"},
    {@"doubao-work", @"豆包工作", @"com.bot.neotix.doubao", @"豆包"},
};

const CQOtherAppSpec *CQOtherAppSpecs(NSUInteger *count) {
    if (count) *count = sizeof(kCQOtherAppSpecs) / sizeof(kCQOtherAppSpecs[0]);
    return kCQOtherAppSpecs;
}

const CQOtherAppSpec *CQOtherAppSpecForIdentifier(NSString *identifier) {
    if (identifier.length == 0) return NULL;
    NSUInteger count = 0;
    const CQOtherAppSpec *specs = CQOtherAppSpecs(&count);
    for (NSUInteger index = 0; index < count; ++index) {
        if ([specs[index].identifier isEqualToString:identifier]) return &specs[index];
    }
    return NULL;
}

/// 插件跑在微信沙盒里。NSHomeDirectory 就是容器的 Data 目录，宿主从外面读这份文件。
static NSURL *CQOtherAppsSelectionURL(void) {
    NSString *directory = [NSHomeDirectory()
        stringByAppendingPathComponent:@"Library/Application Support/Chunqing"];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"other-apps.plist"]];
}

static NSMutableDictionary<NSString *, id> *CQOtherAppsSelection(void) {
    NSDictionary *stored = [NSDictionary dictionaryWithContentsOfURL:CQOtherAppsSelectionURL()];
    NSMutableDictionary<NSString *, id> *selection = [stored isKindOfClass:[NSDictionary class]]
        ? [stored mutableCopy] : [NSMutableDictionary dictionary];
    // 早期「Qoder」这一行实际指向 Qoder CN。拆成两行后，原来的勾选继续交给 Qoder CN。
    BOOL migrated = NO;
    if (selection[@"qoder-cn"] == nil && [selection[@"qoder"] boolValue]) {
        selection[@"qoder-cn"] = @YES;
        selection[@"qoder"] = @NO;
        migrated = YES;
    }
    // 官方入口已经会打开 WorkBuddy。去掉这一行后，旧勾选不再参与登记。
    if (selection[@"workbuddy"] != nil) {
        [selection removeObjectForKey:@"workbuddy"];
        migrated = YES;
    }
    if (migrated) {
        [selection writeToURL:CQOtherAppsSelectionURL() atomically:YES];
    }
    return selection;
}

NSURL *CQOtherAppApplicationURL(const CQOtherAppSpec *spec) {
    if (!spec) return nil;
    NSURL *applicationURL = [[NSWorkspace sharedWorkspace]
        URLForApplicationWithBundleIdentifier:spec->bundleIdentifier];
    if (applicationURL) return applicationURL;

    // Muse 的 Mac 客户端和 App Store 版本可能使用不同 bundle id；按标准安装名兜底。
    NSString *fileName = [spec->applicationName stringByAppendingPathExtension:@"app"];
    if (fileName.length == 0) return nil;
    NSURL *candidate = [NSURL fileURLWithPath:
        [@"/Applications" stringByAppendingPathComponent:fileName]];
    return [[NSBundle bundleWithURL:candidate] bundleIdentifier] ? candidate : nil;
}

BOOL CQOtherAppIsInstalled(const CQOtherAppSpec *spec) {
    return CQOtherAppApplicationURL(spec) != nil;
}

BOOL CQOtherAppEnabled(const CQOtherAppSpec *spec) {
    if (!spec) return NO;
    return [CQOtherAppsSelection()[spec->identifier] boolValue];
}

void CQOtherAppSetEnabled(const CQOtherAppSpec *spec, BOOL enabled) {
    if (!spec) return;
    NSMutableDictionary<NSString *, id> *selection = CQOtherAppsSelection();
    selection[spec->identifier] = @(enabled);
    [selection writeToURL:CQOtherAppsSelectionURL() atomically:YES];
}

BOOL CQOtherAppsHostInstalled(void) {
    return [[NSWorkspace sharedWorkspace]
               URLForApplicationWithBundleIdentifier:kCQOtherAppsHostBundleIdentifier] != nil;
}

static NSString *CQOtherAppsSelectionSignature(void) {
    NSMutableString *signature = [NSMutableString string];
    NSUInteger count = 0;
    const CQOtherAppSpec *specs = CQOtherAppSpecs(&count);
    for (NSUInteger index = 0; index < count; ++index) {
        [signature appendFormat:@"%@=%d/%d;",
            specs[index].identifier,
            CQOtherAppEnabled(&specs[index]) ? 1 : 0,
            CQOtherAppIsInstalled(&specs[index]) ? 1 : 0];
    }
    [signature appendFormat:@"host=%d", CQOtherAppsHostInstalled() ? 1 : 0];
    return signature;
}

static NSString *CQOtherAppsStatusMessage(void) {
    NSURL *url = [[CQOtherAppsSelectionURL() URLByDeletingLastPathComponent]
        URLByAppendingPathComponent:@"share-status.plist"];
    NSDictionary *status = [NSDictionary dictionaryWithContentsOfURL:url];
    NSString *message = [status[@"message"] isKindOfClass:[NSString class]] ? status[@"message"] : nil;
    return message.length ? message : nil;
}

NSString *CQOtherAppTooltip(const CQOtherAppSpec *spec) {
    if (!spec) return @"";
    if (!CQOtherAppIsInstalled(spec)) {
        return [NSString stringWithFormat:@"这台 Mac 上没有找到「%@」。装好后再勾选。",
            spec->applicationName];
    }
    if (!CQOtherAppsHostInstalled()) {
        return @"其他应用扩展还没安装。请重新覆盖安装纯情助手。";
    }
    NSString *status = CQOtherAppsStatusMessage();
    NSString *base = [NSString stringWithFormat:
        @"勾选后出现在微信「其他应用」里。转发聊天记录时，压缩包会交给%@。",
        spec->title];
    if ([spec->title isEqualToString:spec->applicationName]) return status.length
        ? [NSString stringWithFormat:@"%@\n%@", base, status] : base;
    base = [NSString stringWithFormat:
        @"勾选后出现在微信「其他应用」里。转发聊天记录时，压缩包会交给%@（%@）。",
        spec->title, spec->applicationName];
    return status.length ? [NSString stringWithFormat:@"%@\n%@", base, status] : base;
}

static NSError *CQOtherAppsError(NSString *message) {
    return [NSError errorWithDomain:CQOtherAppsErrorDomain
                                code:1
                            userInfo:@{NSLocalizedDescriptionKey : message ?: @""}];
}

BOOL CQOtherAppsRequestSyncIfSelectionChanged(NSError **error) {
    NSString *signature = CQOtherAppsSelectionSignature();
    if ([signature isEqualToString:gCQOtherAppsLastSignature]) {
        if (error) *error = nil;
        return YES;
    }
    gCQOtherAppsLastSignature = signature;
    if (!CQOtherAppsHostInstalled()) {
        if (error) *error = CQOtherAppsError(@"其他应用扩展还没安装。请重新覆盖安装纯情助手。");
        return NO;
    }
    NSMutableArray<NSString *> *enabled = [NSMutableArray array];
    NSUInteger count = 0;
    const CQOtherAppSpec *specs = CQOtherAppSpecs(&count);
    for (NSUInteger index = 0; index < count; ++index) {
        if (CQOtherAppEnabled(&specs[index])) [enabled addObject:specs[index].identifier];
    }
    NSString *encoded = [[enabled componentsJoinedByString:@","]
        stringByAddingPercentEncodingWithAllowedCharacters:[NSCharacterSet URLQueryAllowedCharacterSet]];
    NSString *absolute = [NSString stringWithFormat:@"%@?on=%@", kCQOtherAppsSyncURL, encoded ?: @""];
    NSURL *url = [NSURL URLWithString:absolute];
    if (!url) {
        if (error) *error = CQOtherAppsError(@"无法打开其他应用扩展。");
        return NO;
    }
    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
    configuration.activates = NO;
    configuration.addsToRecentItems = NO;
    [[NSWorkspace sharedWorkspace] openURL:url
                             configuration:configuration
                         completionHandler:^(NSRunningApplication *application, NSError *openError) {
        (void)application;
        (void)openError;
    }];
    if (error) *error = nil;
    return YES;
}
