#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 每个微信账号各用一份纯情助手设置（默认关闭）。
/// 正在用的仍是原来那些键；换账号时先把它们存到旧账号名下，再换上新账号的。
/// 账号只以哈希保存，不写原始 wxid。
FOUNDATION_EXPORT NSString *const kCQAccountProfilesEnabledKey;

/// 切换到 account。新账号第一次出现时沿用当前设置。真的换了设置才返回 YES。
BOOL CQAccountProfileActivate(NSUserDefaults *defaults, NSString *account);

/// 打开后记住当前账号；关闭后当前设置对所有账号生效，已存的各账号设置保留。
void CQAccountProfileStart(void);

NS_ASSUME_NONNULL_END
