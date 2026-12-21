#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 自动回复、收款规则和撤回范围的纯逻辑。不碰微信内存，可离线测试。
/// 设置都是普通字典，字段缺失时按默认值处理，随配置一起导出。
FOUNDATION_EXPORT NSString *const kCQAutoReplyEnabledKey;
FOUNDATION_EXPORT NSString *const kCQAutoReplyRulesKey;
FOUNDATION_EXPORT NSString *const kCQAutoReplyExcludeKey;
FOUNDATION_EXPORT NSString *const kCQReceiveRulesKey;
FOUNDATION_EXPORT NSString *const kCQRecallRulesKey;
FOUNDATION_EXPORT NSString *const kCQMenuTitleKey;

@interface CQIncomingMessage : NSObject
@property(nonatomic, copy) NSString *session;
@property(nonatomic, copy) NSString *sender;
@property(nonatomic, copy) NSString *text;
@property(nonatomic, assign) uint64_t serverID;
@property(nonatomic, assign) BOOL group;
@property(nonatomic, assign) BOOL mentionsMe;
@property(nonatomic, assign) BOOL mentionsAll;
@property(nonatomic, assign) BOOL pat;
@end

/// 每行或逗号、分号分隔的一组值，去空去重并保持顺序。
NSArray<NSString *> *CQRuleList(id _Nullable value);
/// start、end 是 "HH:mm"。任意一个无效表示没有时间段；允许跨零点，含开始不含结束。
BOOL CQRuleInWindow(NSString * _Nullable start, NSString * _Nullable end, NSInteger minute);
BOOL CQRuleHasWindow(NSString * _Nullable start, NSString * _Nullable end);
NSInteger CQRuleMinuteNow(void);
/// mode：0 不限，1 仅名单内，2 排除名单内。
BOOL CQRuleAllowsSession(NSDictionary * _Nullable rules, NSString *session);

/// 第一条命中的启用规则。没有命中返回 nil。
NSDictionary * _Nullable CQAutoReplyMatch(NSArray * _Nullable rules,
                                          NSArray<NSString *> * _Nullable excluded,
                                          CQIncomingMessage *message,
                                          NSInteger minute);
/// 规则保存前的检查，可用返回 nil，否则返回原因。
NSString * _Nullable CQAutoReplyProblem(NSDictionary *rule);
/// 发送前的等待毫秒数。「拟人」按回复长度估算打字时间，再加随机量。
int64_t CQAutoReplyDelay(NSDictionary *rule, NSString *reply);
/// 一条回复正好是 {转发夹N} 时返回 N-1（N 为 1..20），表示改发转发夹里的第 N 条；否则返回 -1。
NSInteger CQAutoReplyFavoriteIndex(NSString *reply);
NSString *CQRuleRender(NSString *text, NSDictionary<NSString *, NSString *> *values);

/// 红包、转账是否允许自动领取。title 是红包祝福语或转账说明。
BOOL CQReceiveRulesAllow(NSDictionary * _Nullable rules, NSString *session,
                          NSString * _Nullable title, NSInteger minute);
/// 领取记录，新的在前，最多 200 条。只存本机，不随配置导出。
FOUNDATION_EXPORT NSString *const kCQReceiveHistoryKey;
void CQReceiveHistoryAdd(NSString *line);
/// 单个会话的延迟（每行 "会话ID=毫秒"）优先，否则用 fallback 加随机量。
int64_t CQReceiveRulesDelay(NSDictionary * _Nullable rules, NSString *session, int64_t fallback);

BOOL CQRecallRulesAllow(NSDictionary * _Nullable rules, NSString *session);

NS_ASSUME_NONNULL_END
