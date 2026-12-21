#import "CQPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const kCQRedPacketPrivateKey;
FOUNDATION_EXPORT NSString *const kCQRedPacketGroupKey;
FOUNDATION_EXPORT NSString *const kCQTransferAccountKey;
FOUNDATION_EXPORT NSString *const kCQTransferPrivateAccountKey;
FOUNDATION_EXPORT NSString *const kCQTransferGroupAccountKey;
/// 领取延迟（毫秒，NSNumber）。
FOUNDATION_EXPORT NSString *const kCQAutoReceiveDelayKey;
/// 领取成功后自动回复文本（NSString）。红包和转账各自独立，空表示不回复。
FOUNDATION_EXPORT NSString *const kCQAutoReceivePacketReplyKey;
FOUNDATION_EXPORT NSString *const kCQAutoReceiveTransferReplyKey;
/// 收到红包或转账时发系统通知（BOOL，默认关闭）。只提醒，不领取。
FOUNDATION_EXPORT NSString *const kCQPayAlertKey;

BOOL CQAutoReceiveSupportsProfile(const CQPatchProfile * _Nullable profile);
BOOL CQTransferReceiveSupportsProfile(const CQPatchProfile * _Nullable profile);
BOOL CQAutoReceiveEnabledForKey(NSString *key);
NSData * _Nullable CQAutoReceiveAccountToken(void);
/// 同上，但把失败原因写入 error，便于菜单给出准确提示。
NSData * _Nullable CQAutoReceiveAccountTokenWithError(NSError * _Nullable * _Nullable error);
/// 读取/写入领取延迟与自动回复；写入在主线程调用。
int64_t CQAutoReceiveDelayMilliseconds(void);
void CQAutoReceiveSetDelayMilliseconds(int64_t milliseconds);
NSString * _Nullable CQAutoReceiveReplyText(BOOL transfer);
void CQAutoReceiveSetReplyText(NSString * _Nullable text, BOOL transfer);
/// 最近一次红包/转账处理状态（用于菜单提示），没有记录时返回 nil。
NSString * _Nullable CQAutoReceiveStatusText(BOOL transfer);
BOOL CQAutoReceiveConfigure(const CQPatchProfile * _Nullable profile,
                             NSData * _Nullable privatePacketAccount,
                             NSData * _Nullable groupPacketAccount,
                             NSData * _Nullable privateTransferAccount,
                             NSData * _Nullable groupTransferAccount,
                             NSError * _Nullable * _Nullable error);
void CQAutoReceiveObserveFinalizedObject(const void *object, uint32_t mode);
/// 打开或关闭到账提醒。要先装好消息捕获；主线程调用。不支持时关闭并写 error。
BOOL CQPayAlertConfigure(const CQPatchProfile * _Nullable profile, BOOL enabled,
                         NSError * _Nullable * _Nullable error);
/// 写入自动收款诊断日志（沙箱临时目录 chunqing-autoreceive.log）。
void CQAutoReceiveDebugLog(NSString *message);

NS_ASSUME_NONNULL_END
