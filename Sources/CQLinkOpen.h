#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// 按网站选择浏览器。只管微信交给系统打开的链接；在微信自带浏览器里打开的
/// 不经过这里，要先在微信设置里打开「使用系统默认浏览器打开网页」。
/// 规则存成 {enabled, rules}，rules 每行「域名=浏览器」，浏览器写应用名或 bundle id。
FOUNDATION_EXPORT NSString *const kCQLinkRulesKey;

/// 命中的浏览器。子域名也算命中，最长的域名优先，「*」是其余网站。没有命中返回 nil。
NSString * _Nullable CQLinkBrowserForURL(NSDictionary * _Nullable rules, NSURL * _Nullable url);
/// 找不到应用时返回 nil。
NSURL * _Nullable CQLinkBrowserURL(NSString *browser);
/// 替换 NSWorkspace 的 openURL:，规则没命中时原样交回。可重复调用。
void CQLinkOpenInstall(void);

NS_ASSUME_NONNULL_END
