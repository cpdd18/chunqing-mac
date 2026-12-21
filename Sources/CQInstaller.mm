#import "CQInstaller.h"

#import "CQMachOInjector.h"
#import "CQMigration.h"
#import "CQPatchProfiles.h"

#import <AppKit/AppKit.h>

#include <cerrno>
#include <cstring>

static NSString *const kCQLoadPath = @"@executable_path/../Resources/Chunqing.dylib";
static NSString *const kCQOutputAppName = @"Chunqing-WeChat.app";

static NSError *CQInstallError(NSString *message) {
    return [NSError errorWithDomain:@"Chunqing.Installer"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"未知安装错误"}];
}

static void CQReport(CQInstallProgressBlock progress, NSString *message) {
    if (progress) progress(message);
}

static BOOL CQCheckPluginArchitectures(NSURL *app, NSURL *plugin, NSError **error) {
    NSURL *executable = [app URLByAppendingPathComponent:@"Contents/MacOS/WeChat"];
    NSArray<NSNumber *> *required = CFBridgingRelease(
        CFBundleCopyExecutableArchitecturesForURL((__bridge CFURLRef)executable));
    NSArray<NSNumber *> *available = CFBridgingRelease(
        CFBundleCopyExecutableArchitecturesForURL((__bridge CFURLRef)plugin));
    NSNumber *arm64 = @(kCFBundleExecutableArchitectureARM64);
    if (![required containsObject:arm64] || ![available containsObject:arm64]) {
        if (error) *error = CQInstallError(@"微信或插件缺少 arm64 架构，无法安装");
        return NO;
    }
    return YES;
}

static BOOL CQRunProcess(NSString *launchPath,
                          NSArray<NSString *> *arguments,
                          NSError **error) {
    NSString *logPath = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[NSString stringWithFormat:@"chunqing-process-%@.log",
                                                                 [[NSUUID UUID] UUIDString]]];
    NSFileManager *fileManager = [NSFileManager defaultManager];
    if (![fileManager createFileAtPath:logPath contents:[NSData data] attributes:nil]) {
        if (error) *error = CQInstallError(@"无法创建签名日志");
        return NO;
    }

    NSTask *task = [[NSTask alloc] init];
    task.executableURL = [NSURL fileURLWithPath:launchPath];
    task.arguments = arguments;
    NSFileHandle *logHandle = [NSFileHandle fileHandleForWritingAtPath:logPath];
    if (!logHandle) {
        [fileManager removeItemAtPath:logPath error:nil];
        if (error) *error = CQInstallError(@"无法打开签名日志");
        return NO;
    }
    task.standardOutput = logHandle;
    task.standardError = logHandle;

    NSError *launchError = nil;
    BOOL launched = [task launchAndReturnError:&launchError];
    if (launched) [task waitUntilExit];
    [logHandle closeFile];

    NSData *logData = [NSData dataWithContentsOfFile:logPath];
    NSString *log = [[NSString alloc] initWithData:logData ?: [NSData data]
                                           encoding:NSUTF8StringEncoding] ?: @"";
    [fileManager removeItemAtPath:logPath error:nil];

    if (!launched) {
        if (error) {
            *error = CQInstallError([NSString stringWithFormat:@"无法启动 %@: %@",
                launchPath.lastPathComponent,
                launchError.localizedDescription ?: @"未知错误"]);
        }
        return NO;
    }
    if (task.terminationStatus != 0) {
        NSString *trimmed = log;
        if (trimmed.length > 3000) {
            trimmed = [trimmed substringFromIndex:trimmed.length - 3000];
        }
        if (error) {
            *error = CQInstallError([NSString stringWithFormat:@"%@ 失败（%d）%@",
                launchPath.lastPathComponent,
                task.terminationStatus,
                trimmed.length ? [@"\n" stringByAppendingString:trimmed] : @""]);
        }
        return NO;
    }
    return YES;
}

static BOOL CQCopyItem(NSURL *source, NSURL *destination, NSError **error) {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    if ([fileManager fileExistsAtPath:destination.path]) {
        if (![fileManager removeItemAtURL:destination error:error]) return NO;
    }
    return [fileManager copyItemAtURL:source toURL:destination error:error];
}

/// 源微信装过 X1a0He 时，副本里的主程序会按绝对路径加载它的插件，两套插件
/// 会抢同一批入口。用它自己留在包里的原文件还原副本，再删掉它的文件。
/// 只处理副本，不碰源微信。没装过时直接返回 YES。
static BOOL CQRemoveForeignPlugin(NSString *appPath, CQInstallProgressBlock progress, NSError **error) {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *contents = [appPath stringByAppendingPathComponent:@"Contents"];
    NSString *(^at)(NSString *) = ^(NSString *path) { return [contents stringByAppendingPathComponent:path]; };
    NSString *binary = at(@"MacOS/WeChat");
    NSData *marker = [@"X1a0HeWeChatPlugin" dataUsingEncoding:NSUTF8StringEncoding];
    BOOL (^loadsPlugin)(void) = ^BOOL {
        NSData *data = [NSData dataWithContentsOfFile:binary options:NSDataReadingMappedIfSafe error:nil];
        return !data || [data rangeOfData:marker options:0 range:NSMakeRange(0, data.length)].location != NSNotFound;
    };
    NSString *originals = at(@"Resources/X1a0HeOriginals");
    const BOOL found = loadsPlugin() || [fileManager fileExistsAtPath:originals] ||
        [fileManager fileExistsAtPath:at(@"Frameworks/X1a0HeWeChatPlugin.dylib")];
    if (!found) return YES;
    CQReport(progress, @"源微信装有 X1a0He 插件，正在从副本里移除（源微信不变）…");
    for (NSArray<NSString *> *pair in @[@[@"WeChat.original", binary],
                                       @[@"wechat.dylib.original", at(@"Resources/wechat.dylib")]]) {
        NSString *backup = [originals stringByAppendingPathComponent:pair[0]];
        if (![fileManager fileExistsAtPath:backup]) {
            if (error) *error = CQInstallError([NSString stringWithFormat:
                @"微信里装有 X1a0He 插件，但找不到它保存的原文件 %@。请先卸载该插件或重装微信，再安装。", pair[0]]);
            return NO;
        }
        if (![fileManager removeItemAtPath:pair[1] error:error] ||
            ![fileManager copyItemAtPath:backup toPath:pair[1] error:error] ||
            ![fileManager setAttributes:@{NSFilePosixPermissions: @0755} ofItemAtPath:pair[1] error:error]) return NO;
    }
    for (NSString *path in @[@"Resources/X1a0HeOriginals", @"Frameworks/X1a0HeWeChatPlugin.dylib",
                             @"MacOS/X1a0HeWeChatMCP", @"Helpers/X1a0HeWeChatMCP.app"]) {
        if ([fileManager fileExistsAtPath:at(path)] &&
            ![fileManager removeItemAtPath:at(path) error:error]) return NO;
    }
    if (loadsPlugin()) {
        if (error) *error = CQInstallError(@"副本的主程序仍会加载 X1a0He 插件，已停止安装");
        return NO;
    }
    return YES;
}

static BOOL CQResignNestedApp(NSString *appPath, CQInstallProgressBlock progress,
                                 NSError **error) {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *infoPath = [appPath stringByAppendingPathComponent:@"Contents/Info.plist"];
    NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:infoPath];
    NSString *executable = info[@"CFBundleExecutable"];
    if (executable.length == 0) {
        if (error) *error = CQInstallError([NSString stringWithFormat:@"辅助组件缺少可执行文件: %@", appPath]);
        return NO;
    }
    NSString *binaryPath = [[appPath stringByAppendingPathComponent:@"Contents/MacOS"]
        stringByAppendingPathComponent:executable];
    NSDictionary<NSString *, id> *entitlements = nil;
    if (!CQReadExecutableEntitlements(binaryPath, &entitlements, error)) return NO;
    if (entitlements.count == 0) {
        if (error) *error = CQInstallError([NSString stringWithFormat:@"辅助组件缺少权限: %@", appPath]);
        return NO;
    }
    NSMutableDictionary<NSString *, id> *adjustedEntitlements = [entitlements mutableCopy];
    entitlements = adjustedEntitlements;
    NSError *plistError = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:entitlements
                                                              format:NSPropertyListXMLFormat_v1_0
                                                             options:0
                                                               error:&plistError];
    if (!data) {
        if (error) *error = plistError ?: CQInstallError(@"无法编码辅助组件权限");
        return NO;
    }
    NSString *temporary = [NSTemporaryDirectory()
        stringByAppendingPathComponent:[NSString stringWithFormat:@"chunqing-nested-%@.plist",
                                                                 [[NSUUID UUID] UUIDString]]];
    if (![data writeToFile:temporary atomically:YES]) {
        if (error) *error = CQInstallError(@"无法写入辅助组件权限");
        return NO;
    }
    CQReport(progress, [NSString stringWithFormat:@"重签%@…", appPath.lastPathComponent]);
    BOOL signedOK = CQRunProcess(@"/usr/bin/codesign",
                                  @[@"--force", @"--sign", @"-",
                                    @"--entitlements", temporary,
                                    @"--timestamp=none", appPath],
                                  error);
    [fileManager removeItemAtPath:temporary error:nil];
    if (!signedOK) return NO;
    return CQRunProcess(@"/usr/bin/codesign",
                         @[@"--verify", @"--strict", appPath], error);
}

NSURL *CQDefaultEnhancedAppURL(void) {
    NSURL *applications = [[NSFileManager defaultManager]
        URLsForDirectory:NSApplicationDirectory
               inDomains:NSUserDomainMask].firstObject;
    if (!applications) {
        applications = [NSURL fileURLWithPath:[NSHomeDirectory()
            stringByAppendingPathComponent:@"Applications"]];
    }
    return [applications URLByAppendingPathComponent:kCQOutputAppName];
}

static NSURL *CQApplicationsDirectory(void) {
    NSURL *applications = [[NSFileManager defaultManager]
        URLsForDirectory:NSApplicationDirectory
               inDomains:NSUserDomainMask].firstObject;
    if (!applications) {
        applications = [NSURL fileURLWithPath:[NSHomeDirectory()
            stringByAppendingPathComponent:@"Applications"]];
    }
    return applications;
}

NSURL *CQDefaultMultiInstanceAppURL(NSUInteger instanceNumber) {
    NSString *name = [NSString stringWithFormat:@"Chunqing-WeChat-%lu.app",
                                                               (unsigned long)instanceNumber];
    return [CQApplicationsDirectory() URLByAppendingPathComponent:name];
}

NSString *CQMultiInstanceBundleIdentifier(NSUInteger instanceNumber) {
    return [NSString stringWithFormat:@"com.tencent.xinWeChat.WCRefineMulti%lu",
                                      (unsigned long)instanceNumber];
}

NSUInteger CQNextMultiInstanceNumber(void) {
    NSFileManager *fileManager = [NSFileManager defaultManager];
    for (NSUInteger number = 2; number <= 99; ++number) {
        if (![fileManager fileExistsAtPath:CQDefaultMultiInstanceAppURL(number).path]) {
            return number;
        }
    }
    return 0;
}

BOOL CQInstallEnhancedCopy(NSURL *sourceApp,
                            NSURL *destinationApp,
                            NSString *dylibPath,
                            BOOL replaceExisting,
                            CQInstallProgressBlock progress,
                            NSError **error) {
    return CQInstallEnhancedCopyWithOptions(sourceApp,
                                             destinationApp,
                                             dylibPath,
                                             nil,
                                             nil,
                                             replaceExisting,
                                             progress,
                                             error);
}

BOOL CQInstallEnhancedCopyWithOptions(NSURL *sourceApp,
                                       NSURL *destinationApp,
                                       NSString *dylibPath,
                                       NSString *bundleIdentifier,
                                       NSString *displayName,
                                       BOOL replaceExisting,
                                       CQInstallProgressBlock progress,
                                       NSError **error) {
    if (!sourceApp || !destinationApp || dylibPath.length == 0) {
        if (error) *error = CQInstallError(@"安装参数不完整");
        return NO;
    }

    NSFileManager *fileManager = [NSFileManager defaultManager];
    NSString *sourcePath = sourceApp.URLByResolvingSymlinksInPath.URLByStandardizingPath.path;
    NSString *destinationPath = destinationApp.URLByStandardizingPath.path;
    sourceApp = [NSURL fileURLWithPath:sourcePath isDirectory:YES];
    destinationApp = [NSURL fileURLWithPath:destinationPath isDirectory:YES];

    if ([sourcePath isEqualToString:destinationPath]) {
        if (error) *error = CQInstallError(@"源应用与目标应用不能相同");
        return NO;
    }
    if (![fileManager fileExistsAtPath:sourcePath isDirectory:nil]) {
        if (error) *error = CQInstallError([NSString stringWithFormat:@"找不到微信: %@", sourcePath]);
        return NO;
    }
    if (![fileManager fileExistsAtPath:dylibPath isDirectory:nil]) {
        if (error) *error = CQInstallError([NSString stringWithFormat:@"找不到插件: %@", dylibPath]);
        return NO;
    }
    if ([fileManager fileExistsAtPath:destinationPath] && !replaceExisting) {
        if (error) *error = CQInstallError([NSString stringWithFormat:@"目标已存在: %@", destinationPath]);
        return NO;
    }

    CQAppInspection inspection{};
    NSError *inspectError = nil;
    if (!CQInspectWeChatApp(sourcePath, &inspection, &inspectError)) {
        if (error) *error = inspectError ?: CQInstallError(@"微信兼容性检查失败");
        return NO;
    }

    NSString *versionLabel = inspection.shortVersion.length ? inspection.shortVersion : @"未知版本";
    NSString *buildLabel = inspection.buildVersion.length ? inspection.buildVersion : @"?";
    if (inspection.supported) {
        NSString *display = inspection.profile.displayVersion
            ? @(inspection.profile.displayVersion)
            : versionLabel;
        CQReport(progress, [NSString stringWithFormat:@"已识别微信 %@（%@）", display, buildLabel]);
    } else if (inspection.profile.buildVersion) {
        if (error) *error = CQInstallError(inspection.failureReason.length
            ? inspection.failureReason : @"已登记的微信构建校验失败，已停止安装");
        return NO;
    } else {
        CQReport(progress, [NSString stringWithFormat:@"微信 %@（%@）未完全匹配，仍继续安装",
                                                       versionLabel, buildLabel]);
        if (inspection.failureReason.length) {
            CQReport(progress, inspection.failureReason);
        }
    }

    NSURL *plugin = [NSURL fileURLWithPath:dylibPath];
    if (!CQCheckPluginArchitectures(sourceApp, plugin, error)) return NO;

    NSURL *parent = destinationApp.URLByDeletingLastPathComponent;
    if (![fileManager createDirectoryAtURL:parent
               withIntermediateDirectories:YES
                                attributes:nil
                                     error:error]) {
        return NO;
    }

    NSString *temporaryName = [NSString stringWithFormat:@".%@.chunqing-%@.app",
        destinationApp.lastPathComponent, [[NSUUID UUID] UUIDString]];
    NSURL *temporaryApp = [parent URLByAppendingPathComponent:temporaryName isDirectory:YES];
    NSURL *temporaryEntitlements = [NSURL fileURLWithPath:[NSTemporaryDirectory()
        stringByAppendingPathComponent:[NSString stringWithFormat:@"chunqing-entitlements-%@.plist",
                                                                 [[NSUUID UUID] UUIDString]]]];

    NSError *operationError = nil;
    BOOL succeeded = NO;
    @try {
        CQReport(progress, @"复制微信副本（约 1–2 分钟）…");
        // XPlayer 的 vk_swiftshader_icd.json 用扩展属性承载签名元数据。
        // 关闭扩展属性复制会让视频组件和朋友圈辅助进程签名校验失败。
        if (!CQRunProcess(@"/usr/bin/ditto",
                           @[@"--noclone",
                             @"--nopersistRootless",
                             @"--nohfsCompression",
                             sourceApp.path,
                             temporaryApp.path],
                           &operationError)) {
            @throw operationError;
        }

        if (!CQRemoveForeignPlugin(temporaryApp.path, progress, &operationError)) {
            @throw operationError;
        }

        NSString *resourcesPath = [temporaryApp.path stringByAppendingPathComponent:@"Contents/Resources"];
        NSURL *resourcesURL = [NSURL fileURLWithPath:resourcesPath isDirectory:YES];
        NSURL *installedDylib = [resourcesURL URLByAppendingPathComponent:@"Chunqing.dylib"];
        CQReport(progress, @"写入纯情助手插件…");
        if (!CQCopyItem(plugin, installedDylib, &operationError) ||
            !CQCheckPluginArchitectures(temporaryApp, installedDylib, &operationError)) {
            @throw operationError;
        }

        // 小宠物资源与 dylib 同目录发布。不能只复制 dylib：否则安装后
        // WKWebView 找不到 index.html/pet.js，右下角就只剩一片空白。
        NSURL *sourcePet = [[[NSURL fileURLWithPath:dylibPath] URLByDeletingLastPathComponent]
            URLByAppendingPathComponent:@"kimi-pet" isDirectory:YES];
        NSURL *installedPet = [resourcesURL URLByAppendingPathComponent:@"kimi-pet" isDirectory:YES];
        if (![fileManager fileExistsAtPath:sourcePet.path isDirectory:nil]) {
            @throw CQInstallError([NSString stringWithFormat:
                @"找不到桌宠资源: %@（请用完整构建产物安装）", sourcePet.path]);
        }
        CQReport(progress, @"写入桌宠资源…");
        if (!CQCopyItem(sourcePet, installedPet, &operationError)) {
            @throw operationError;
        }

        CQReport(progress, @"签名插件…");
        if (!CQRunProcess(@"/usr/bin/codesign",
                           @[@"--force", @"--sign", @"-", @"--timestamp=none", installedDylib.path],
                           &operationError)) {
            @throw operationError;
        }

        CQReport(progress, @"读取并保留微信原始权限…");
        NSString *binaryPath = [temporaryApp.path
            stringByAppendingPathComponent:@"Contents/MacOS/WeChat"];
        // 注入会改 Mach-O 头。先把沙盒权限读出来，避免签丢之后
        // crashpad 无法继承沙盒，安全模式就没有崩溃日志。
        NSDictionary<NSString *, id> *sourceEntitlements = nil;
        if (!CQReadExecutableEntitlements(binaryPath, &sourceEntitlements, &operationError)) {
            @throw operationError;
        }
        if (![sourceEntitlements[@"com.apple.security.app-sandbox"] boolValue]) {
            @throw CQInstallError(@"微信原始权限里没有沙盒，拒绝安装，以免安全模式写不出崩溃日志");
        }
        NSMutableDictionary<NSString *, id> *entitlements = [sourceEntitlements mutableCopy];
        entitlements[@"com.apple.security.cs.disable-library-validation"] = @YES;
        entitlements[@"com.apple.security.cs.allow-unsigned-executable-memory"] = @YES;

        CQReport(progress, @"注入动态库加载命令…");
        if (!CQInjectDylibLoadCommand(binaryPath, kCQLoadPath, &operationError)) {
            @throw operationError;
        }

        NSString *infoPath = [temporaryApp.path stringByAppendingPathComponent:@"Contents/Info.plist"];
        NSMutableDictionary *info = [[NSMutableDictionary alloc] initWithContentsOfFile:infoPath];
        if (!info) {
            @throw CQInstallError(@"无法读取副本 Info.plist");
        }
        if (bundleIdentifier.length > 0) {
            // 多开副本：改写 bundle id，让 macOS 分配独立沙盒容器，
            // 从根源上避免与原版微信/主副本争用同一数据目录。
            info[@"CFBundleIdentifier"] = bundleIdentifier;
            CQReport(progress, [NSString stringWithFormat:
                @"多开标识: %@（独立数据目录，可与原版同时运行）", bundleIdentifier]);
        }
        info[@"CFBundleDisplayName"] = displayName.length > 0 ? displayName : @"纯情助手微信";
        if (bundleIdentifier.length > 0) {
            info[@"CFBundleName"] = info[@"CFBundleDisplayName"];
        }
        if (![info writeToFile:infoPath atomically:YES]) {
            @throw CQInstallError(@"无法写入副本 Info.plist");
        }

        NSData *entitlementData = [NSPropertyListSerialization
            dataWithPropertyList:entitlements
                          format:NSPropertyListXMLFormat_v1_0
                         options:0
                           error:&operationError];
        if (!entitlementData ||
            ![entitlementData writeToURL:temporaryEntitlements atomically:YES]) {
            @throw operationError ?: CQInstallError(@"无法写入临时 entitlements");
        }

        CQReport(progress, @"重签视频与朋友圈辅助组件…");
        for (NSString *relativePath in @[
                 @"Contents/MacOS/XPlayer.app",
                 @"Contents/MacOS/WeChatAppEx.app",
                 @"Contents/MacOS/WeChatHelper.app"]) {
            NSString *componentPath = [temporaryApp.path stringByAppendingPathComponent:relativePath];
            if (!CQResignNestedApp(componentPath, progress, &operationError)) {
                @throw operationError;
            }
        }

        CQReport(progress, @"重签名增强版微信…");
        if (!CQRunProcess(@"/usr/bin/codesign",
                           @[@"--force", @"--sign", @"-",
                             @"--entitlements", temporaryEntitlements.path,
                             @"--timestamp=none", temporaryApp.path],
                           &operationError)) {
            @throw operationError;
        }

        for (NSString *relativePath in @[
                 @"Contents/MacOS/XPlayer.app",
                 @"Contents/MacOS/WeChatAppEx.app",
                 @"Contents/MacOS/WeChatHelper.app"]) {
            NSString *componentPath = [temporaryApp.path stringByAppendingPathComponent:relativePath];
            NSDictionary *componentInfo = [NSDictionary dictionaryWithContentsOfFile:
                [componentPath stringByAppendingPathComponent:@"Contents/Info.plist"]];
            NSString *componentExecutable = componentInfo[@"CFBundleExecutable"];
            NSString *componentBinary = [[componentPath stringByAppendingPathComponent:@"Contents/MacOS"]
                stringByAppendingPathComponent:componentExecutable ?: @""];
            NSDictionary<NSString *, id> *componentEntitlements = nil;
            if (!CQReadExecutableEntitlements(componentBinary, &componentEntitlements, &operationError) ||
                ![componentEntitlements[@"com.apple.security.app-sandbox"] boolValue] ||
                ![componentEntitlements[@"com.apple.security.inherit"] boolValue]) {
                @throw CQInstallError([NSString stringWithFormat:
                    @"辅助组件未保留沙盒继承权限: %@", relativePath]);
            }
        }

        CQReport(progress, @"验证产物…");
        // 深度校验会同时检查 XPlayer 资源签名和辅助 App 的嵌套代码。
        if (!CQRunProcess(@"/usr/bin/codesign",
                           @[@"--verify", @"--deep", @"--strict", temporaryApp.path],
                           &operationError)) {
            @throw operationError;
        }
        if (!CQRunProcess(@"/usr/bin/codesign",
                           @[@"--verify", @"--strict", installedDylib.path],
                           &operationError)) {
            @throw operationError;
        }
        NSDictionary<NSString *, id> *signedEntitlements = nil;
        if (!CQReadExecutableEntitlements(binaryPath, &signedEntitlements, &operationError)) {
            @throw operationError;
        }
        if (![signedEntitlements[@"com.apple.security.app-sandbox"] boolValue] ||
            ![signedEntitlements[@"com.apple.security.cs.disable-library-validation"] boolValue] ||
            ![signedEntitlements[@"com.apple.security.cs.allow-unsigned-executable-memory"] boolValue]) {
            @throw CQInstallError(@"重签名后缺少沙盒或插件加载所需权限");
        }

        NSString *oldAppPath = nil;
        if ([fileManager fileExistsAtPath:destinationPath]) {
            oldAppPath = [parent.path stringByAppendingPathComponent:
                [NSString stringWithFormat:@".%@.old-%@", destinationApp.lastPathComponent,
                    [[NSUUID UUID] UUIDString]]];
            NSError *moveOldError = nil;
            if (![fileManager moveItemAtPath:destinationPath toPath:oldAppPath error:&moveOldError]) {
                @throw moveOldError;
            }
            CQReport(progress, @"替换旧副本…");
        }

        if (![fileManager moveItemAtURL:temporaryApp
                                  toURL:destinationApp
                                  error:&operationError]) {
            if (oldAppPath) {
                [fileManager moveItemAtPath:oldAppPath toPath:destinationPath error:nil];
            }
            @throw operationError;
        }
        temporaryApp = nil;
        succeeded = YES;

        // 新副本已经落位，旧副本只作为原子替换时的临时回滚点，不再长期保留。
        if (oldAppPath) {
            NSError *cleanupError = nil;
            if (![fileManager removeItemAtPath:oldAppPath error:&cleanupError]) {
                CQReport(progress, @"旧版本临时目录清理未完成，不影响当前副本");
            }
        }

        // 改名前装的同一个副本：标识和数据目录都一样，留着会让系统分不清该开哪一个。
        NSString *fileName = destinationApp.lastPathComponent;
        if ([fileName hasPrefix:@"Chunqing-WeChat"]) {
            NSURL *legacy = [parent URLByAppendingPathComponent:
                [kCQLegacyName stringByAppendingString:[fileName substringFromIndex:@"Chunqing".length]]];
            NSString *(^identifier)(NSURL *) = ^NSString *(NSURL *app) {
                return [NSDictionary dictionaryWithContentsOfURL:
                    [app URLByAppendingPathComponent:@"Contents/Info.plist"]][@"CFBundleIdentifier"];
            };
            if ([identifier(legacy) isEqual:identifier(destinationApp)] &&
                [fileManager trashItemAtURL:legacy resultingItemURL:nil error:nil]) {
                CQReport(progress, @"改名前的旧副本已移到废纸篓，登录和聊天记录不受影响");
            }
        }

        // 登记到 LaunchServices，让微信菜单里的「多开微信」能按 bundle id
        // 找到从未启动过的副本；登记失败不阻断安装。
        CQReport(progress, @"登记 LaunchServices…");
        if (!CQRunProcess(
                @"/System/Library/Frameworks/CoreServices.framework/Frameworks/"
                @"LaunchServices.framework/Support/lsregister",
                @[@"-f", destinationPath], &operationError)) {
            CQReport(progress, @"LaunchServices 登记未完成（首次启动后自动补上），不影响使用。");
        }

        // 管理 App 与源码命令行构建都将其他应用扩展宿主放在 dylib 同目录。
        // 安装或登记失败时只提示，不阻断增强版微信本身的使用。
        NSURL *sourceShare = [[[NSURL fileURLWithPath:dylibPath] URLByDeletingLastPathComponent]
            URLByAppendingPathComponent:@"ChunqingShare.app" isDirectory:YES];
        if ([fileManager fileExistsAtPath:sourceShare.path]) {
            NSURL *supportURL = [[fileManager URLsForDirectory:NSApplicationSupportDirectory
                                                    inDomains:NSUserDomainMask].firstObject
                URLByAppendingPathComponent:@"Chunqing" isDirectory:YES];
            NSURL *installedShare = [supportURL URLByAppendingPathComponent:@"ChunqingShare.app"
                                                                isDirectory:YES];
            CQReport(progress, @"安装其他应用扩展…");
            NSError *shareError = nil;
            if (!CQRunProcess(@"/usr/bin/codesign",
                               @[@"--verify", @"--deep", @"--strict", sourceShare.path],
                               &shareError) ||
                ![fileManager createDirectoryAtURL:supportURL withIntermediateDirectories:YES
                                       attributes:nil error:&shareError] ||
                !CQCopyItem(sourceShare, installedShare, &shareError) ||
                !CQRunProcess(@"/System/Library/Frameworks/CoreServices.framework/Frameworks/"
                               @"LaunchServices.framework/Support/lsregister",
                               @[@"-f", installedShare.path], &shareError)) {
                CQReport(progress, [NSString stringWithFormat:
                    @"其他应用扩展安装未完成（%@），不影响微信主功能。",
                    shareError.localizedDescription ?: @"未知错误"]);
            }
        }
        CQReport(progress, [NSString stringWithFormat:@"完成: %@", destinationPath]);
    } @catch (NSError *caught) {
        operationError = caught;
        succeeded = NO;
    } @catch (id caught) {
        operationError = CQInstallError([caught description]);
        succeeded = NO;
    } @finally {
        if (temporaryApp && [fileManager fileExistsAtPath:temporaryApp.path]) {
            [fileManager removeItemAtURL:temporaryApp error:nil];
        }
        [fileManager removeItemAtURL:temporaryEntitlements error:nil];
    }

    if (!succeeded && error) *error = operationError ?: CQInstallError(@"安装失败");
    return succeeded;
}
