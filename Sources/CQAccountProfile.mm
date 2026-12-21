#import "CQAccountProfile.h"

#import "CQAutoReceive.h"
#import "CQConfigStore.h"

// 前两个键刻意不用 Chunqing 开头：不随配置导出，也不会被自己存进去。
NSString *const kCQAccountProfilesEnabledKey = @"CQAccountProfilesEnabled";
static NSString *const kStoreKey = @"CQAccountProfiles";
static NSString *const kActiveKey = @"CQAccountProfileActive";

static NSDictionary *CurrentValues(NSUserDefaults *defaults) {
    NSMutableDictionary *values = [NSMutableDictionary dictionary];
    [defaults.dictionaryRepresentation enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        (void)stop;
        if ([key hasPrefix:@"Chunqing"]) values[key] = value;
    }];
    return values;
}

BOOL CQAccountProfileActivate(NSUserDefaults *defaults, NSString *account) {
    NSString *active = [defaults stringForKey:kActiveKey];
    if (account.length == 0 || [active isEqualToString:account]) return NO;
    NSMutableDictionary *store = [([defaults dictionaryForKey:kStoreKey] ?: @{}) mutableCopy];
    NSDictionary *current = CurrentValues(defaults);
    if (active.length) store[active] = current;
    NSDictionary *next = active.length ? store[account] : nil;
    // 没有旧账号，说明刚打开这个功能：现在的设置就是这个账号的。
    if (![next isKindOfClass:NSDictionary.class]) next = nil;
    [defaults setObject:store forKey:kStoreKey];
    [defaults setObject:account forKey:kActiveKey];
    if (!next || [next isEqualToDictionary:current]) return NO;
    for (NSString *key in current) {
        if (!next[key]) [defaults removeObjectForKey:key];
    }
    [next enumerateKeysAndObjectsUsingBlock:^(NSString *key, id value, BOOL *stop) {
        (void)stop;
        [defaults setObject:value forKey:key];
    }];
    return YES;
}

static NSString *gCandidate;

static void Check(void) {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    if (![defaults boolForKey:kCQAccountProfilesEnabledKey]) {
        gCandidate = nil;
        return;
    }
    NSData *token = CQAutoReceiveAccountToken();
    NSString *account = token ? [token base64EncodedStringWithOptions:0] : nil;
    // 登录过程中读到的账号可能还是上一个，连续两次相同才算数。
    const BOOL stable = account && [account isEqualToString:gCandidate];
    gCandidate = account;
    if (!stable || !CQAccountProfileActivate(defaults, account)) return;
    [NSNotificationCenter.defaultCenter postNotificationName:CQConfigDidImportNotification object:nil];
}

void CQAccountProfileStart(void) {
    static NSTimer *timer;
    if (timer) return;
    timer = [NSTimer scheduledTimerWithTimeInterval:10 repeats:YES block:^(NSTimer *item) {
        (void)item;
        Check();
    }];
}
