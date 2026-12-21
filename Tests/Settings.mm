// Offline only: link rules, per-account settings and the move from the old names.
#import "../Sources/CQLinkOpen.mm"
#import "../Sources/CQAccountProfile.mm"
#import "../Sources/CQMigration.mm"
#undef NDEBUG
#include <cassert>

NSString *const CQConfigDidImportNotification = @"test";
NSData *CQAutoReceiveAccountToken(void) { return nil; }

int main() {
    @autoreleasepool {
        NSDictionary *rules = @{@"enabled": @YES, @"rules":
            @"github.com = Google Chrome\ngist.github.com=Firefox\n*=Safari\nbad line\n=x"};
        auto pick = [&](NSString *url) { return CQLinkBrowserForURL(rules, [NSURL URLWithString:url]); };
        assert([pick(@"https://github.com/a") isEqual:@"Google Chrome"]);
        assert([pick(@"https://api.GitHub.com/a") isEqual:@"Google Chrome"]);
        assert([pick(@"https://gist.github.com/a") isEqual:@"Firefox"]);
        assert([pick(@"https://notgithub.com") isEqual:@"Safari"]);
        assert(pick(@"weixin://x") == nil && pick(@"file:///tmp") == nil);
        assert(CQLinkBrowserForURL(@{@"rules": @"*=Safari"}, [NSURL URLWithString:@"https://a.com"]) == nil);
        assert(CQLinkBrowserURL(@"com.apple.finder") && !CQLinkBrowserURL(@"没有这个浏览器") && !CQLinkBrowserURL(@"../x"));

        NSString *suite = @"chunqing-test-accounts";
        NSUserDefaults *defaults = [[NSUserDefaults alloc] initWithSuiteName:suite];
        [defaults removePersistentDomainForName:suite];
        [defaults setObject:@"a" forKey:@"ChunqingX"];
        assert(!CQAccountProfileActivate(defaults, @"") && !CQAccountProfileActivate(defaults, @"A"));
        // 新账号沿用当前设置。
        assert(!CQAccountProfileActivate(defaults, @"B"));
        assert([[defaults objectForKey:@"ChunqingX"] isEqual:@"a"]);
        [defaults setObject:@"b" forKey:@"ChunqingX"];
        [defaults setObject:@1 forKey:@"ChunqingOnlyB"];
        assert(CQAccountProfileActivate(defaults, @"A"));
        assert([[defaults objectForKey:@"ChunqingX"] isEqual:@"a"] && ![defaults objectForKey:@"ChunqingOnlyB"]);
        assert(CQAccountProfileActivate(defaults, @"B"));
        assert([[defaults objectForKey:@"ChunqingX"] isEqual:@"b"] && [defaults objectForKey:@"ChunqingOnlyB"]);
        assert(!CQAccountProfileActivate(defaults, @"B"));
        [defaults removePersistentDomainForName:suite];

        [defaults setObject:@"old" forKey:@"WCRefineMacX"];
        [defaults setObject:@"old" forKey:@"WCRefineMacY"];
        [defaults setObject:@"new" forKey:@"ChunqingY"];
        [defaults setObject:@{@"A": @{@"WCRefineMacX": @1}} forKey:@"WCRAccountProfiles"];
        [defaults setObject:@[@1] forKey:@"WCRReceiveHistory"];
        [defaults setObject:@2 forKey:@"SomethingElse"];
        CQMigrateDefaults(defaults);
        CQMigrateDefaults(defaults);
        NSDictionary *expected = @{@"ChunqingX": @"old", @"ChunqingY": @"new", @"SomethingElse": @2,
            @"CQAccountProfiles": @{@"A": @{@"ChunqingX": @1}}, @"CQReceiveHistory": @[@1]};
        assert([[defaults persistentDomainForName:suite] isEqual:expected]);
        [defaults removePersistentDomainForName:suite];
        puts("test-settings: ok");
    }
}
