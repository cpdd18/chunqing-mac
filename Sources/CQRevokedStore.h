#import <Foundation/Foundation.h>

#include <cstdint>

NS_ASSUME_NONNULL_BEGIN

/// 被对方撤回、又被防撤回留下的消息的服务器 ID。
/// 撤回提示钩子记下，「撤回消息名字后加标记」读取。存在偏好里，重启后历史消息也能认出来，
/// 只留最近 kCQRevokedStoreLimit 条。0 不记。
constexpr size_t kCQRevokedStoreLimit = 5000;

void CQRevokedStoreRemember(uint64_t serverID);
bool CQRevokedStoreContains(uint64_t serverID);
/// 测试用：清空内存和偏好里的记录。
void CQRevokedStoreReset(void);

NS_ASSUME_NONNULL_END
