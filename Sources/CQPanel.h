#pragma once

#import <AppKit/AppKit.h>

/// 设置窗口里的一行。状态、可用与否和说明都读自菜单项本身，
/// 所以同一项既能放进菜单，也能放进窗口。
/// 动作以 toggle 开头的是开关，带子菜单的是选择按钮，其余动作是普通按钮。
@interface CQPanelItem : NSMenuItem
/// 常驻说明。toolTip 有内容时优先显示 toolTip。
@property(nonatomic, copy) NSString *detail;
@property(nonatomic, copy) NSString *buttonTitle;
/// 只读文字，例如版本号。
@property(nonatomic, copy) NSString *value;
/// 自带的控件，例如滑杆。
@property(nonatomic, strong) NSView *control;
@end

@interface CQPanelSection : NSObject
@property(nonatomic, copy) NSString *title;
@property(nonatomic, copy) NSString *footer;
@property(nonatomic, copy) NSArray<CQPanelItem *> *items;
+ (instancetype)title:(NSString *)title items:(NSArray<CQPanelItem *> *)items;
+ (instancetype)title:(NSString *)title items:(NSArray<CQPanelItem *> *)items footer:(NSString *)footer;
@end

@interface CQPanelPage : NSObject
@property(nonatomic, copy) NSString *title;
@property(nonatomic, copy) NSString *symbol;
@property(nonatomic, strong) NSColor *color;
@property(nonatomic, copy) NSArray<CQPanelSection *> *sections;
+ (instancetype)title:(NSString *)title
               symbol:(NSString *)symbol
                color:(NSColor *)color
             sections:(NSArray<CQPanelSection *> *)sections;
@end

/// 带侧栏和搜索的设置窗口。
@interface CQPanel : NSObject
/// 窗口显示或重新回到前面时调用，用来刷新各项状态。
@property(nonatomic, copy) void (^willRefresh)(void);
- (instancetype)initWithPages:(NSArray<CQPanelPage *> *)pages;
- (void)show;
/// 各项状态变化后重画当前页。窗口没打开时什么也不做。
- (void)reload;
@end
