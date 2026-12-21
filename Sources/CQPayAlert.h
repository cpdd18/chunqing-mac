#import <Foundation/Foundation.h>

#include <string>
#include <string_view>

NS_ASSUME_NONNULL_BEGIN

/// 收到红包或转账时发系统通知，不领取。判断只看消息正文，供钩子和测试共用。
typedef NS_ENUM(NSInteger, CQPayAlertKind) {
    CQPayAlertKindNone = 0,
    CQPayAlertKindRedPacket,
    CQPayAlertKindTransfer,
};

/// 读 <tag>值</tag>，去掉 CDATA。没有或太长时返回空串。
std::string CQPayAlertField(std::string_view xml, std::string_view tag);
/// 红包：带 wcpayinfo 和 receivehongbao。转账：paysubtype 为 1（待收款），
/// 收款人是 account。account 为空时不认转账。
CQPayAlertKind CQPayAlertClassify(std::string_view content, std::string_view account);
/// 「收到红包「恭喜发财」，来自 某群 · 某人」。title、amount 可为空。
NSString *CQPayAlertBody(CQPayAlertKind kind, NSString *from, NSString * _Nullable title,
                         NSString * _Nullable amount);

NS_ASSUME_NONNULL_END
