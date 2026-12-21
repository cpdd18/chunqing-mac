#import "../Sources/CQOtherApps.h"

#import <AppKit/AppKit.h>
#import <ApplicationServices/ApplicationServices.h>

static NSString *const kCQShareGeneratorVersion = @"3";
static NSString *const kCQSharePluginkit = @"/usr/bin/pluginkit";
static NSString *const kCQShareLsregister =
    @"/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister";

static BOOL gHasEnabledList = NO;
static NSString *gEnabledList = nil;
static BOOL gWantsDeliver = NO;
static NSMutableArray<NSURL *> *gOpenedFiles = nil;

static NSString *CQShareSupportDirectory(void) {
    return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Chunqing"];
}

static NSString *CQShareEntriesDirectory(void) {
    return [CQShareSupportDirectory() stringByAppendingPathComponent:@"Share Entries"];
}

static NSString *CQShareRelayDirectory(void) {
    return [CQShareSupportDirectory() stringByAppendingPathComponent:@"Relay"];
}

static void CQShareLog(NSString *message) {
    if (message.length == 0) return;
    NSString *directory = CQShareSupportDirectory();
    [[NSFileManager defaultManager] createDirectoryAtPath:directory
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    NSString *line = [NSString stringWithFormat:@"%@ %@\n", [NSDate date], message];
    NSString *path = [directory stringByAppendingPathComponent:@"share.log"];
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) {
        [line writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
        return;
    }
    [handle seekToEndOfFile];
    [handle writeData:[line dataUsingEncoding:NSUTF8StringEncoding]];
    [handle closeFile];
}

static void CQShareWriteStatus(NSString *message) {
    NSString *directory = CQShareSupportDirectory();
    [[NSFileManager defaultManager] createDirectoryAtPath:directory
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"share-status.plist"]];
    if (message.length == 0) {
        [[NSFileManager defaultManager] removeItemAtURL:url error:nil];
        return;
    }
    [@{@"message" : message} writeToURL:url atomically:YES];
}

static void CQShareNotify(NSString *message) {
    if (message.length == 0) return;
    NSString *escaped = [message stringByReplacingOccurrencesOfString:@"\\" withString:@"\\\\"];
    escaped = [escaped stringByReplacingOccurrencesOfString:@"\"" withString:@"\\\""];
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = @"/usr/bin/osascript";
    task.arguments = @[@"-e",
        [NSString stringWithFormat:@"display notification \"%@\" with title \"纯情助手\"", escaped]];
    @try {
        [task launch];
    } @catch (NSException *exception) {
        CQShareLog(exception.reason);
    }
}

static NSString *CQShareRun(NSString *launchPath, NSArray<NSString *> *arguments, int *status) {
    NSTask *task = [[NSTask alloc] init];
    task.launchPath = launchPath;
    task.arguments = arguments ?: @[];
    NSPipe *pipe = [NSPipe pipe];
    task.standardOutput = pipe;
    task.standardError = pipe;
    @try {
        [task launch];
        [task waitUntilExit];
    } @catch (NSException *exception) {
        if (status) *status = 1;
        return exception.reason ?: @"命令没有启动";
    }
    if (status) *status = task.terminationStatus;
    NSData *data = [pipe.fileHandleForReading readDataToEndOfFile];
    return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
}

static NSString *CQShareIconSource(NSURL *applicationURL) {
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfURL:
        [applicationURL URLByAppendingPathComponent:@"Contents/Info.plist"]];
    NSString *iconFile = [info[@"CFBundleIconFile"] isKindOfClass:[NSString class]] ? info[@"CFBundleIconFile"] : nil;
    if (iconFile.length > 0 && iconFile.pathExtension.length == 0) {
        iconFile = [iconFile stringByAppendingPathExtension:@"icns"];
    }
    NSString *resources = [applicationURL.path stringByAppendingPathComponent:@"Contents/Resources"];
    if (iconFile.length > 0) {
        NSString *candidate = [resources stringByAppendingPathComponent:iconFile];
        if ([[NSFileManager defaultManager] fileExistsAtPath:candidate]) return candidate;
    }
    NSArray<NSString *> *names = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:resources error:nil];
    for (NSString *name in names) {
        if ([name.pathExtension.lowercaseString isEqualToString:@"icns"]) {
            return [resources stringByAppendingPathComponent:name];
        }
    }
    return nil;
}

static BOOL CQShareWriteIcon(NSURL *applicationURL, NSURL *destination, NSError **error) {
    NSString *existing = CQShareIconSource(applicationURL);
    if (existing.length > 0) {
        return [[NSFileManager defaultManager] copyItemAtPath:existing toPath:destination.path error:error];
    }
    NSImage *icon = [[NSWorkspace sharedWorkspace] iconForFile:applicationURL.path];
    if (!icon) {
        if (error) *error = [NSError errorWithDomain:@"com.chunqing.mac.other-apps" code:10 userInfo:@{
            NSLocalizedDescriptionKey : @"没有拿到应用图标。"
        }];
        return NO;
    }
    NSString *png = [NSTemporaryDirectory() stringByAppendingPathComponent:
        [NSString stringWithFormat:@"chunqing-icon-%@.tiff", NSUUID.UUID.UUIDString]];
    NSData *tiff = [icon TIFFRepresentation];
    if (![tiff writeToFile:png atomically:YES]) return NO;
    int status = 0;
    CQShareRun(@"/usr/bin/sips", @[@"-s", @"format", @"icns", png, @"--out", destination.path], &status);
    [[NSFileManager defaultManager] removeItemAtPath:png error:nil];
    return status == 0 && [[NSFileManager defaultManager] fileExistsAtPath:destination.path];
}

static NSDictionary *CQShareExtensionInfo(const CQOtherAppSpec *spec,
                                           NSString *appexIdentifier,
                                           NSString *targetBundleIdentifier) {
    NSString *rule =
        @"SUBQUERY (\n"
        @"                extensionItems,\n"
        @"                $extensionItem,\n"
        @"                SUBQUERY (\n"
        @"                    $extensionItem.attachments,\n"
        @"                    $attachment,\n"
        @"                    ANY $attachment.registeredTypeIdentifiers UTI-CONFORMS-TO \"public.zip-archive\"\n"
        @"                ).@count == 1\n"
        @"            ).@count == 1";
    return @{
        @"CFBundleDevelopmentRegion" : @"zh-Hans",
        @"CFBundleDisplayName" : spec->title,
        @"CFBundleExecutable" : @"ChunqingShare",
        @"CFBundleIdentifier" : appexIdentifier,
        @"CFBundleInfoDictionaryVersion" : @"6.0",
        @"CFBundleName" : spec->title,
        @"CFBundlePackageType" : @"XPC!",
        @"CFBundleShortVersionString" : @"1.0",
        @"CFBundleVersion" : @"1",
        @"LSMinimumSystemVersion" : @"12.0",
        @"CQTargetBundleIdentifier" : targetBundleIdentifier,
        @"CQTargetDisplayName" : spec->title,
        @"NSExtension" : @{
            @"NSExtensionAttributes" : @{@"NSExtensionActivationRule" : rule},
            @"NSExtensionPointIdentifier" : @"com.apple.share-services",
            @"NSExtensionPrincipalClass" : @"CQShareViewController",
        },
    };
}

static NSDictionary *CQShareHostInfo(const CQOtherAppSpec *spec,
                                      NSString *hostIdentifier,
                                      NSString *targetBundleIdentifier) {
    return @{
        @"CFBundleDevelopmentRegion" : @"zh-Hans",
        @"CFBundleDisplayName" : spec->title,
        @"CFBundleExecutable" : @"ChunqingShareHost",
        @"CFBundleIconFile" : @"AppIcon",
        @"CFBundleIdentifier" : hostIdentifier,
        @"CFBundleInfoDictionaryVersion" : @"6.0",
        @"CFBundleName" : spec->title,
        @"CFBundlePackageType" : @"APPL",
        @"CFBundleShortVersionString" : @"1.0",
        @"CFBundleVersion" : @"1",
        @"LSMinimumSystemVersion" : @"12.0",
        @"LSUIElement" : @YES,
        @"NSHighResolutionCapable" : @YES,
        @"CQTargetBundleIdentifier" : targetBundleIdentifier ?: @"",
        @"CQTargetDisplayName" : spec->title,
    };
}

static BOOL CQShareElected(NSString *appexIdentifier) {
    int status = 0;
    NSString *output = CQShareRun(kCQSharePluginkit, @[@"-m", @"-i", appexIdentifier], &status);
    for (NSString *line in [output componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]]) {
        if ([line containsString:appexIdentifier] && [line hasPrefix:@"+"]) return YES;
    }
    return NO;
}

static void CQShareRemoveEntry(NSString *appPath) {
    NSString *appex = [appPath stringByAppendingPathComponent:@"Contents/PlugIns/ChunqingShare.appex"];
    if ([[NSFileManager defaultManager] fileExistsAtPath:appex]) {
        int status = 0;
        CQShareRun(kCQSharePluginkit, @[@"-r", appex], &status);
    }
    int status = 0;
    CQShareRun(kCQShareLsregister, @[@"-u", appPath], &status);
    [[NSFileManager defaultManager] removeItemAtPath:appPath error:nil];
}

static NSString *CQShareStamp(const CQOtherAppSpec *spec,
                               NSString *templatePath,
                               NSString *targetBundleIdentifier) {
    NSFileManager *files = [NSFileManager defaultManager];
    NSDictionary *attributes = [files attributesOfItemAtPath:templatePath error:nil];
    NSDictionary *hostAttributes = [files attributesOfItemAtPath:[NSBundle.mainBundle executablePath] error:nil];
    return [NSString stringWithFormat:@"%@|%@|%@|%@|%@|%@",
        kCQShareGeneratorVersion, spec->identifier, spec->title, targetBundleIdentifier,
        attributes[NSFileModificationDate] ?: @0,
        hostAttributes[NSFileModificationDate] ?: @0];
}

static BOOL CQShareInstall(const CQOtherAppSpec *spec, NSString **errorMessage) {
    NSBundle *host = [NSBundle mainBundle];
    NSString *templateAppex = [host.bundlePath stringByAppendingPathComponent:
        @"Contents/Helpers/ChunqingShare.appex"];
    NSString *templateBinary = [templateAppex stringByAppendingPathComponent:@"Contents/MacOS/ChunqingShare"];
    NSString *stub = [host.bundlePath stringByAppendingPathComponent:@"Contents/Helpers/ChunqingShareHost"];
    // 微信选中「其他应用」时打开的是外层 App，不再保证会跑里面的扩展。
    // 外层可执行文件必须能接手压缩包。空壳 main 直接 return 会把这次转发丢掉。
    NSString *hostBinary = [NSBundle.mainBundle executablePath];
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:hostBinary]) hostBinary = stub;
    NSString *entitlements = [host.bundlePath stringByAppendingPathComponent:@"Contents/Resources/Share.entitlements"];
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:templateBinary] ||
        ![[NSFileManager defaultManager] isExecutableFileAtPath:hostBinary]) {
        if (errorMessage) *errorMessage = @"其他应用扩展缺少入口文件，请重新覆盖安装。";
        return NO;
    }
    NSURL *targetApp = CQOtherAppApplicationURL(spec);
    NSString *targetBundleIdentifier = targetApp
        ? [[NSBundle bundleWithURL:targetApp] bundleIdentifier] : nil;
    if (!targetApp || targetBundleIdentifier.length == 0) {
        if (errorMessage) *errorMessage = [NSString stringWithFormat:@"没有找到 %@。", spec->applicationName];
        return NO;
    }
    NSString *hostIdentifier = [@"com.chunqing.mac.entry." stringByAppendingString:spec->identifier];
    NSString *appexIdentifier = [@"com.chunqing.mac.share." stringByAppendingString:spec->identifier];
    NSString *entries = CQShareEntriesDirectory();
    [[NSFileManager defaultManager] createDirectoryAtPath:entries
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    NSString *destination = [entries stringByAppendingPathComponent:
        [spec->identifier stringByAppendingPathExtension:@"app"]];
    NSString *stamp = CQShareStamp(spec, templateBinary, targetBundleIdentifier);
    NSString *stampPath = [destination stringByAppendingPathComponent:@"Contents/Resources/stamp.txt"];
    NSString *currentStamp = [NSString stringWithContentsOfFile:stampPath encoding:NSUTF8StringEncoding error:nil];
    if ([currentStamp isEqualToString:stamp]) {
        if (!CQShareElected(appexIdentifier)) {
            NSString *appex = [destination stringByAppendingPathComponent:@"Contents/PlugIns/ChunqingShare.appex"];
            int status = 0;
            CQShareRun(kCQSharePluginkit, @[@"-a", appex], &status);
            CQShareRun(kCQSharePluginkit, @[@"-e", @"use", @"-i", appexIdentifier], &status);
        }
        return YES;
    }

    NSString *staging = [entries stringByAppendingPathComponent:
        [NSString stringWithFormat:@".%@.building", spec->identifier]];
    [[NSFileManager defaultManager] removeItemAtPath:staging error:nil];
    NSFileManager *files = [NSFileManager defaultManager];
    NSString *contents = [staging stringByAppendingPathComponent:@"Contents"];
    NSString *appex = [contents stringByAppendingPathComponent:@"PlugIns/ChunqingShare.appex"];
    for (NSString *relative in @[@"MacOS", @"Resources", @"PlugIns"]) {
        [files createDirectoryAtPath:[contents stringByAppendingPathComponent:relative]
          withIntermediateDirectories:YES
                           attributes:nil
                                error:nil];
    }
    NSError *copyError = nil;
    if (![files copyItemAtPath:hostBinary toPath:[contents stringByAppendingPathComponent:@"MacOS/ChunqingShareHost"] error:&copyError] ||
        ![files copyItemAtPath:templateAppex toPath:appex error:&copyError]) {
        [files removeItemAtPath:staging error:nil];
        if (errorMessage) *errorMessage = @"没能生成共享入口。";
        return NO;
    }
    NSError *iconError = nil;
    if (!CQShareWriteIcon(targetApp,
            [NSURL fileURLWithPath:[contents stringByAppendingPathComponent:@"Resources/AppIcon.icns"]],
            &iconError)) {
        CQShareLog(iconError.localizedDescription ?: @"图标没能写入");
    }
    NSDictionary *hostInfo = CQShareHostInfo(spec, hostIdentifier, targetBundleIdentifier);
    NSDictionary *appexInfo = CQShareExtensionInfo(spec, appexIdentifier, targetBundleIdentifier);
    if (![hostInfo writeToFile:[contents stringByAppendingPathComponent:@"Info.plist"] atomically:YES] ||
        ![appexInfo writeToFile:[appex stringByAppendingPathComponent:@"Contents/Info.plist"] atomically:YES] ||
        ![stamp writeToFile:[contents stringByAppendingPathComponent:@"Resources/stamp.txt"]
                  atomically:YES
                    encoding:NSUTF8StringEncoding
                       error:nil]) {
        [files removeItemAtPath:staging error:nil];
        if (errorMessage) *errorMessage = [NSString stringWithFormat:@"没能写好「%@」的入口。", spec->title];
        return NO;
    }
    int status = 0;
    NSString *signedOutput = CQShareRun(@"/usr/bin/codesign",
        @[@"--force", @"--sign", @"-", @"--timestamp=none", @"--entitlements", entitlements, appex], &status);
    if (status != 0) {
        [files removeItemAtPath:staging error:nil];
        if (errorMessage) *errorMessage = [NSString stringWithFormat:@"没能签名「%@」的入口。%@", spec->title, signedOutput];
        return NO;
    }
    signedOutput = CQShareRun(@"/usr/bin/codesign",
        @[@"--force", @"--sign", @"-", @"--timestamp=none", staging], &status);
    if (status != 0) {
        [files removeItemAtPath:staging error:nil];
        if (errorMessage) *errorMessage = [NSString stringWithFormat:@"没能签名「%@」。%@", spec->title, signedOutput];
        return NO;
    }
    CQShareRun(@"/usr/bin/xattr", @[@"-dr", @"com.apple.quarantine", staging], &status);
    if ([files fileExistsAtPath:destination]) CQShareRemoveEntry(destination);
    if (![files moveItemAtPath:staging toPath:destination error:&copyError]) {
        [files removeItemAtPath:staging error:nil];
        if (errorMessage) *errorMessage = [NSString stringWithFormat:@"没能放好「%@」的入口。", spec->title];
        return NO;
    }
    CQShareRun(kCQShareLsregister, @[@"-f", destination], &status);
    NSString *installedAppex = [destination stringByAppendingPathComponent:@"Contents/PlugIns/ChunqingShare.appex"];
    NSString *pluginOutput = CQShareRun(kCQSharePluginkit, @[@"-a", installedAppex], &status);
    if (status != 0) {
        if (errorMessage) *errorMessage = [NSString stringWithFormat:@"系统没有收下「%@」。%@", spec->title, pluginOutput];
        return NO;
    }
    CQShareRun(kCQSharePluginkit, @[@"-e", @"use", @"-i", appexIdentifier], &status);
    CQShareLog([NSString stringWithFormat:@"installed %@ (%@ -> %@)", spec->title, targetBundleIdentifier, appexIdentifier]);
    return YES;
}

static void CQShareSynchronizeList(NSString *csv) {
    NSMutableSet<NSString *> *enabled = [NSMutableSet set];
    for (NSString *raw in [csv componentsSeparatedByString:@","]) {
        NSString *identifier = [raw stringByTrimmingCharactersInSet:
            [NSCharacterSet whitespaceAndNewlineCharacterSet]];
        if (identifier.length == 0 || !CQOtherAppSpecForIdentifier(identifier)) continue;
        [enabled addObject:identifier];
    }
    [[NSFileManager defaultManager] createDirectoryAtPath:CQShareRelayDirectory()
                              withIntermediateDirectories:YES
                                               attributes:@{NSFilePosixPermissions : @0755}
                                                    error:nil];
    NSUInteger count = 0;
    const CQOtherAppSpec *specs = CQOtherAppSpecs(&count);
    NSMutableArray<NSString *> *problems = [NSMutableArray array];
    for (NSUInteger index = 0; index < count; ++index) {
        const CQOtherAppSpec *spec = &specs[index];
        BOOL on = [enabled containsObject:spec->identifier];
        BOOL installed = CQOtherAppApplicationURL(spec) != nil;
        NSString *entry = [CQShareEntriesDirectory() stringByAppendingPathComponent:
            [spec->identifier stringByAppendingPathExtension:@"app"]];
        if (!on || !installed) {
            if ([[NSFileManager defaultManager] fileExistsAtPath:entry]) CQShareRemoveEntry(entry);
            if (on && !installed) {
                [problems addObject:[NSString stringWithFormat:@"没有找到 %@。", spec->applicationName]];
            }
            continue;
        }
        NSString *problem = nil;
        if (!CQShareInstall(spec, &problem) && problem.length) [problems addObject:problem];
    }
    // 登记失败时留下上一份还能用的入口。这里只清掉已经不在名单里的旧入口。
    NSArray<NSString *> *existing = [[NSFileManager defaultManager]
        contentsOfDirectoryAtPath:CQShareEntriesDirectory() error:nil];
    for (NSString *name in existing) {
        if (![name.pathExtension isEqualToString:@"app"]) continue;
        NSString *identifier = name.stringByDeletingPathExtension;
        if (CQOtherAppSpecForIdentifier(identifier)) continue;
        CQShareRemoveEntry([CQShareEntriesDirectory() stringByAppendingPathComponent:name]);
    }
    CQShareWriteStatus(problems.count ? [problems componentsJoinedByString:@" "] : nil);
    if (problems.count) CQShareNotify(problems.firstObject);
}

static BOOL CQShareFileIsZip(NSString *path) {
    NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil];
    if ([attributes fileSize] < 30) return NO;
    NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:path];
    if (!handle) return NO;
    NSData *magic = [handle readDataOfLength:4];
    [handle closeFile];
    if (magic.length < 4) return NO;
    const unsigned char *bytes = (const unsigned char *)magic.bytes;
    return bytes[0] == 'P' && bytes[1] == 'K' && bytes[2] == 3 && bytes[3] == 4;
}

static BOOL CQShareClaimDelivery(NSString *bundleIdentifier, NSArray<NSURL *> *files) {
    NSMutableString *marker = [NSMutableString stringWithString:bundleIdentifier ?: @""];
    for (NSURL *file in files) {
        NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:file.path error:nil];
        NSFileHandle *handle = [NSFileHandle fileHandleForReadingAtPath:file.path];
        NSData *prefix = [handle readDataOfLength:16];
        [handle closeFile];
        [marker appendFormat:@"|%@:%llu:%@",
            file.lastPathComponent, [attributes fileSize], prefix ?: [NSData data]];
    }
    unsigned long hash = 5381;
    for (NSUInteger index = 0; index < marker.length; ++index) {
        hash = ((hash << 5) + hash) + [marker characterAtIndex:index];
    }
    NSString *directory = [CQShareSupportDirectory() stringByAppendingPathComponent:@"deliver-claims"];
    [[NSFileManager defaultManager] createDirectoryAtPath:directory
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    NSString *path = [directory stringByAppendingPathComponent:[NSString stringWithFormat:@"%lx", hash]];
    NSDate *modified = [[NSFileManager defaultManager] attributesOfItemAtPath:path error:nil][NSFileModificationDate];
    if ([modified isKindOfClass:[NSDate class]] && [[NSDate date] timeIntervalSinceDate:modified] < 90) {
        CQShareLog([NSString stringWithFormat:@"skip duplicate handoff %@", bundleIdentifier]);
        return NO;
    }
    [marker writeToFile:path atomically:YES encoding:NSUTF8StringEncoding error:nil];
    return YES;
}

static void CQShareHandOff(NSString *bundleIdentifier, NSString *displayName, NSArray<NSURL *> *files) {
    if (files.count == 0) return;
    NSURL *applicationURL = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:bundleIdentifier];
    NSPasteboard *pasteboard = [NSPasteboard generalPasteboard];
    [pasteboard clearContents];
    [pasteboard writeObjects:files];
    if (!applicationURL) {
        CQShareNotify([NSString stringWithFormat:@"没有找到 %@。文件已经放进剪贴板，可以自己粘贴。", displayName ?: @"目标应用"]);
        return;
    }
    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
    configuration.activates = YES;
    configuration.addsToRecentItems = NO;
    __block BOOL opened = NO;
    [[NSWorkspace sharedWorkspace] openURLs:files
                       withApplicationAtURL:applicationURL
                              configuration:configuration
                          completionHandler:^(NSRunningApplication *app, NSError *error) {
        (void)app;
        if (error) CQShareLog(error.localizedDescription);
        opened = YES;
    }];
    for (int attempt = 0; attempt < 40 && !opened; ++attempt) {
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    for (int attempt = 0; attempt < 40; ++attempt) {
        if ([[NSWorkspace sharedWorkspace].frontmostApplication.bundleIdentifier isEqualToString:bundleIdentifier]) break;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.4]];
    NSDictionary *options = @{(__bridge id)kAXTrustedCheckOptionPrompt : @YES};
    if (!AXIsProcessTrustedWithOptions((__bridge CFDictionaryRef)options)) {
        CQShareNotify([NSString stringWithFormat:@"文件已交给 %@，也放进了剪贴板。若输入框里没有，请按 ⌘V。自动粘贴需要在系统设置里允许「纯情助手其他应用扩展」使用辅助功能。", displayName ?: @"目标应用"]);
        CQShareLog([NSString stringWithFormat:@"handoff %@ without paste", displayName ?: bundleIdentifier]);
        return;
    }
    CGEventSourceRef source = CGEventSourceCreate(kCGEventSourceStateHIDSystemState);
    CGEventRef down = CGEventCreateKeyboardEvent(source, (CGKeyCode)9, true);
    CGEventRef up = CGEventCreateKeyboardEvent(source, (CGKeyCode)9, false);
    CGEventSetFlags(down, kCGEventFlagMaskCommand);
    CGEventSetFlags(up, kCGEventFlagMaskCommand);
    CGEventPost(kCGHIDEventTap, down);
    CGEventPost(kCGHIDEventTap, up);
    if (down) CFRelease(down);
    if (up) CFRelease(up);
    if (source) CFRelease(source);
    CQShareLog([NSString stringWithFormat:@"handoff %@ files=%lu", displayName ?: bundleIdentifier, (unsigned long)files.count]);
}

static void CQShareExpireOldBatches(void) {
    NSString *relay = CQShareRelayDirectory();
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-(24 * 60 * 60)];
    NSArray<NSString *> *batches = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:relay error:nil];
    for (NSString *name in batches) {
        if ([name hasPrefix:@"."]) continue;
        NSString *batch = [relay stringByAppendingPathComponent:name];
        NSDictionary *attributes = [[NSFileManager defaultManager] attributesOfItemAtPath:batch error:nil];
        NSDate *modified = attributes[NSFileModificationDate];
        if (modified && [modified compare:cutoff] == NSOrderedAscending) {
            [[NSFileManager defaultManager] removeItemAtPath:batch error:nil];
        }
    }
}

static void CQShareMarkDelivered(NSString *batch) {
    [@"1" writeToFile:[batch stringByAppendingPathComponent:@".delivered"]
           atomically:YES
             encoding:NSUTF8StringEncoding
                error:nil];
}

/// 交给对方之后仍把压缩包留在 Relay 里一天。对方如果只记下路径，过后还能读到。
static NSUInteger CQShareDrainRelay(void) {
    CQShareExpireOldBatches();
    NSString *relay = CQShareRelayDirectory();
    NSArray<NSString *> *batches = [[NSFileManager defaultManager] contentsOfDirectoryAtPath:relay error:nil];
    NSUInteger finished = 0;
    for (NSString *name in batches) {
        if ([name hasPrefix:@"."]) continue;
        NSString *batch = [relay stringByAppendingPathComponent:name];
        BOOL directory = NO;
        if (![[NSFileManager defaultManager] fileExistsAtPath:batch isDirectory:&directory] || !directory) continue;
        if ([[NSFileManager defaultManager] fileExistsAtPath:[batch stringByAppendingPathComponent:@".delivered"]]) continue;
        NSString *intentPath = [batch stringByAppendingPathComponent:@"intent.json"];
        NSData *data = [NSData dataWithContentsOfFile:intentPath];
        if (!data) continue;
        NSDictionary *intent = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if (![intent isKindOfClass:[NSDictionary class]]) continue;
        NSString *bundleIdentifier = [intent[@"bundleIdentifier"] isKindOfClass:[NSString class]] ? intent[@"bundleIdentifier"] : nil;
        NSString *displayName = [intent[@"displayName"] isKindOfClass:[NSString class]] ? intent[@"displayName"] : bundleIdentifier;
        NSArray *fileNames = [intent[@"files"] isKindOfClass:[NSArray class]] ? intent[@"files"] : @[];
        NSMutableArray<NSURL *> *files = [NSMutableArray array];
        BOOL emptyZip = NO;
        for (id fileName in fileNames) {
            if (![fileName isKindOfClass:[NSString class]]) continue;
            NSString *base = [(NSString *)fileName lastPathComponent];
            if (base.length == 0 || [base isEqualToString:@"."] || [base isEqualToString:@".."] ||
                [base isEqualToString:@"intent.json"] || [base isEqualToString:@".delivered"]) continue;
            NSString *path = [[batch stringByAppendingPathComponent:base] stringByStandardizingPath];
            if (![path hasPrefix:[[batch stringByStandardizingPath] stringByAppendingString:@"/"]]) continue;
            if (![[NSFileManager defaultManager] fileExistsAtPath:path]) continue;
            if (!CQShareFileIsZip(path)) {
                emptyZip = YES;
                CQShareLog([NSString stringWithFormat:@"skip empty zip %@", path]);
                continue;
            }
            [files addObject:[NSURL fileURLWithPath:path]];
        }
        if (bundleIdentifier.length == 0 || files.count == 0) {
            if (emptyZip) {
                CQShareNotify(@"聊天记录是空的，没有交给应用。");
                CQShareMarkDelivered(batch);
                finished += 1;
            }
            continue;
        }
        if (!CQShareClaimDelivery(bundleIdentifier, files)) {
            CQShareMarkDelivered(batch);
            finished += 1;
            continue;
        }
        CQShareHandOff(bundleIdentifier, displayName, files);
        CQShareMarkDelivered(batch);
        finished += 1;
    }
    return finished;
}

/// 微信现在直接打开外层入口并把压缩包作为文件交过来。写进 Relay，交给固定的宿主去打开和粘贴。
static NSUInteger CQShareEnqueueOpenedFiles(void) {
    NSArray<NSURL *> *urls = [gOpenedFiles copy];
    gOpenedFiles = nil;
    if (urls.count == 0) return 0;
    NSString *bundleIdentifier = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CQTargetBundleIdentifier"];
    NSString *displayName = [NSBundle.mainBundle objectForInfoDictionaryKey:@"CQTargetDisplayName"];
    if (bundleIdentifier.length == 0) {
        CQShareLog([NSString stringWithFormat:@"ignore opened files=%lu", (unsigned long)urls.count]);
        return 0;
    }
    NSString *batch = [CQShareRelayDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString];
    if (![[NSFileManager defaultManager] createDirectoryAtPath:batch
                                   withIntermediateDirectories:YES
                                                    attributes:@{NSFilePosixPermissions : @0755}
                                                         error:nil]) {
        CQShareLog(@"enqueue mkdir failed");
        return 0;
    }
    NSMutableArray<NSString *> *names = [NSMutableArray array];
    [urls enumerateObjectsUsingBlock:^(NSURL *url, NSUInteger index, BOOL *stop) {
        (void)stop;
        if (!url.isFileURL) return;
        BOOL scoped = [url startAccessingSecurityScopedResource];
        NSString *name = url.lastPathComponent;
        if (name.length == 0 || [name isEqualToString:@"."] || [name isEqualToString:@".."]) {
            name = [NSString stringWithFormat:@"文件-%lu.zip", (unsigned long)index + 1];
        }
        name = [name stringByReplacingOccurrencesOfString:@"/" withString:@"-"];
        NSString *destination = [batch stringByAppendingPathComponent:name];
        NSError *error = nil;
        BOOL copied = [[NSFileManager defaultManager] copyItemAtURL:url
                                                              toURL:[NSURL fileURLWithPath:destination]
                                                              error:&error];
        if (scoped) [url stopAccessingSecurityScopedResource];
        if (!copied || !CQShareFileIsZip(destination)) {
            [[NSFileManager defaultManager] removeItemAtPath:destination error:nil];
            CQShareLog(error.localizedDescription ?: [NSString stringWithFormat:@"skip opened %@", name]);
            return;
        }
        [names addObject:name];
    }];
    if (names.count == 0) {
        [[NSFileManager defaultManager] removeItemAtPath:batch error:nil];
        return 0;
    }
    NSDictionary *intent = @{
        @"bundleIdentifier" : bundleIdentifier,
        @"displayName" : displayName ?: bundleIdentifier,
        @"files" : names,
    };
    NSData *data = [NSJSONSerialization dataWithJSONObject:intent options:0 error:nil];
    if (![data writeToFile:[batch stringByAppendingPathComponent:@"intent.json"] atomically:YES]) {
        [[NSFileManager defaultManager] removeItemAtPath:batch error:nil];
        CQShareLog(@"enqueue intent failed");
        return 0;
    }
    CQShareLog([NSString stringWithFormat:@"enqueued %@ files=%lu", displayName ?: bundleIdentifier, (unsigned long)names.count]);
    return names.count;
}

@interface CQShareHostApp : NSObject <NSApplicationDelegate>
@property(nonatomic, assign) BOOL scheduled;
@end

@implementation CQShareHostApp

- (void)noteURL:(NSURL *)url {
    if ([url.host isEqualToString:@"deliver"]) {
        gWantsDeliver = YES;
        return;
    }
    if (![url.host isEqualToString:@"sync"]) return;
    NSURLComponents *components = [NSURLComponents componentsWithURL:url resolvingAgainstBaseURL:NO];
    for (NSURLQueryItem *item in components.queryItems) {
        if (![item.name isEqualToString:@"on"]) continue;
        gEnabledList = item.value.stringByRemovingPercentEncoding ?: @"";
        gHasEnabledList = YES;
    }
}

- (void)noteFile:(NSURL *)url {
    if (!url.isFileURL) return;
    if (!gOpenedFiles) gOpenedFiles = [NSMutableArray array];
    [gOpenedFiles addObject:url];
}

- (void)application:(NSApplication *)application openURLs:(NSArray<NSURL *> *)urls {
    (void)application;
    for (NSURL *url in urls) {
        if (url.isFileURL) [self noteFile:url];
        else [self noteURL:url];
    }
    [self scheduleWork];
}

- (BOOL)application:(NSApplication *)sender openFile:(NSString *)filename {
    (void)sender;
    if (filename.length == 0) return NO;
    [self noteFile:[NSURL fileURLWithPath:filename]];
    [self scheduleWork];
    return YES;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [self scheduleWork];
}

- (void)scheduleWork {
    if (self.scheduled) return;
    self.scheduled = YES;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.4 * NSEC_PER_SEC)),
                   dispatch_get_main_queue(), ^{
        @autoreleasepool {
            BOOL isEntry = [[NSBundle.mainBundle objectForInfoDictionaryKey:@"CQTargetBundleIdentifier"] length] > 0;
            NSUInteger enqueued = CQShareEnqueueOpenedFiles();
            if (isEntry) {
                // 入口的 bundle id 每次都不同，辅助功能权限认的是宿主。这里只叫醒宿主。
                if (enqueued > 0) {
                    NSURL *deliver = [NSURL URLWithString:@"chunqing-share://deliver"];
                    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
                    configuration.activates = NO;
                    configuration.addsToRecentItems = NO;
                    __block BOOL settled = NO;
                    __block BOOL opened = NO;
                    [[NSWorkspace sharedWorkspace] openURL:deliver
                                              configuration:configuration
                                          completionHandler:^(NSRunningApplication *app, NSError *error) {
                        (void)app;
                        opened = (error == nil);
                        if (error) CQShareLog(error.localizedDescription);
                        settled = YES;
                    }];
                    for (int attempt = 0; attempt < 40 && !settled; ++attempt) {
                        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
                    }
                    CQShareLog([NSString stringWithFormat:@"entry wake host opened=%d", opened]);
                    if (!opened) CQShareDrainRelay();
                }
            } else {
                if (gHasEnabledList) CQShareSynchronizeList(gEnabledList ?: @"");
                NSInteger limit = gWantsDeliver ? 20 : (!gHasEnabledList ? 3 : 1);
                for (NSInteger attempt = 0; attempt < limit; ++attempt) {
                    if (CQShareDrainRelay() > 0) break;
                    if (attempt + 1 >= limit) break;
                    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
                }
            }
        }
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(0.3 * NSEC_PER_SEC)),
                       dispatch_get_main_queue(), ^{
            [NSApp terminate:nil];
        });
    });
}

@end

int main(void) {
    @autoreleasepool {
        NSApplication *application = [NSApplication sharedApplication];
        CQShareHostApp *delegate = [[CQShareHostApp alloc] init];
        NSArray<NSString *> *arguments = NSProcessInfo.processInfo.arguments;
        for (NSUInteger index = 1; index < arguments.count; ++index) {
            NSString *argument = arguments[index];
            if ([argument hasPrefix:@"--on="]) {
                gEnabledList = [argument substringFromIndex:@"--on=".length];
                gHasEnabledList = YES;
                continue;
            }
            if ([argument hasPrefix:@"/"] &&
                [[NSFileManager defaultManager] fileExistsAtPath:argument]) {
                if (!gOpenedFiles) gOpenedFiles = [NSMutableArray array];
                [gOpenedFiles addObject:[NSURL fileURLWithPath:argument]];
            }
        }
        application.delegate = delegate;
        [application run];
    }
    return 0;
}
