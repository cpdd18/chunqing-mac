#import "CQRules.h"

#include <algorithm>

NSString *const kCQAutoReplyEnabledKey = @"ChunqingAutoReplyEnabled";
NSString *const kCQAutoReplyRulesKey = @"ChunqingAutoReplyRules";
NSString *const kCQAutoReplyExcludeKey = @"ChunqingAutoReplyExclude";
NSString *const kCQReceiveRulesKey = @"ChunqingReceiveRules";
NSString *const kCQRecallRulesKey = @"ChunqingRecallRules";
// 前缀故意和其他设置不同：配置导出只认 Chunqing 开头的键。
NSString *const kCQReceiveHistoryKey = @"CQReceiveHistory";
NSString *const kCQMenuTitleKey = @"ChunqingMenuTitle";

@implementation CQIncomingMessage
@end

static NSString *Text(id value) {
    return [value isKindOfClass:NSString.class] ? value : @"";
}

static NSInteger Number(id value, NSInteger fallback) {
    return [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : fallback;
}

static BOOL Flag(NSDictionary *rules, NSString *key) {
    id value = rules[key];
    return value == nil || [value boolValue];
}

static NSInteger Minute(NSString *text) {
    NSArray<NSString *> *parts = [Text(text) componentsSeparatedByString:@":"];
    if (parts.count != 2) return -1;
    NSCharacterSet *other = [NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet;
    for (NSString *part in parts) {
        if (part.length == 0 || part.length > 2 ||
            [part rangeOfCharacterFromSet:other].location != NSNotFound) return -1;
    }
    const NSInteger hour = parts[0].integerValue, minute = parts[1].integerValue;
    return hour < 24 && minute < 60 ? hour * 60 + minute : -1;
}

NSArray<NSString *> *CQRuleList(id value) {
    NSArray *parts = [value isKindOfClass:NSArray.class] ? value
        : [Text(value) componentsSeparatedByCharactersInSet:
            [NSCharacterSet characterSetWithCharactersInString:@"\n\r,，;；"]];
    NSMutableOrderedSet<NSString *> *result = [NSMutableOrderedSet orderedSet];
    for (id part in parts) {
        NSString *trimmed = [Text(part) stringByTrimmingCharactersInSet:
            NSCharacterSet.whitespaceAndNewlineCharacterSet];
        if (trimmed.length) [result addObject:trimmed];
    }
    return result.array;
}

BOOL CQRuleHasWindow(NSString *start, NSString *end) {
    const NSInteger from = Minute(start), to = Minute(end);
    return from >= 0 && to >= 0 && from != to;
}

BOOL CQRuleInWindow(NSString *start, NSString *end, NSInteger minute) {
    if (!CQRuleHasWindow(start, end)) return NO;
    const NSInteger from = Minute(start), to = Minute(end);
    return from < to ? (minute >= from && minute < to) : (minute >= from || minute < to);
}

NSInteger CQRuleMinuteNow(void) {
    NSDateComponents *now = [NSCalendar.currentCalendar
        components:NSCalendarUnitHour | NSCalendarUnitMinute fromDate:NSDate.date];
    return now.hour * 60 + now.minute;
}

BOOL CQRuleAllowsSession(NSDictionary *rules, NSString *session) {
    const NSInteger mode = Number(rules[@"mode"], 0);
    if (mode != 1 && mode != 2) return YES;
    const BOOL listed = [CQRuleList(rules[@"sessions"]) containsObject:session];
    return mode == 1 ? listed : !listed;
}

static BOOL KeywordMatches(NSString *match, NSString *keyword, NSString *text) {
    if ([match isEqualToString:@"exact"]) return [text caseInsensitiveCompare:keyword] == NSOrderedSame;
    if ([match isEqualToString:@"prefix"]) {
        return [text rangeOfString:keyword
                           options:NSCaseInsensitiveSearch | NSAnchoredSearch].location == 0;
    }
    if ([match isEqualToString:@"regex"]) {
        NSRegularExpression *regex = [NSRegularExpression
            regularExpressionWithPattern:keyword options:NSRegularExpressionCaseInsensitive error:nil];
        return regex && [regex firstMatchInString:text options:0
                                            range:NSMakeRange(0, text.length)] != nil;
    }
    return [text rangeOfString:keyword options:NSCaseInsensitiveSearch].location != NSNotFound;
}

/// 正则里可以出现逗号，只按行拆。
static NSArray<NSString *> *Patterns(id value, NSString *match) {
    return CQRuleList([match isEqualToString:@"regex"]
        ? [Text(value) componentsSeparatedByString:@"\n"] : value);
}

static NSArray<NSString *> *Keywords(NSDictionary *rule) {
    return Patterns(rule[@"keywords"], Text(rule[@"match"]));
}

static BOOL AnyMatches(id value, NSString *match, NSString *text) {
    for (NSString *word in Patterns(value, match)) {
        if (KeywordMatches(match, word, text)) return YES;
    }
    return NO;
}

NSString *CQAutoReplyProblem(NSDictionary *rule) {
    if (CQRuleList([Text(rule[@"replies"]) componentsSeparatedByString:@"\n"]).count == 0) {
        return @"回复内容不能为空。";
    }
    NSString *match = Text(rule[@"match"]);
    NSArray<NSString *> *keywords = Keywords(rule);
    if (![match isEqualToString:@"any"] && ![Text(rule[@"trigger"]) isEqualToString:@"pat"] &&
        keywords.count == 0) {
        return @"请填写关键词，或把匹配方式改成「任意内容」。";
    }
    if ([match isEqualToString:@"regex"]) {
        for (NSString *pattern in keywords) {
            if (![NSRegularExpression regularExpressionWithPattern:pattern options:0 error:nil]) {
                return [@"正则表达式无效：" stringByAppendingString:pattern];
            }
        }
    }
    for (NSString *key in @[@"start", @"end"]) {
        if (Text(rule[key]).length && Minute(rule[key]) < 0) return @"时间请写成 09:00 这样的格式。";
    }
    if ((Text(rule[@"start"]).length == 0) != (Text(rule[@"end"]).length == 0)) {
        return @"生效时间要同时填写开始和结束。";
    }
    return nil;
}

NSDictionary *CQAutoReplyMatch(NSArray *rules, NSArray<NSString *> *excluded,
                                CQIncomingMessage *message, NSInteger minute) {
    if (message.session.length == 0 || [excluded containsObject:message.session] ||
        (message.sender.length && [excluded containsObject:message.sender])) return nil;
    NSString *text = message.text ?: @"";
    if (text.length > 2000) text = [text substringToIndex:2000];
    for (NSDictionary *rule in rules) {
        if (![rule isKindOfClass:NSDictionary.class] || !Flag(rule, @"enabled") ||
            CQAutoReplyProblem(rule)) continue;
        if (!Flag(rule, message.group ? @"group" : @"private")) continue;
        NSArray *sessions = CQRuleList(rule[@"sessions"]);
        if (sessions.count && ![sessions containsObject:message.session]) continue;
        if (CQRuleHasWindow(rule[@"start"], rule[@"end"]) &&
            !CQRuleInWindow(rule[@"start"], rule[@"end"], minute)) continue;

        NSString *trigger = Text(rule[@"trigger"]);
        // 拍一拍只认触发类型，不看关键词；普通规则也不会被拍一拍触发。
        if ([trigger isEqualToString:@"pat"]) {
            if (message.pat) return rule;
            continue;
        }
        if (message.pat || ([trigger isEqualToString:@"mention"] && !message.mentionsMe) ||
            ([trigger isEqualToString:@"mentionAll"] && !message.mentionsAll)) continue;

        if (AnyMatches(rule[@"exclude"], @"contains", text)) continue;
        NSString *match = Text(rule[@"match"]);
        if ([match isEqualToString:@"any"]) return rule;
        if (![Text(rule[@"need"]) isEqualToString:@"all"]) {
            if (AnyMatches(rule[@"keywords"], match, text)) return rule;
            continue;
        }
        BOOL every = YES;
        for (NSString *word in Keywords(rule)) every = every && KeywordMatches(match, word, text);
        if (every) return rule;
    }
    return nil;
}

int64_t CQAutoReplyDelay(NSDictionary *rule, NSString *reply) {
    constexpr int64_t kMaximum = 60000;
    if ([Text(rule[@"delayMode"]) isEqualToString:@"human"]) {
        const int64_t typing = 1200 + std::min<int64_t>(reply.length * 180, 18000);
        return typing + arc4random_uniform(static_cast<uint32_t>(typing / 2));
    }
    const int64_t low = std::clamp<int64_t>(Number(rule[@"delayMin"], 0), 0, kMaximum);
    const int64_t high = std::clamp<int64_t>(Number(rule[@"delayMax"], 0), low, kMaximum);
    return low + (high > low ? arc4random_uniform(static_cast<uint32_t>(high - low) + 1) : 0);
}

NSInteger CQAutoReplyFavoriteIndex(NSString *reply) {
    NSString *trimmed = [Text(reply) stringByTrimmingCharactersInSet:
        NSCharacterSet.whitespaceAndNewlineCharacterSet];
    static NSString *const kPrefix = @"{转发夹";
    if (![trimmed hasPrefix:kPrefix] || ![trimmed hasSuffix:@"}"]) return -1;
    NSString *digits = [trimmed substringWithRange:
        NSMakeRange(kPrefix.length, trimmed.length - kPrefix.length - 1)];
    if (digits.length == 0 || digits.length > 2 ||
        [digits rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"]
                                            .invertedSet].location != NSNotFound) {
        return -1;
    }
    const NSInteger number = digits.integerValue;
    return number >= 1 && number <= 20 ? number - 1 : -1;
}

NSString *CQRuleRender(NSString *text, NSDictionary<NSString *, NSString *> *values) {
    // 一次扫描替换。内容里若出现 {name} 这类字样，不会被再次展开。
    NSMutableString *result = [NSMutableString string];
    NSUInteger index = 0;
    while (index < text.length) {
        NSUInteger next = index + 1;
        if ([text characterAtIndex:index] == '{') {
            NSRange close = [text rangeOfString:@"}" options:0
                                          range:NSMakeRange(index, text.length - index)];
            if (close.location != NSNotFound) {
                NSString *key = [text substringWithRange:
                    NSMakeRange(index + 1, close.location - index - 1)];
                if (values[key]) {
                    [result appendString:values[key]];
                    index = NSMaxRange(close);
                    continue;
                }
            }
        }
        [result appendString:[text substringWithRange:NSMakeRange(index, next - index)]];
        index = next;
    }
    return result;
}

BOOL CQReceiveRulesAllow(NSDictionary *rules, NSString *session, NSString *title, NSInteger minute) {
    if (!CQRuleAllowsSession(rules, session)) return NO;
    if (CQRuleInWindow(rules[@"pauseStart"], rules[@"pauseEnd"], minute)) return NO;
    for (NSString *line in CQRuleList(rules[@"sessionPauses"])) {
        NSRange split = [line rangeOfString:@"=" options:NSBackwardsSearch];
        if (split.location == NSNotFound ||
            ![[line substringToIndex:split.location] isEqualToString:session]) continue;
        NSArray<NSString *> *range = [[line substringFromIndex:NSMaxRange(split)] componentsSeparatedByString:@"-"];
        if (range.count == 2 && CQRuleInWindow(range[0], range[1], minute)) return NO;
    }
    NSString *match = Text(rules[@"titleMatch"]);
    if (match.length == 0) match = @"contains";
    if (AnyMatches(rules[@"titleExclude"], match, title ?: @"")) return NO;
    return Patterns(rules[@"titleOnly"], match).count == 0 || AnyMatches(rules[@"titleOnly"], match, title ?: @"");
}

void CQReceiveHistoryAdd(NSString *line) {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.chunqing.mac.receive-history", DISPATCH_QUEUE_SERIAL);
    });
    dispatch_async(queue, ^{
        NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
        NSDateFormatter *format = [[NSDateFormatter alloc] init];
        format.dateFormat = @"MM-dd HH:mm:ss";
        NSMutableArray *items = [([defaults arrayForKey:kCQReceiveHistoryKey] ?: @[]) mutableCopy];
        [items insertObject:[NSString stringWithFormat:@"%@  %@", [format stringFromDate:NSDate.date], line]
                    atIndex:0];
        if (items.count > 200) [items removeObjectsInRange:NSMakeRange(200, items.count - 200)];
        [defaults setObject:items forKey:kCQReceiveHistoryKey];
    });
}

int64_t CQReceiveRulesDelay(NSDictionary *rules, NSString *session, int64_t fallback) {
    constexpr int64_t kMaximum = 20000;  // 收款只处理 30 秒内的新消息，要留出请求时间。
    for (NSString *line in CQRuleList(rules[@"sessionDelays"])) {
        NSRange split = [line rangeOfString:@"=" options:NSBackwardsSearch];
        if (split.location != NSNotFound &&
            [[line substringToIndex:split.location] isEqualToString:session]) {
            return std::clamp<int64_t>([line substringFromIndex:split.location + 1].longLongValue,
                                       0, kMaximum);
        }
    }
    const int64_t extra = std::clamp<int64_t>(Number(rules[@"randomDelay"], 0), 0, kMaximum);
    if (extra > 0) fallback += arc4random_uniform(static_cast<uint32_t>(extra) + 1);
    return std::clamp<int64_t>(fallback, 0, kMaximum);
}

BOOL CQRecallRulesAllow(NSDictionary *rules, NSString *session) {
    NSString *scope = [session hasSuffix:@"chatroom"] ? @"group"
        : [session hasSuffix:@"@openim"] ? @"openim" : @"private";
    return Flag(rules, scope) && CQRuleAllowsSession(rules, session);
}
