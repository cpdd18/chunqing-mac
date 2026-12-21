#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

/// 从最近会话和见过的联系人里多选，以 sheet 显示在 parent 上。点「完成」后回调选中的 ID。
void CQSessionPickerPresent(NSWindow *parent, NSArray<NSString *> *selected,
                             void (^completion)(NSArray<NSString *> *sessions));

NS_ASSUME_NONNULL_END
