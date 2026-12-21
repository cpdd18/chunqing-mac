#import <Foundation/Foundation.h>
#import "CQPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

/// 自动回复：在消息捕获点识别新消息，命中规则后用撤回通知的发送通道回一条文字。
/// 默认关闭。只处理别人在 30 秒内发来的消息，同一会话每分钟最多回 6 条。
BOOL CQAutoReplySupportsProfile(const CQPatchProfile * _Nullable profile);
BOOL CQAutoReplyEnabled(void);
void CQAutoReplySetEnabled(BOOL enabled);
/// 捕获与发送就绪后由同步流程调用。profile 为空表示停用。
void CQAutoReplyConfigure(const CQPatchProfile * _Nullable profile);
/// 必须同步返回，不保留 object。
void CQAutoReplyObserveObject(const void * _Nullable object);
/// 最近 100 条处理记录，新的在前。只在内存里，不写磁盘。
NSArray<NSString *> *CQAutoReplyLog(void);

NS_ASSUME_NONNULL_END
