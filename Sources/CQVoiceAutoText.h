#import <Foundation/Foundation.h>

#import "CQPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const kCQVoiceAutoTextPrivateEnabledKey;
FOUNDATION_EXPORT NSString *const kCQVoiceAutoTextGroupEnabledKey;
FOUNDATION_EXPORT NSString *const kCQVoiceAutoTextIgnoreSelfEnabledKey;

/// 270351 气泡进入可转文字状态后，走微信自己的「转文字」。
/// 地址或字节对不上时保持关闭，不猜入口。
BOOL CQVoiceAutoTextSupportsProfile(const CQPatchProfile * _Nullable profile);

BOOL CQVoiceAutoTextInstall(const CQPatchProfile *profile, NSError **error);
BOOL CQVoiceAutoTextUninstall(NSError **error);
BOOL CQVoiceAutoTextIsInstalled(void);

NS_ASSUME_NONNULL_END
