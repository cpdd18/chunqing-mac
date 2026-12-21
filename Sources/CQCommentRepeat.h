#import <Foundation/Foundation.h>

#import "CQPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

/// 朋友圈评论复读。270351、270390 和 270604 的评论长按菜单在原菜单返回后把「复读」放到第一项。
/// 点击后走微信自己的评论发送入口，把这条评论的文字再发到同一条朋友圈。
/// 不走聊天消息转发。没有登记入口的构建（含 270135）开关保持关闭。
BOOL CQCommentRepeatSupportsProfile(const CQPatchProfile * _Nullable profile);
BOOL CQCommentRepeatInstall(const CQPatchProfile *profile, NSError **error);
BOOL CQCommentRepeatUninstall(NSError **error);
BOOL CQCommentRepeatIsInstalled(void);

NS_ASSUME_NONNULL_END
