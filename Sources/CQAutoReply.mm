#import "CQAutoReply.h"
#import "CQProcess.h"

#import "CQContactName.h"
#import "CQLibcppString.h"
#import "CQMessageRepeat.h"
#import "CQMessageCapture.h"
#import "CQOriginalID.h"
#import "CQRecallNotify.h"
#import "CQRules.h"

#include <atomic>
#include <ctime>
#include <cstring>
#include <mutex>

namespace {

constexpr int64_t kFreshSeconds = 30;
constexpr NSUInteger kMaxPerMinute = 6;
constexpr size_t kMaxText = 8192;
constexpr size_t kFromOffset = 0x18;
constexpr size_t kToOffset = 0x30;
constexpr size_t kSenderOffset = 0x48;

struct Offsets {
    uint64_t type, serverID, content, push, created;
};

std::mutex gOffsetMutex;
Offsets gOffsets = {};
std::atomic_bool gActive(false);

// 以下状态只在 Queue() 上访问。
NSMutableOrderedSet<NSNumber *> *gSeen;
NSMutableDictionary<NSString *, NSNumber *> *gCooldown;
NSMutableDictionary<NSString *, NSMutableArray<NSNumber *> *> *gRecent;
NSMutableDictionary<NSString *, NSNumber *> *gRotation;
NSMutableArray<NSString *> *gLog;

dispatch_queue_t Queue() {
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("com.chunqing.mac.auto-reply", DISPATCH_QUEUE_SERIAL);
        gSeen = [NSMutableOrderedSet orderedSet];
        gCooldown = [NSMutableDictionary dictionary];
        gRecent = [NSMutableDictionary dictionary];
        gRotation = [NSMutableDictionary dictionary];
        gLog = [NSMutableArray array];
    });
    return queue;
}

NSString *ReadText(const uint8_t *address) {
    uint8_t raw[24];
    if (!CQSafeRead(address, raw, sizeof(raw))) return nil;
    CQLibcppStringView view = CQInspectLibcppString(raw);
    if (!view.valid || view.length > kMaxText) return nil;
    if (view.length == 0) return @"";
    NSMutableData *bytes = [NSMutableData dataWithLength:view.length];
    if (!CQSafeRead(view.data, bytes.mutableBytes, view.length)) return nil;
    return [[NSString alloc] initWithData:bytes encoding:NSUTF8StringEncoding];
}

void Record(NSString *line) {
    static NSDateFormatter *format;
    if (!format) {
        format = [[NSDateFormatter alloc] init];
        format.dateFormat = @"HH:mm:ss";
    }
    [gLog insertObject:[NSString stringWithFormat:@"%@  %@", [format stringFromDate:NSDate.date], line]
               atIndex:0];
    if (gLog.count > 100) [gLog removeLastObject];
}

NSString *PickReply(NSDictionary *rule, NSString *identifier) {
    NSArray<NSString *> *replies = CQRuleList(
        [rule[@"replies"] componentsSeparatedByString:@"\n"]);
    if (replies.count < 2) return replies.firstObject;
    if ([rule[@"order"] isEqual:@"random"]) {
        return replies[arc4random_uniform(static_cast<uint32_t>(replies.count))];
    }
    const NSUInteger index = gRotation[identifier].unsignedIntegerValue % replies.count;
    gRotation[identifier] = @(index + 1);
    return replies[index];
}

void HandleMessage(CQIncomingMessage *message) {
    NSNumber *key = @(message.serverID);
    if ([gSeen containsObject:key]) return;
    [gSeen addObject:key];
    if (gSeen.count > 2000) [gSeen removeObjectAtIndex:0];

    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    NSDictionary *rule = CQAutoReplyMatch([defaults arrayForKey:kCQAutoReplyRulesKey],
                                           CQRuleList([defaults objectForKey:kCQAutoReplyExcludeKey]),
                                           message, CQRuleMinuteNow());
    if (!rule) return;

    NSString *title = [rule[@"name"] length] ? rule[@"name"] : @"未命名规则";
    NSString *identifier = [NSString stringWithFormat:@"%@|%@", rule[@"id"] ?: title, message.session];
    NSString *name = CQContactNameDisplay(message.sender.length ? message.sender : message.session);
    NSString *where = CQContactNameDisplay(message.session);
    if (where.length == 0) where = message.session;
    const double now = NSProcessInfo.processInfo.systemUptime;
    // 默认 10 秒冷却，避免两个自动回复互相触发。
    const double cooldown = rule[@"cooldown"] ? MAX(0, [rule[@"cooldown"] doubleValue]) : 10;
    NSNumber *last = gCooldown[identifier];
    if (last && now - last.doubleValue < cooldown) {
        Record([NSString stringWithFormat:@"%@ 命中「%@」，冷却中，未回复", where, title]);
        return;
    }
    NSMutableArray<NSNumber *> *recent = gRecent[message.session] ?: [NSMutableArray array];
    while (recent.count && now - recent.firstObject.doubleValue > 60) [recent removeObjectAtIndex:0];
    if (recent.count >= kMaxPerMinute) {
        Record([NSString stringWithFormat:@"%@ 一分钟内已回复 %lu 条，暂停", where,
                                          (unsigned long)kMaxPerMinute]);
        return;
    }
    NSString *reply = PickReply(rule, identifier);
    if (reply.length == 0) return;
    if (gCooldown.count > 2000) [gCooldown removeAllObjects];
    gCooldown[identifier] = @(now);
    [recent addObject:@(now)];
    gRecent[message.session] = recent;

    NSDateFormatter *clock = [[NSDateFormatter alloc] init];
    clock.dateFormat = @"HH:mm";
    NSString *body = CQRuleRender(reply, @{
        @"name": name ?: @"", @"content": message.text ?: @"",
        @"time": [clock stringFromDate:NSDate.date],
    });
    NSString *session = message.session;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, CQAutoReplyDelay(rule, body) * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        // 等待期间关掉开关就不再发送。
        if (!gActive.load() || !CQAutoReplyEnabled()) return;
        // {转发夹N}：改用微信转发发出转发夹里的那条消息（图片、语音、视频等）。
        const NSInteger favorite = CQAutoReplyFavoriteIndex(body);
        NSString *result = nil;
        if (favorite >= 0) {
            const BOOL sent = CQMessageRepeatSendTemporaryFavorite((size_t)favorite, session);
            result = sent ? [NSString stringWithFormat:@"已提交转发夹第 %ld 条", (long)favorite + 1]
                          : [NSString stringWithFormat:@"转发夹第 %ld 条发送失败（需开启消息复读，"
                                                       @"且转发夹里有这一条）", (long)favorite + 1];
        } else {
            result = CQRecallNotifySendTextToSession(session, body) ? @"已提交发送" : @"发送失败";
        }
        dispatch_async(Queue(), ^{
            Record([NSString stringWithFormat:@"%@ 命中「%@」，%@", where, title, result]);
        });
    });
}

}  // namespace

BOOL CQAutoReplySupportsProfile(const CQPatchProfile *profile) {
    return profile && CQMessageCaptureSupportsProfile(profile) &&
           CQRecallNotifySupportsProfile(profile) && profile->messageServerIDOffset &&
           profile->messageTypeOffset && profile->messageContentOffset &&
           profile->messageCreateTimeSecOffset;
}

BOOL CQAutoReplyEnabled(void) {
    return [NSUserDefaults.standardUserDefaults boolForKey:kCQAutoReplyEnabledKey];
}

void CQAutoReplySetEnabled(BOOL enabled) {
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kCQAutoReplyEnabledKey];
}

void CQAutoReplyConfigure(const CQPatchProfile *profile) {
    const BOOL supported = CQAutoReplySupportsProfile(profile);
    if (supported) {
        std::lock_guard<std::mutex> lock(gOffsetMutex);
        gOffsets = {profile->messageTypeOffset, profile->messageServerIDOffset,
                    profile->messageContentOffset, profile->messagePushOffset,
                    profile->messageCreateTimeSecOffset};
    }
    gActive.store(supported);
}

void CQAutoReplyObserveObject(const void *object) {
    if (!object || !gActive.load()) return;
    @autoreleasepool {
        Offsets offsets;
        {
            std::lock_guard<std::mutex> lock(gOffsetMutex);
            offsets = gOffsets;
        }
        const auto *base = static_cast<const uint8_t *>(object);
        uint32_t type = 0, created = 0;
        uint64_t serverID = 0;
        if (!CQSafeRead(base + offsets.type, &type, sizeof(type)) ||
            !CQSafeRead(base + offsets.created, &created, sizeof(created)) ||
            !CQSafeRead(base + offsets.serverID, &serverID, sizeof(serverID)) || serverID == 0) return;
        // 启动时会回放历史消息，先按时间挡掉，再读正文。
        const int64_t age = static_cast<int64_t>(std::time(nullptr)) - created;
        if (created == 0 || age > kFreshSeconds || age < -5) return;
        if (type != 1 && type != 49 && type != 10002) return;

        NSString *from = ReadText(base + kFromOffset), *to = ReadText(base + kToOffset);
        NSString *content = ReadText(base + offsets.content);
        NSString *selfID = CQOriginalIDSelfWXID();
        // 不知道自己是谁时无法区分自己发的消息，宁可不回。
        if (from.length == 0 || content == nil || selfID.length == 0 ||
            [from isEqualToString:selfID] || ![to isEqualToString:selfID]) return;
        NSString *sender = ReadText(base + kSenderOffset) ?: @"";
        if ([sender isEqualToString:selfID] || [from hasPrefix:@"gh_"] ||
            [@[@"filehelper", @"weixin", @"newsapp", @"fmessage"] containsObject:from]) return;

        CQIncomingMessage *message = [CQIncomingMessage new];
        message.session = from;
        message.group = [from hasSuffix:@"chatroom"];
        message.serverID = serverID;
        if (type == 1) {
            if (message.group) {
                NSRange split = [content rangeOfString:@":\n"];
                if (split.location != NSNotFound && split.location < 96) {
                    if (sender.length == 0) sender = [content substringToIndex:split.location];
                    if ([sender isEqualToString:[content substringToIndex:split.location]]) {
                        content = [content substringFromIndex:NSMaxRange(split)];
                    }
                }
                NSString *push = offsets.push ? ReadText(base + offsets.push) : nil;
                message.mentionsAll = [content containsString:@"@所有人"];
                message.mentionsMe = [push containsString:@"@了你"] || [push containsString:@"@你"];
            }
            message.text = content;
        } else {
            // 拍一拍：被拍的必须是自己。
            NSRange patted = [content rangeOfString:@"<pattedusername>"];
            if (patted.location == NSNotFound) return;
            NSString *rest = [content substringFromIndex:NSMaxRange(patted)];
            rest = [rest stringByReplacingOccurrencesOfString:@"<![CDATA[" withString:@""];
            if (![rest hasPrefix:selfID] ||
                [content containsString:[NSString stringWithFormat:@"<fromusername>%@<", selfID]]) return;
            message.pat = YES;
            message.text = @"";
        }
        message.sender = sender.length ? sender : (message.group ? @"" : from);
        dispatch_async(Queue(), ^{
            @autoreleasepool {
                HandleMessage(message);
            }
        });
    }
}

NSArray<NSString *> *CQAutoReplyLog(void) {
    __block NSArray<NSString *> *copy;
    dispatch_sync(Queue(), ^{
        copy = [gLog copy];
    });
    return copy;
}
