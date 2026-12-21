#import <Foundation/Foundation.h>

#import "CQPatchProfiles.h"

#include <string_view>

NS_ASSUME_NONNULL_BEGIN

/// 隐藏侧边栏和发现页入口，关掉朋友圈广告、鼠标长按语音和输入框统计。
///
/// 不改界面代码，只替换微信自己的判断结果：
///   - 「某个功能要不要显示」的两个查询函数（侧边栏、发现页）；
///   - 按名字读取内部开关的函数，把对应开关当作没有启用；
///   - 读取「视频静音」设置的函数，始终回答静音；
///   - 聊天里「相隔 5 分钟才显示时间」的比较，改成每条都显示。
/// 默认全部关闭。入口在窗口创建时决定，改动后重启微信才完整生效。
typedef NS_ENUM(NSInteger, CQInterfaceKind) {
    CQInterfaceKindFunction,
    CQInterfaceKindFlag,
    CQInterfaceKindShop,
    /// 下面两项是聊天显示，菜单里单独一组。
    CQInterfaceKindVideoMute,
    CQInterfaceKindMessageTime,
    /// 自动下载收到的文件，不受微信 20 MB 的上限限制。
    CQInterfaceKindAutoDownload,
    /// 不响应服务器要求上传崩溃记录和运行日志的命令，并关掉两项统计上报。
    CQInterfaceKindCrashReport,
    /// 非好友的资料卡也显示共同群聊、个性签名等更多信息。
    CQInterfaceKindStrangerDetails,
    /// 置顶聊天不满一屏也显示「折叠置顶聊天」入口。
    CQInterfaceKindStickyFold,
    /// 收到图片（原图）和视频时直接下载，不用点开。
    CQInterfaceKindAutoMedia,
    /// 群聊发言人名字后面加「群主」「管理员」，见 CQGroupRole.h。
    CQInterfaceKindGroupRole,
    /// 群聊里被撤回又留下的消息，发言人名字后面加「已撤回」。需要开着撤回提示。
    CQInterfaceKindRecallMark,
    /// 撤回又留下的消息整行加浅红底色，见 CQGroupRole.h。
    CQInterfaceKindRecallTint,
    /// 朋友圈不显示企业微信联系人（ID 以 @openim 结尾）发的动态。
    CQInterfaceKindHideWeComMoments,
};

typedef struct {
    NSString *key;
    NSString *title;
    CQInterfaceKind kind;
    /// 微信的功能编号，只有 CQInterfaceKindFunction 用。
    int function;
    /// 需要当作 0 的内部开关。
    const char * _Nullable flag;
} CQInterfaceOption;

const CQInterfaceOption *CQInterfaceOptions(size_t *count);
BOOL CQInterfaceOptionEnabled(size_t index);
void CQInterfaceSetOption(size_t index, BOOL enabled);
BOOL CQInterfaceIsChatOption(size_t index);
BOOL CQInterfaceIsFileOption(size_t index);

BOOL CQInterfaceSupportsProfile(const CQPatchProfile * _Nullable profile);
/// 有任何一项打开就安装，全部关闭就卸载。
BOOL CQInterfaceSync(const CQPatchProfile * _Nullable profile, NSError **error);
BOOL CQInterfaceIsInstalled(void);

/// 纯判断，供钩子和测试使用。
bool CQInterfaceHidesFunction(int function);
bool CQInterfaceClearsFlag(std::string_view name);
bool CQInterfaceBlocksUploads(void);
/// 收到消息时的媒体预载是否改为立即下载：只改图片(2/3)和视频(0x20)的 priority 400。
int CQInterfaceMediaPriority(int type, int priority);
bool CQInterfaceMutesSetting(std::string_view key);
/// 企业微信联系人的 ID 以 @openim 结尾。
bool CQInterfaceIsWeComUser(std::string_view user);
/// 开关打开且发布人是企业微信联系人时，这条朋友圈动态要藏起来。
bool CQInterfaceHidesMoment(std::string_view author);
/// 要替换的布尔或整数设置。返回 true 时 *value 是替换值。
bool CQInterfaceOverridesSetting(std::string_view key, int *value);

NS_ASSUME_NONNULL_END
