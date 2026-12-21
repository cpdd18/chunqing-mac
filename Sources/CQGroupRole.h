#import <Foundation/Foundation.h>

#import "CQPatchProfiles.h"

#include <string>
#include <string_view>
#include <vector>

NS_ASSUME_NONNULL_BEGIN

/// 群聊里发言人名字后面加「群主」「管理员」，被撤回又留下的消息再加「已撤回」。
///
/// 微信把每个群的群主和成员列表存在 contact.db 的 chat_room 表里，
/// 成员标志带 0x800 的是管理员。插件记下群资料存储对象（登录时构造），
/// 写名字前按群 ID 读一次，结果缓存一分钟。
///
/// 存储对象在登录时创建，所以打开开关后要重启微信，或者打开一次群资料，才有标识。
/// 撤回标记看消息 +0x120+0x90 的服务器 ID 是否在 CQRevokedStore 里，私聊不显示名字所以没有。
/// 撤回底色在微信排好每一行消息后（行 +0x258 是消息）给整行加一层浅红，私聊群聊都有。
/// 行原本有样式表（不是插件加的）就不碰。
/// 行会被拿来显示别的消息，所以记下每行上色时的消息，换了消息就把样式表清掉。
typedef NS_ENUM(NSInteger, CQGroupRoleKind) {
    CQGroupRoleKindNone = 0,
    CQGroupRoleKindAdmin,
    CQGroupRoleKindOwner,
};

/// 成员标志里表示管理员的位。
constexpr uint32_t CQGroupRoleAdminFlag = 0x800;

struct CQGroupRoleRoom {
    std::string owner;
    std::vector<std::string> admins;
};

/// 纯判断，供钩子和测试使用。
CQGroupRoleKind CQGroupRoleOf(std::string_view member, const CQGroupRoleRoom &room);
/// 「名字 · 群主 · 已撤回」。没有身份也没撤回时原样返回。
std::string CQGroupRoleDecorate(std::string_view name, CQGroupRoleKind kind, bool revoked);
/// 三个开关分别控制身份标识、撤回名字标记和撤回底色，任一打开就要安装钩子。
void CQGroupRoleSetOptions(bool roles, bool recallMark, bool recallTint);
/// 撤回底色用的样式表：只给这个名字的消息行上色，不影响行里的子控件。
/// 微信的消息行叫 chat_bubble_item_view；名字为空时插件起名 ChunqingRecalled。
/// 名字里只能有字母、数字和下划线，否则返回空串，不上色。
extern const char CQGroupRoleTintName[];
std::string CQGroupRoleTintStyle(std::string_view rowName);
/// 底色，0xRRGGBBAA。默认浅红 0xFA515124（透明度约 0.14）。保存在 kCQRecallTintColorKey。
FOUNDATION_EXPORT NSString *const kCQRecallTintColorKey;
constexpr uint32_t CQGroupRoleDefaultTintColor = 0xFA515124;
void CQGroupRoleSetTintColor(uint32_t rgba);
uint32_t CQGroupRoleTintColor(void);
/// 「#FA5151」或「#FA515124」→ 0xRRGGBBAA，不带透明度时用默认透明度。读不懂返回 0。
uint32_t CQGroupRoleParseTintColor(NSString *text);
/// 一行要不要换样式：要上色但还没为这条消息上过，或者上过色但这条没撤回。
/// tintedID 是这一行上次上色时的消息服务器 ID，没上过为 0。
typedef NS_ENUM(NSInteger, CQGroupRoleTintAction) {
    CQGroupRoleTintActionKeep = 0,
    CQGroupRoleTintActionApply,
    CQGroupRoleTintActionClear,
};
CQGroupRoleTintAction CQGroupRoleTintActionFor(bool enabled, uint64_t serverID, bool revoked, uint64_t tintedID);
/// 从微信的群资料对象里读群主和管理员。对象 +0x8 群 ID、+0x20 群主，
/// +0x50 是成员列表消息：+0x8 列表块、+0x10 个数；块 +0x8 起是成员指针，
/// 成员 +0x8 是 ID（低两位是标记），+0x20 是标志。群 ID 对不上时返回 false。
bool CQGroupRoleParseRoom(const void *object, std::string_view roomID, CQGroupRoleRoom &room);

BOOL CQGroupRoleInstall(const CQGroupRoleSites * _Nullable sites, uintptr_t slide, NSError **error);
BOOL CQGroupRoleUninstall(NSError **error);
BOOL CQGroupRoleIsInstalled(void);

NS_ASSUME_NONNULL_END
