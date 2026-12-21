#import <Foundation/Foundation.h>

#include <memory>
#include <string>

NS_ASSUME_NONNULL_BEGIN

/// 临时收藏转发夹：聊天消息的内存快照，最多 20 条，不落盘。
/// 与微信自己的「收藏」无关（那部分见 CQFavoriteVoice）。
/// 这里只管列表和界面；消息怎么复制、怎么提交由 CQMessageRepeat 负责。
struct CQTemporaryFavorite {
    /// 消息快照，内容对本模块不透明。
    std::shared_ptr<void> message;
    std::string session;
    uint64_t sourceID = 0;
    uint32_t type = 0;
};

typedef NS_ENUM(NSInteger, CQTemporaryFavoriteAddResult) {
    CQTemporaryFavoriteAdded = 0,
    CQTemporaryFavoriteDuplicate,
    CQTemporaryFavoriteFull,
};

/// 消息类型的显示名。不支持收藏的类型返回 nil。
NSString * _Nullable CQTemporaryFavoriteTypeName(uint32_t type);

CQTemporaryFavoriteAddResult CQTemporaryFavoritesAdd(const CQTemporaryFavorite &favorite,
                                                       NSString *label);
size_t CQTemporaryFavoritesCount(void);
/// 取第 index 条（从 0 开始）给自动回复用。不弹窗；账号已经换了或没有这一条时返回 NO。
BOOL CQTemporaryFavoritesCopy(size_t index, CQTemporaryFavorite *out);
void CQTemporaryFavoritesClear(void);

/// 弹窗收藏一条消息。isActive 在弹窗关闭后再问一次复读是否仍开着。
void CQTemporaryFavoritesPromptSave(const CQTemporaryFavorite &favorite,
                                     BOOL (^isActive)(void));

/// 弹出转发夹。用户选好收件人并确认后才调用 submit。
void CQTemporaryFavoritesPresent(BOOL (^isActive)(void),
                                  BOOL (^submit)(const CQTemporaryFavorite &favorite,
                                                 NSString *recipient));

NS_ASSUME_NONNULL_END
