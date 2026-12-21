#import "CQLinkOpen.h"

#import <AppKit/AppKit.h>
#import <objc/runtime.h>

NSString *const kCQLinkRulesKey = @"ChunqingLinkRules";

static BOOL (*gOriginalOpenURL)(id, SEL, NSURL *);

NSString *CQLinkBrowserForURL(NSDictionary *rules, NSURL *url) {
    NSString *scheme = url.scheme.lowercaseString;
    NSString *host = url.host.lowercaseString;
    if (![rules[@"enabled"] boolValue] || host.length == 0 ||
        !([scheme isEqualToString:@"http"] || [scheme isEqualToString:@"https"])) return nil;
    NSString *best = nil;
    NSUInteger bestLength = 0;
    for (NSString *line in [[rules[@"rules"] description]
             componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]) {
        const NSRange equal = [line rangeOfString:@"="];
        if (equal.location == NSNotFound) continue;
        NSCharacterSet *blank = NSCharacterSet.whitespaceCharacterSet;
        NSString *domain = [[line substringToIndex:equal.location]
            stringByTrimmingCharactersInSet:blank].lowercaseString;
        NSString *browser = [[line substringFromIndex:NSMaxRange(equal)] stringByTrimmingCharactersInSet:blank];
        if (domain.length == 0 || browser.length == 0) continue;
        const BOOL any = [domain isEqualToString:@"*"];
        if (!any && ![host isEqualToString:domain] &&
            ![host hasSuffix:[@"." stringByAppendingString:domain]]) continue;
        const NSUInteger length = any ? 0 : domain.length;
        if (best && length <= bestLength) continue;
        best = browser;
        bestLength = length;
    }
    return best;
}

NSURL *CQLinkBrowserURL(NSString *browser) {
    NSURL *app = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:browser];
    if (app) return app;
    NSString *name = [browser hasSuffix:@".app"] ? browser : [browser stringByAppendingString:@".app"];
    if ([name containsString:@"/"]) return nil;
    for (NSString *folder in @[@"/Applications", @"/System/Applications",
                               [@"/Users" stringByAppendingFormat:@"/%@/Applications", NSUserName()],
                               @"/System/Cryptexes/App/System/Applications"]) {
        NSString *path = [folder stringByAppendingPathComponent:name];
        if ([NSFileManager.defaultManager fileExistsAtPath:path]) return [NSURL fileURLWithPath:path];
    }
    return nil;
}

static BOOL OpenURL(NSWorkspace *workspace, SEL selector, NSURL *url) {
    NSString *browser = CQLinkBrowserForURL(
        [NSUserDefaults.standardUserDefaults dictionaryForKey:kCQLinkRulesKey], url);
    NSURL *app = browser ? CQLinkBrowserURL(browser) : nil;
    if (!app) return gOriginalOpenURL(workspace, selector, url);
    [workspace openURLs:@[url] withApplicationAtURL:app
          configuration:[NSWorkspaceOpenConfiguration configuration]
      completionHandler:^(NSRunningApplication *running, NSError *error) {
        (void)running;
        // 指定的浏览器打不开就按系统默认打开，不让链接没有反应。
        if (error) dispatch_async(dispatch_get_main_queue(), ^{ gOriginalOpenURL(workspace, selector, url); });
    }];
    return YES;
}

void CQLinkOpenInstall(void) {
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        Method method = class_getInstanceMethod(NSWorkspace.class, @selector(openURL:));
        if (!method) return;
        gOriginalOpenURL = reinterpret_cast<BOOL (*)(id, SEL, NSURL *)>(method_getImplementation(method));
        method_setImplementation(method, reinterpret_cast<IMP>(&OpenURL));
    });
}
