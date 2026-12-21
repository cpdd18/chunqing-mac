#import <Foundation/Foundation.h>

#import "CQPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

/// 收藏语音转发：让微信「收藏」里的语音可以走原生转发，接收方看到的是语音消息。
///
/// 微信在三处挡住了收藏语音，这里对应改三处，必须同时成立：
///   1. 收藏右键菜单：语音视图模型清掉了「转发」位，改成 nop。
///   2. 收藏 → 消息转换：语音直接返回错误码，改为用本地 silk 构造语音消息。
///   3. 按收件人克隆消息：语音类沿用基类克隆，会丢掉语音数据；
///      只给我们构造的消息换一份私有虚表，录音发送的消息不受影响。
/// 选择会话、确认和发送都是微信自己的流程，插件不会自动发送。
BOOL CQFavoriteVoiceSupportsProfile(const CQPatchProfile * _Nullable profile);

/// 全部入口字节都对上才写入，中途失败会撤回已写入的部分。
BOOL CQFavoriteVoiceInstall(const CQPatchProfile *profile, NSError **error);
BOOL CQFavoriteVoiceUninstall(NSError **error);
BOOL CQFavoriteVoiceIsInstalled(void);

NS_ASSUME_NONNULL_END
