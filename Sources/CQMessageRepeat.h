#import <Foundation/Foundation.h>

#import "CQPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

/// 消息复读：在 270135 的消息长按菜单顶部追加「复读」。
/// 构建菜单时复制当前 MessageData 快照，点击后交给微信原生转发提交链，
/// 将文字、语音、图片、视频、文件/链接、表情等原消息发回当前会话。
BOOL CQMessageRepeatSupportsProfile(const CQPatchProfile * _Nullable profile);
BOOL CQMessageRepeatInstall(const CQPatchProfile *profile, NSError **error);
BOOL CQMessageRepeatUninstall(NSError **error);
BOOL CQMessageRepeatIsInstalled(void);


/// 消息解密复用同一个消息右键菜单构建 Hook，避免与消息复读冲突。
BOOL CQMessageRepeatInstallDecrypt(const CQPatchProfile *profile, NSError **error);
BOOL CQMessageRepeatUninstallDecrypt(NSError **error);
BOOL CQMessageRepeatIsDecryptInstalled(void);

/// 补全聊天右键菜单缺失图标，独立开关控制，复用同一个菜单构建 Hook。
BOOL CQMessageRepeatInstallMenuIconFill(const CQPatchProfile *profile, NSError **error);
BOOL CQMessageRepeatUninstallMenuIconFill(NSError **error);
BOOL CQMessageRepeatIsMenuIconFillInstalled(void);

/// 表情保存本地同样复用同一个消息右键菜单构建 Hook，在表情消息右键菜单中追加「保存本地」。
BOOL CQMessageRepeatInstallEmoticonSave(const CQPatchProfile *profile, NSError **error);
BOOL CQMessageRepeatUninstallEmoticonSave(NSError **error);
BOOL CQMessageRepeatIsEmoticonSaveInstalled(void);

void CQPresentFavorites(void);
/// 把转发夹第 index 条（从 0 开始）用微信转发发给 recipient。只在主线程调用；
/// 需要「消息复读」已开启。转发夹只在内存里，重启微信后为空。
BOOL CQMessageRepeatSendTemporaryFavorite(size_t index, NSString *recipient);

NS_ASSUME_NONNULL_END
