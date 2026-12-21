#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 设置窗口。保存后发出 CQRulesDidChangeNotification，菜单据此重新同步。
FOUNDATION_EXPORT NSString *const CQRulesDidChangeNotification;
void CQRuleWindowPresentAutoReply(void);
void CQRuleWindowPresentReceive(void);
void CQRuleWindowPresentRecall(void);
void CQRuleWindowPresentLinks(void);

NS_ASSUME_NONNULL_END
