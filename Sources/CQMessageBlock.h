#import <Foundation/Foundation.h>

#import "CQPatchProfiles.h"

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const kCQMessageBlockEnabledDefaultsKey;
FOUNDATION_EXPORT NSString *const kCQMessageBlockSessionsDefaultsKey;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypesDefaultsKey;
FOUNDATION_EXPORT NSString *const kCQMessageBlockSessionTypesDefaultsKey;
FOUNDATION_EXPORT NSString *const kCQMessageBlockShowTipDefaultsKey;

FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeText;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeRefer;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeImage;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeVoice;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeVideo;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeEmoticon;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypePat;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeFile;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeContact;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeLocation;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeChatRecord;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeLink;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeMusic;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeRedPacket;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeTransfer;
FOUNDATION_EXPORT NSString *const kCQMessageBlockTypeOther;

/// 消息屏蔽：在微信把收到的消息写入本地库、刷新会话列表和发通知之前，
/// 对命中的联系人或群返回「需要过滤」。配置按会话 ID 保存，只影响别人发来的
/// 消息；当前账号自己发出的消息不会进入过滤。
BOOL CQMessageBlockSupportsProfile(const CQPatchProfile * _Nullable profile);
BOOL CQMessageBlockInstall(const CQPatchProfile *profile, NSError **error);
BOOL CQMessageBlockUninstall(NSError **error);
BOOL CQMessageBlockIsInstalled(void);

BOOL CQMessageBlockEnabled(void);
void CQMessageBlockSetEnabled(BOOL enabled);

/// 已屏蔽的会话 ID，去重并保持用户添加顺序。
NSArray<NSString *> *CQMessageBlockSessions(void);
BOOL CQMessageBlockIsSessionBlocked(NSString *session);
BOOL CQMessageBlockValidSessionID(NSString * _Nullable session);
/// 返回 NO 表示会话 ID 为空、格式无效，或达到上限。
BOOL CQMessageBlockSetSessionBlocked(NSString *session, BOOL blocked);
/// 用这份名单替换已屏蔽会话。非法 ID 会跳过；有效项超过 256 个时不写并返回 NO。
BOOL CQMessageBlockReplaceSessions(NSArray<NSString *> * _Nullable sessions);
void CQMessageBlockClearSessions(void);

/// 与手机版相同的类型顺序。未保存任何类型时表示全部类型。
NSArray<NSString *> *CQMessageBlockAllTypeKeys(void);
NSString *CQMessageBlockTitleForTypeKey(NSString * _Nullable typeKey);
NSString *CQMessageBlockTypeSummary(void);
NSArray<NSString *> *CQMessageBlockSelectedTypes(void);
void CQMessageBlockSetSelectedTypes(NSArray<NSString *> * _Nullable types);
BOOL CQMessageBlockTypeIsSelected(NSString * _Nullable typeKey);

/// 这个会话有没有单独指定类型。没有时跟随全局「屏蔽类型」。
BOOL CQMessageBlockSessionUsesCustomTypes(NSString * _Nullable session);
/// 单独指定的类型。没有单独指定时返回 nil。空数组表示这个会话一种都不挡。
NSArray<NSString *> * _Nullable CQMessageBlockCustomTypesForSession(NSString * _Nullable session);
/// types 为 nil 时取消单独指定，改回跟随全局。空数组表示一种都不挡。
void CQMessageBlockSetCustomTypesForSession(NSString *session,
                                             NSArray<NSString *> * _Nullable types);
/// 单独指定优先。没有单独指定时用全局类型；全局为空表示全部类型。
BOOL CQMessageBlockTypeIsSelectedForSession(NSString * _Nullable session,
                                             NSString * _Nullable typeKey);

/// 命中后是否在会话里留下一条系统提示。默认关闭，关闭时直接丢弃、不留痕迹。
BOOL CQMessageBlockShowTip(void);
void CQMessageBlockSetShowTip(BOOL show);

/// 是否连自己在其他设备上发出的消息也按同样的会话和类型拦截。默认关闭。
BOOL CQMessageBlockIncludesSelf(void);
void CQMessageBlockSetIncludesSelf(BOOL enabled);

/// 10000/10002 返回 nil，调用方应放行。无法识别的业务消息归入「其他」。
NSString * _Nullable CQMessageBlockTypeKeyForMessageType(uint32_t messageType,
                                                         NSString * _Nullable content);

/// 根据消息对象上的 fromUsr / toUsr 解析会话。自己发出的消息返回 nil。
NSString * _Nullable CQMessageBlockResolveSession(NSString * _Nullable fromUser,
                                                   NSString * _Nullable toUser,
                                                   NSString * _Nullable selfUser);

/// 从最近会话和已经见过的联系人里多选要屏蔽的人或群，也可以手填用户名。
/// 不读取微信数据库。
void CQMessageBlockPresentPicker(void);

/// 过滤桩只读已经解析好的消息。屏蔽提示改的是解析前的源记录，不改半成品消息。
#ifdef __cplusplus
extern "C" {
#endif
BOOL CQMessageBlockShouldFilterMessageObject(const void * _Nullable message);
void CQMessageBlockPrepareSource(void * _Nullable source);
#ifdef __cplusplus
}
#endif

NS_ASSUME_NONNULL_END
