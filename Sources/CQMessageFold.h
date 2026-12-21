#import <Foundation/Foundation.h>

#import "CQPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

/// 这一构建登记了长消息折叠入口才返回 YES。没登记时菜单置灰，不猜地址。
BOOL CQMessageFoldSupportsProfile(const CQPatchProfile *profile);

/// 关掉长消息折叠：满 8 个字就截成前 7 个字并接上「…更多」的那次跳转不再走。
/// 序言窗口不对、构建未登记或 wechat.dylib 还没加载时不写内存。
BOOL CQMessageFoldInstall(const CQPatchProfile *profile, NSError **error);

/// 把那条跳转恢复成进入前的字节。
BOOL CQMessageFoldUninstall(NSError **error);

BOOL CQMessageFoldIsInstalled(void);

NS_ASSUME_NONNULL_END
