#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>

#import "CQInstaller.h"
#import "CQLeftover.h"
#import "CQMachOInjector.h"
#import "CQPatchProfiles.h"

static NSString *const kCQOriginalBundleIdentifier = @"com.tencent.xinWeChat";
static NSString *const kCQGuideSeenDefaultsKey = @"ChunqingInstallerGuideSeen";

static NSString *CQManagerLogPath(void) {
    NSString *logs = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Logs"];
    [[NSFileManager defaultManager] createDirectoryAtPath:logs
                              withIntermediateDirectories:YES
                                               attributes:nil
                                                    error:nil];
    return [logs stringByAppendingPathComponent:@"ChunqingManager.log"];
}

static void CQWriteManagerLog(NSString *message) {
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.dateFormat = @"yyyy-MM-dd HH:mm:ss";
    NSString *line = [NSString stringWithFormat:@"[%@] %@\n",
        [formatter stringFromDate:[NSDate date]], message ?: @""];
    NSData *data = [line dataUsingEncoding:NSUTF8StringEncoding];
    NSString *path = CQManagerLogPath();
    NSFileHandle *handle = [NSFileHandle fileHandleForWritingAtPath:path];
    if (!handle) {
        [data writeToFile:path atomically:YES];
        return;
    }
    @try {
        [handle seekToEndOfFile];
        [handle writeData:data];
    } @finally {
        [handle closeFile];
    }
}

typedef NS_ENUM(NSInteger, CQActionRole) {
    CQActionRoleSecondary = 0,
    CQActionRolePrimary,
    CQActionRoleDestructive,
};

// 非翻转的 NSClipView 会把短文档贴在底部。日志要顶对齐。
@interface CQTopClipView : NSClipView
@end

@implementation CQTopClipView
- (BOOL)isFlipped { return YES; }
@end

static NSTextField *CQCaption(NSString *text) {
    NSTextField *label = [NSTextField labelWithString:text ?: @""];
    label.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    label.textColor = [NSColor labelColor];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [label setContentHuggingPriority:NSLayoutPriorityRequired
                       forOrientation:NSLayoutConstraintOrientationHorizontal];
    [label setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
    return label;
}

static NSTextField *CQValueField(void) {
    NSTextField *label = [NSTextField labelWithString:@""];
    label.selectable = YES;
    label.font = [NSFont systemFontOfSize:13];
    label.textColor = [NSColor labelColor];
    label.lineBreakMode = NSLineBreakByTruncatingMiddle;
    label.usesSingleLineMode = YES;
    label.maximumNumberOfLines = 1;
    label.cell.wraps = NO;
    label.cell.scrollable = YES;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [label setContentHuggingPriority:1
                       forOrientation:NSLayoutConstraintOrientationHorizontal];
    [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
    return label;
}

@interface CQFlexibleSpaceView : NSView
@end

@implementation CQFlexibleSpaceView
- (NSSize)intrinsicContentSize {
    // 只在横向上伸展。高度必须是 0，否则所在的按钮行没有固有高度，会把窗口多出来的空白吃掉。
    return NSMakeSize(NSViewNoIntrinsicMetric, 0);
}
@end

static NSView *CQFlexibleSpace(void) {
    NSView *space = [[CQFlexibleSpaceView alloc] initWithFrame:NSZeroRect];
    space.translatesAutoresizingMaskIntoConstraints = NO;
    [space setContentHuggingPriority:1
                       forOrientation:NSLayoutConstraintOrientationHorizontal];
    [space setContentCompressionResistancePriority:1
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
    [space setContentHuggingPriority:NSLayoutPriorityRequired
                       forOrientation:NSLayoutConstraintOrientationVertical];
    return space;
}

static NSStackView *CQRow(NSArray<NSView *> *views, CGFloat spacing) {
    NSStackView *row = [NSStackView stackViewWithViews:views];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = spacing;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [row setContentHuggingPriority:NSLayoutPriorityRequired
                    forOrientation:NSLayoutConstraintOrientationVertical];
    return row;
}

// 图标的粉色。
static NSColor *CQPrimaryColor(void) {
    return [NSColor colorWithSRGBRed:0.96 green:0.33 blue:0.50 alpha:1];
}

static void CQApplyActionStyle(NSButton *button, NSString *symbol, CQActionRole role) {
    button.image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:button.title];
    button.imagePosition = NSImageLeading;
    button.imageScaling = NSImageScaleProportionallyDown;
    button.imageHugsTitle = YES;
    button.font = [NSFont systemFontOfSize:13 weight:NSFontWeightMedium];
    button.controlSize = NSControlSizeRegular;
    button.bezelStyle = NSBezelStylePush;
    if (role == CQActionRolePrimary) button.bezelColor = CQPrimaryColor();
    if (role == CQActionRoleDestructive) button.hasDestructiveAction = YES;
    button.translatesAutoresizingMaskIntoConstraints = NO;
    [button setContentHuggingPriority:NSLayoutPriorityRequired
                       forOrientation:NSLayoutConstraintOrientationHorizontal];
    [button setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
}

static NSButton *CQActionButton(NSString *title,
                                 NSString *symbol,
                                 CQActionRole role,
                                 id target,
                                 SEL action) {
    NSButton *button = [NSButton buttonWithTitle:title target:target action:action];
    CQApplyActionStyle(button, symbol, role);
    return button;
}

static NSStackView *CQColumn(NSArray<NSView *> *views, CGFloat spacing) {
    NSStackView *column = [NSStackView stackViewWithViews:views];
    column.orientation = NSUserInterfaceLayoutOrientationVertical;
    column.alignment = NSLayoutAttributeLeading;
    column.spacing = spacing;
    column.translatesAutoresizingMaskIntoConstraints = NO;
    return column;
}

static NSColor *CQInk(CGFloat light, CGFloat dark) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        const BOOL isDark = [[appearance bestMatchFromAppearancesWithNames:
            @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
        return [NSColor colorWithWhite:isDark ? 1 : 0 alpha:isDark ? dark : light];
    }];
}

/// 圆角卡片，几行内容之间用细线隔开。和微信里的设置窗口是同一种样子。
static NSView *CQCard(NSArray<NSView *> *rows) {
    NSBox *card = [[NSBox alloc] initWithFrame:NSZeroRect];
    card.boxType = NSBoxCustom;
    card.titlePosition = NSNoTitle;
    card.cornerRadius = 10;
    card.borderColor = CQInk(0.07, 0.08);
    card.fillColor = CQInk(0.025, 0.05);
    card.contentViewMargins = NSZeroSize;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *content = card.contentView;
    NSLayoutYAxisAnchor *top = content.topAnchor;
    for (NSView *row in rows) {
        [content addSubview:row];
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:top constant:12],
            [row.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:14],
            [row.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
        ]];
        if (row == rows.lastObject) {
            [content.bottomAnchor constraintEqualToAnchor:row.bottomAnchor constant:12].active = YES;
            break;
        }
        NSBox *line = [[NSBox alloc] initWithFrame:NSZeroRect];
        line.boxType = NSBoxCustom;
        line.borderWidth = 0;
        line.fillColor = CQInk(0.07, 0.08);
        line.translatesAutoresizingMaskIntoConstraints = NO;
        [content addSubview:line];
        [NSLayoutConstraint activateConstraints:@[
            [line.heightAnchor constraintEqualToConstant:1],
            [line.topAnchor constraintEqualToAnchor:row.bottomAnchor constant:12],
            [line.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:14],
            [line.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-14],
        ]];
        top = line.bottomAnchor;
    }
    return card;
}

@interface CQAppDelegate : NSObject <NSApplicationDelegate, NSWindowDelegate>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSView *guideView;
@property(nonatomic, strong) NSView *managerView;
@property(nonatomic, strong) NSButton *beginInstallButton;
@property(nonatomic, strong) NSTextField *sourceField;
@property(nonatomic, strong) NSTextField *statusField;
@property(nonatomic, strong) NSTextField *outputField;
@property(nonatomic, strong) NSTextField *progressField;
@property(nonatomic, strong) NSTextView *logView;
@property(nonatomic, strong) NSTextField *installedStateField;
@property(nonatomic, strong) NSTextField *multiStateField;
@property(nonatomic, strong) NSButton *installButton;
@property(nonatomic, strong) NSButton *launchButton;
@property(nonatomic, strong) NSButton *revealButton;
@property(nonatomic, strong) NSButton *createMultiButton;
@property(nonatomic, strong) NSButton *launchMultiButton;
@property(nonatomic, strong) NSButton *deleteMultiButton;
@property(nonatomic, strong) NSProgressIndicator *spinner;
@property(nonatomic, strong) NSURL *sourceAppURL;
@property(nonatomic, strong) NSURL *enhancedAppURL;
@property(nonatomic, assign) BOOL busy;
- (NSUInteger)multiInstanceNumberForAppURL:(NSURL *)appURL;
- (void)deleteMultiCopy:(id)sender;
- (NSArray<NSURL *> *)legacyBackupURLs;
- (void)cleanupLegacyBackups:(id)sender;
- (void)cleanupLeftovers:(id)sender;
- (CQLeftoverScanOptions *)leftoverOptionsLimitedTo:(NSString *)bundleIdentifier;
- (NSSet<NSString *> *)bundleIdentifiersToQuitForLeftovers:(NSArray<CQLeftoverItem *> *)items;
- (NSSet<NSString *> *)quitBundlesForLeftovers:(NSArray<CQLeftoverItem *> *)items
                                     cancelled:(BOOL *)cancelled;
- (BOOL)leftover:(CQLeftoverItem *)item blockedByBundles:(NSSet<NSString *> *)stillRunning;
- (void)applyLeftoverRemoval:(NSArray<CQLeftoverItem *> *)items
                     message:(NSString *)message
                 informative:(NSString *)informative
                  emptyAlert:(BOOL)emptyAlert;
@end

@implementation CQAppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    (void)notification;
    [self buildMainMenu];
    [self buildWindow];

    NSURL *detected = [self detectWeChatApplication];
    if (detected) {
        self.sourceAppURL = detected;
    }
    self.enhancedAppURL = CQDefaultEnhancedAppURL();
    self.sourceField.stringValue = self.sourceAppURL.path ?: @"未找到微信";
    self.outputField.stringValue = self.enhancedAppURL.path;
    CQWriteManagerLog(@"manager launched");
    [self appendLog:@"纯情助手已就绪。安装过程只生成副本，不修改原版微信。"];
    [self refreshInspection];
    [self refreshMultiInstanceState];
    if ([self shouldPresentGuideOnLaunch]) {
        [self showGuide:nil];
    } else {
        [self showManager:nil];
    }
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender {
    (void)sender;
    return YES;
}

- (BOOL)applicationSupportsSecureRestorableState:(NSApplication *)app {
    (void)app;
    return YES;
}

- (void)windowWillClose:(NSNotification *)notification {
    (void)notification;
    [NSApp terminate:nil];
}

- (void)buildMainMenu {
    NSMenu *mainMenu = [[NSMenu alloc] initWithTitle:@"纯情助手"];

    NSMenuItem *appMenuItem = [[NSMenuItem alloc] initWithTitle:@"纯情助手" action:nil keyEquivalent:@""];
    NSMenu *appMenu = [[NSMenu alloc] initWithTitle:@"纯情助手"];
    NSMenuItem *about = [[NSMenuItem alloc] initWithTitle:@"关于纯情助手"
                                                   action:@selector(orderFrontStandardAboutPanel:)
                                            keyEquivalent:@""];
    [appMenu addItem:about];
    NSMenuItem *guide = [[NSMenuItem alloc] initWithTitle:@"安装说明"
                                                   action:@selector(showGuide:)
                                            keyEquivalent:@""];
    guide.target = self;
    [appMenu addItem:guide];

    [appMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *cleanup = [[NSMenuItem alloc] initWithTitle:@"清理旧版本备份…"
                                                     action:@selector(cleanupLegacyBackups:)
                                              keyEquivalent:@""];
    cleanup.target = self;
    [appMenu addItem:cleanup];
    NSMenuItem *leftovers = [[NSMenuItem alloc] initWithTitle:@"清理本地残留…"
                                                       action:@selector(cleanupLeftovers:)
                                                keyEquivalent:@""];
    leftovers.target = self;
    [appMenu addItem:leftovers];
    [appMenu addItem:[NSMenuItem separatorItem]];
    NSMenuItem *quit = [[NSMenuItem alloc] initWithTitle:@"退出纯情助手"
                                                  action:@selector(terminate:)
                                           keyEquivalent:@"q"];
    [appMenu addItem:quit];
    appMenuItem.submenu = appMenu;
    [mainMenu addItem:appMenuItem];

    NSMenuItem *editMenuItem = [[NSMenuItem alloc] initWithTitle:@"编辑" action:nil keyEquivalent:@""];
    NSMenu *editMenu = [[NSMenu alloc] initWithTitle:@"编辑"];
    [editMenu addItem:[[NSMenuItem alloc] initWithTitle:@"复制" action:@selector(copy:) keyEquivalent:@"c"]];
    [editMenu addItem:[[NSMenuItem alloc] initWithTitle:@"全选" action:@selector(selectAll:) keyEquivalent:@"a"]];
    editMenuItem.submenu = editMenu;
    [mainMenu addItem:editMenuItem];
    [NSApp setMainMenu:mainMenu];
}

- (void)buildWindow {
    NSRect frame = NSMakeRect(0, 0, 720, 640);
    self.window = [[NSWindow alloc] initWithContentRect:frame
                                             styleMask:NSWindowStyleMaskTitled |
                                                       NSWindowStyleMaskClosable |
                                                       NSWindowStyleMaskMiniaturizable
                                               backing:NSBackingStoreBuffered
                                                 defer:NO];
    self.window.title = @"纯情助手";
    self.window.delegate = self;
    self.window.minSize = NSMakeSize(720, 640);
    self.window.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
    NSView *root = self.window.contentView;
    // 标题栏和内容连成一片。内容贴在安全区，避开红绿灯。
    self.window.styleMask |= NSWindowStyleMaskFullSizeContentView;
    self.window.titlebarAppearsTransparent = YES;
    self.window.titleVisibility = NSWindowTitleHidden;
    NSLayoutGuide *safe = self.window.contentLayoutGuide;
    self.managerView = [[NSView alloc] initWithFrame:NSZeroRect];
    self.managerView.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:self.managerView];
    [NSLayoutConstraint activateConstraints:@[
        [self.managerView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [self.managerView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [self.managerView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [self.managerView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
    ]];

    NSImageView *appIcon = [NSImageView imageViewWithImage:[NSApp applicationIconImage]];
    appIcon.imageScaling = NSImageScaleProportionallyUpOrDown;
    appIcon.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [appIcon.widthAnchor constraintEqualToConstant:52],
        [appIcon.heightAnchor constraintEqualToConstant:52],
    ]];
    NSTextField *name = CQCaption(@"纯情助手");
    name.font = [NSFont systemFontOfSize:20 weight:NSFontWeightBold];
    NSTextField *subtitle = CQValueField();
    subtitle.stringValue = @"复制一份微信并装上插件，原来的微信不会被修改";
    subtitle.textColor = [NSColor secondaryLabelColor];
    NSStackView *names = CQColumn(@[name, subtitle], 3);
    NSButton *guideButton = CQActionButton(@"安装说明", @"questionmark.circle",
                                           CQActionRoleSecondary, self, @selector(showGuide:));
    NSStackView *header = CQRow(@[appIcon, names, CQFlexibleSpace(), guideButton], 14);

    self.sourceField = CQValueField();
    self.statusField = CQValueField();
    self.statusField.lineBreakMode = NSLineBreakByTruncatingTail;
    self.statusField.stringValue = @"正在检查微信…";
    self.outputField = CQValueField();
    self.installedStateField = CQValueField();
    for (NSTextField *field in @[self.sourceField, self.statusField, self.outputField, self.installedStateField]) {
        field.font = [NSFont systemFontOfSize:11];
        field.textColor = [NSColor secondaryLabelColor];
    }
    NSButton *chooseButton = CQActionButton(@"选择…", @"folder", CQActionRoleSecondary, self, @selector(chooseSource:));
    self.launchButton = CQActionButton(@"启动", @"play.fill",
                                       CQActionRoleSecondary, self, @selector(launchEnhancedCopy:));
    self.revealButton = CQActionButton(@"Finder", @"folder",
                                       CQActionRoleSecondary, self, @selector(revealEnhancedCopy:));
    self.revealButton.toolTip = @"在 Finder 中显示增强版微信";
    NSView *mainCard = CQCard(@[
        CQRow(@[CQColumn(@[CQCaption(@"微信来源"), self.sourceField, self.statusField], 3),
                CQFlexibleSpace(), chooseButton], 12),
        CQRow(@[CQColumn(@[CQCaption(@"增强版微信"), self.outputField, self.installedStateField], 3),
                CQFlexibleSpace(), self.revealButton, self.launchButton], 8),
    ]);

    self.installButton = CQActionButton(@"生成增强版", @"arrow.down.circle.fill",
                                        CQActionRolePrimary, self, @selector(installEnhancedCopy:));
    self.installButton.keyEquivalent = @"\r";
    self.spinner = [[NSProgressIndicator alloc] initWithFrame:NSZeroRect];
    self.spinner.style = NSProgressIndicatorStyleSpinning;
    self.spinner.controlSize = NSControlSizeSmall;
    self.spinner.displayedWhenStopped = NO;
    self.spinner.translatesAutoresizingMaskIntoConstraints = NO;
    self.spinner.hidden = YES;
    self.progressField = CQValueField();
    self.progressField.lineBreakMode = NSLineBreakByTruncatingTail;
    self.progressField.font = [NSFont systemFontOfSize:12];
    self.progressField.textColor = [NSColor secondaryLabelColor];
    self.progressField.selectable = NO;
    NSStackView *actionRow = CQRow(@[self.installButton, self.spinner, self.progressField, CQFlexibleSpace()], 10);

    self.multiStateField = CQValueField();
    self.multiStateField.font = [NSFont systemFontOfSize:11];
    self.createMultiButton = CQActionButton(@"创建副本", @"plus",
                                            CQActionRoleSecondary, self, @selector(createMultiCopy:));
    self.createMultiButton.toolTip = @"创建独立数据目录的多开副本";
    self.launchMultiButton = CQActionButton(@"启动副本", @"play.fill",
                                            CQActionRoleSecondary, self, @selector(launchMultiCopy:));
    self.launchMultiButton.toolTip = @"启动全部多开副本";
    self.deleteMultiButton = CQActionButton(@"删除副本", @"trash",
                                            CQActionRoleDestructive, self, @selector(deleteMultiCopy:));
    self.deleteMultiButton.toolTip = @"将多开副本移到废纸篓，并列出它留下的容器";
    NSView *multiCard = CQCard(@[
        CQRow(@[CQColumn(@[CQCaption(@"多开副本"), self.multiStateField], 3), CQFlexibleSpace(),
                self.createMultiButton, self.launchMultiButton, self.deleteMultiButton], 8),
    ]);

    NSTextField *logCaption = CQCaption(@"运行记录");
    NSScrollView *scrollView = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    scrollView.translatesAutoresizingMaskIntoConstraints = NO;
    scrollView.hasVerticalScroller = YES;
    scrollView.autohidesScrollers = YES;
    scrollView.borderType = NSNoBorder;
    scrollView.drawsBackground = NO;
    CQTopClipView *clipView = [[CQTopClipView alloc] initWithFrame:NSZeroRect];
    clipView.drawsBackground = NO;
    scrollView.contentView = clipView;
    self.logView = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 640, 160)];
    self.logView.editable = NO;
    self.logView.selectable = YES;
    self.logView.drawsBackground = NO;
    self.logView.textColor = [NSColor secondaryLabelColor];
    self.logView.font = [NSFont monospacedSystemFontOfSize:11 weight:NSFontWeightRegular];
    self.logView.textContainerInset = NSMakeSize(0, 0);
    self.logView.maxSize = NSMakeSize(FLT_MAX, FLT_MAX);
    self.logView.verticallyResizable = YES;
    self.logView.horizontallyResizable = NO;
    self.logView.autoresizingMask = NSViewWidthSizable;
    self.logView.textContainer.widthTracksTextView = YES;
    scrollView.documentView = self.logView;
    [scrollView.heightAnchor constraintGreaterThanOrEqualToConstant:120].active = YES;
    NSView *logCard = CQCard(@[scrollView]);

    NSStackView *page = CQColumn(@[header, mainCard, actionRow, multiCard, logCaption, logCard], 16);
    [page setCustomSpacing:8 afterView:logCaption];
    [self.managerView addSubview:page];
    [NSLayoutConstraint activateConstraints:@[
        [page.topAnchor constraintEqualToAnchor:self.managerView.topAnchor constant:12],
        [page.leadingAnchor constraintEqualToAnchor:self.managerView.leadingAnchor constant:24],
        [page.trailingAnchor constraintEqualToAnchor:self.managerView.trailingAnchor constant:-24],
        [page.bottomAnchor constraintEqualToAnchor:self.managerView.bottomAnchor constant:-24],
    ]];
    for (NSView *view in @[header, mainCard, actionRow, multiCard, logCard]) {
        [view.widthAnchor constraintEqualToAnchor:page.widthAnchor].active = YES;
    }

    self.launchButton.enabled = NO;
    self.revealButton.enabled = NO;
    self.createMultiButton.enabled = NO;
    self.launchMultiButton.enabled = NO;
    self.deleteMultiButton.enabled = NO;
    [self refreshOutputState];
    [self buildGuideView];
}

- (NSTextField *)guideText:(NSString *)text
                     size:(CGFloat)size
                   weight:(NSFontWeight)weight
                    color:(NSColor *)color
                alignment:(NSTextAlignment)alignment {
    NSTextField *label = [[NSTextField alloc] initWithFrame:NSZeroRect];
    label.stringValue = text ?: @"";
    label.editable = NO;
    label.selectable = NO;
    label.bezeled = NO;
    label.drawsBackground = NO;
    label.font = [NSFont systemFontOfSize:size weight:weight];
    label.textColor = color ?: [NSColor labelColor];
    label.alignment = alignment;
    label.usesSingleLineMode = NO;
    label.lineBreakMode = NSLineBreakByWordWrapping;
    label.maximumNumberOfLines = 0;
    label.cell.wraps = YES;
    label.cell.scrollable = NO;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    return label;
}

- (NSView *)guideFeatureWithSymbol:(NSString *)symbol
                             title:(NSString *)title
                            detail:(NSString *)detail {
    NSImage *image = [NSImage imageWithSystemSymbolName:symbol accessibilityDescription:title];
    NSImageSymbolConfiguration *configuration =
        [NSImageSymbolConfiguration configurationWithPointSize:20 weight:NSFontWeightSemibold];
    image = [image imageWithSymbolConfiguration:configuration];

    NSImageView *icon = [NSImageView imageViewWithImage:image];
    icon.contentTintColor = CQPrimaryColor();
    icon.imageScaling = NSImageScaleProportionallyUpOrDown;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    [icon setContentHuggingPriority:NSLayoutPriorityRequired
                      forOrientation:NSLayoutConstraintOrientationHorizontal];
    [NSLayoutConstraint activateConstraints:@[
        [icon.widthAnchor constraintEqualToConstant:28],
        [icon.heightAnchor constraintEqualToConstant:28],
    ]];

    NSTextField *titleField = [self guideText:title
                                          size:13
                                        weight:NSFontWeightSemibold
                                         color:[NSColor labelColor]
                                     alignment:NSTextAlignmentLeft];
    NSTextField *detailField = [self guideText:detail
                                           size:12
                                         weight:NSFontWeightRegular
                                          color:[NSColor secondaryLabelColor]
                                      alignment:NSTextAlignmentLeft];
    [detailField setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                           forOrientation:NSLayoutConstraintOrientationHorizontal];

    NSStackView *text = [NSStackView stackViewWithViews:@[titleField, detailField]];
    text.orientation = NSUserInterfaceLayoutOrientationVertical;
    text.alignment = NSLayoutAttributeLeading;
    text.spacing = 2;
    text.translatesAutoresizingMaskIntoConstraints = NO;

    NSStackView *row = [NSStackView stackViewWithViews:@[icon, text]];
    row.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    row.alignment = NSLayoutAttributeCenterY;
    row.spacing = 12;
    row.translatesAutoresizingMaskIntoConstraints = NO;
    [row.widthAnchor constraintEqualToConstant:440].active = YES;
    return row;
}

- (void)buildGuideView {
    NSView *root = self.window.contentView;
    NSLayoutGuide *safe = self.window.contentLayoutGuide;
    self.guideView = [[NSView alloc] initWithFrame:NSZeroRect];
    self.guideView.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:self.guideView];
    [NSLayoutConstraint activateConstraints:@[
        [self.guideView.leadingAnchor constraintEqualToAnchor:safe.leadingAnchor],
        [self.guideView.trailingAnchor constraintEqualToAnchor:safe.trailingAnchor],
        [self.guideView.topAnchor constraintEqualToAnchor:safe.topAnchor],
        [self.guideView.bottomAnchor constraintEqualToAnchor:safe.bottomAnchor],
    ]];
    NSView *guide = self.guideView;

    NSImage *appIcon = [NSApp applicationIconImage] ?: [NSImage imageNamed:NSImageNameApplicationIcon];
    NSImageView *iconView = [NSImageView imageViewWithImage:appIcon];
    iconView.imageScaling = NSImageScaleProportionallyUpOrDown;
    iconView.translatesAutoresizingMaskIntoConstraints = NO;
    [NSLayoutConstraint activateConstraints:@[
        [iconView.widthAnchor constraintEqualToConstant:88],
        [iconView.heightAnchor constraintEqualToConstant:88],
    ]];

    NSTextField *titleField = [self guideText:@"欢迎使用纯情助手"
                                          size:26
                                        weight:NSFontWeightBold
                                         color:[NSColor labelColor]
                                     alignment:NSTextAlignmentCenter];
    NSString *subtitle = [NSString stringWithFormat:@"最新适配微信 %@。\n复制一份微信并载入插件，原来的微信不会被修改。", CQSupportedBuildDescriptions().lastObject];
    NSTextField *subtitleField = [self guideText:subtitle
                                             size:13
                                           weight:NSFontWeightRegular
                                            color:[NSColor secondaryLabelColor]
                                        alignment:NSTextAlignmentCenter];
    [subtitleField.widthAnchor constraintEqualToConstant:460].active = YES;

    NSView *copyRow = [self guideFeatureWithSymbol:@"square.on.square"
                                             title:@"只生成副本"
                                            detail:@"不改「应用程序」里的原版。再次生成会原地替换，不再堆积备份。"];
    NSView *versionRow = [self guideFeatureWithSymbol:@"checkmark.seal"
                                                title:@"已验证版本优先"
                                               detail:@"有已验证构建时自动选用。其它版本也能安装，未登记的功能保持关闭。"];
    NSView *launchRow = [self guideFeatureWithSymbol:@"arrow.right.circle"
                                               title:@"退出后再打开"
                                              detail:@"先完全退出原版，再启动增强版。被系统拦住时，右键选择「打开」。"];

    NSStackView *features = [NSStackView stackViewWithViews:@[copyRow, versionRow, launchRow]];
    features.orientation = NSUserInterfaceLayoutOrientationVertical;
    features.alignment = NSLayoutAttributeLeading;
    features.spacing = 18;
    features.translatesAutoresizingMaskIntoConstraints = NO;

    NSStackView *hero = [NSStackView stackViewWithViews:@[iconView, titleField, subtitleField, features]];
    hero.orientation = NSUserInterfaceLayoutOrientationVertical;
    hero.alignment = NSLayoutAttributeCenterX;
    hero.spacing = 8;
    hero.translatesAutoresizingMaskIntoConstraints = NO;
    [hero setCustomSpacing:18 afterView:iconView];
    [hero setCustomSpacing:8 afterView:titleField];
    [hero setCustomSpacing:28 afterView:subtitleField];
    [hero setCustomSpacing:22 afterView:features];
    [guide addSubview:hero];

    NSBox *separator = [[NSBox alloc] initWithFrame:NSZeroRect];
    separator.boxType = NSBoxSeparator;
    separator.translatesAutoresizingMaskIntoConstraints = NO;
    [guide addSubview:separator];

    self.beginInstallButton = [NSButton buttonWithTitle:@"继续" target:self action:@selector(beginInstallFromGuide:)];
    CQApplyActionStyle(self.beginInstallButton, @"arrow.right", CQActionRolePrimary);
    [guide addSubview:self.beginInstallButton];

    [NSLayoutConstraint activateConstraints:@[
        [hero.centerXAnchor constraintEqualToAnchor:guide.centerXAnchor],
        [hero.centerYAnchor constraintEqualToAnchor:guide.centerYAnchor constant:-30],
        [hero.topAnchor constraintGreaterThanOrEqualToAnchor:guide.topAnchor constant:28],
        [hero.leadingAnchor constraintGreaterThanOrEqualToAnchor:guide.leadingAnchor constant:28],
        [hero.bottomAnchor constraintLessThanOrEqualToAnchor:separator.topAnchor constant:-20],

        [separator.leadingAnchor constraintEqualToAnchor:guide.leadingAnchor],
        [separator.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor],
        [separator.bottomAnchor constraintEqualToAnchor:self.beginInstallButton.topAnchor constant:-14],

        [self.beginInstallButton.trailingAnchor constraintEqualToAnchor:guide.trailingAnchor constant:-20],
        [self.beginInstallButton.bottomAnchor constraintEqualToAnchor:guide.bottomAnchor constant:-16],
        [self.beginInstallButton.widthAnchor constraintGreaterThanOrEqualToConstant:88],
    ]];

    self.guideView.hidden = YES;
    self.managerView.hidden = NO;
}

- (BOOL)enhancedCopyExists {
    return self.enhancedAppURL &&
        [[NSFileManager defaultManager] fileExistsAtPath:self.enhancedAppURL.path];
}

- (BOOL)shouldPresentGuideOnLaunch {
    if (![self enhancedCopyExists]) return YES;
    return ![[NSUserDefaults standardUserDefaults] boolForKey:kCQGuideSeenDefaultsKey];
}

- (void)showGuide:(id)sender {
    (void)sender;
    self.beginInstallButton.title = @"继续";
    self.guideView.hidden = NO;
    self.managerView.hidden = YES;
    self.beginInstallButton.keyEquivalent = @"\r";
    self.installButton.keyEquivalent = @"";
    if (!self.busy) self.window.title = @"纯情助手";
}

- (void)showManager:(id)sender {
    (void)sender;
    self.guideView.hidden = YES;
    self.managerView.hidden = NO;
    self.beginInstallButton.keyEquivalent = @"";
    self.installButton.keyEquivalent = @"\r";
    if (!self.busy) self.window.title = @"纯情助手";
}

- (void)beginInstallFromGuide:(id)sender {
    (void)sender;
    [[NSUserDefaults standardUserDefaults] setBool:YES forKey:kCQGuideSeenDefaultsKey];
    [self showManager:nil];
}

- (NSURL *)detectWeChatApplication {
    NSArray<NSString *> *candidates = @[
        @"/Applications/WeChat.app",
        @"/Applications/微信.app",
        [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/WeChat.app"],
        [NSHomeDirectory() stringByAppendingPathComponent:@"Applications/微信.app"],
    ];
    NSURL *firstValid = nil;
    NSURL *bestSupported = nil;
    unsigned long long bestBuild = 0;
    for (NSString *path in candidates) {
        NSDictionary *info = [NSDictionary dictionaryWithContentsOfFile:
            [path stringByAppendingPathComponent:@"Contents/Info.plist"]];
        if (![info[@"CFBundleIdentifier"] isEqualToString:kCQOriginalBundleIdentifier]) {
            continue;
        }
        CQAppInspection inspection{};
        if (!CQInspectWeChatApp(path, &inspection, nil)) continue;
        NSURL *candidate = [NSURL fileURLWithPath:path isDirectory:YES];
        if (!firstValid) firstValid = candidate;
        if (!inspection.supported) continue;
        unsigned long long build = inspection.buildVersion.longLongValue;
        if (!bestSupported || build > bestBuild) {
            bestSupported = candidate;
            bestBuild = build;
        }
    }
    return bestSupported ?: firstValid;
}

- (void)chooseSource:(id)sender {
    (void)sender;
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.title = @"选择微信应用";
    panel.prompt = @"选择";
    panel.canChooseFiles = YES;
    panel.canChooseDirectories = YES;
    panel.allowsMultipleSelection = NO;
    panel.treatsFilePackagesAsDirectories = NO;
    panel.directoryURL = [NSURL fileURLWithPath:@"/Applications" isDirectory:YES];
    [panel beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        if (result != NSModalResponseOK || !panel.URL) return;
        self.sourceAppURL = panel.URL;
        self.sourceField.stringValue = panel.URL.path;
        [self refreshInspection];
    }];
}

- (void)refreshInspection {
    if (!self.sourceAppURL) {
        self.statusField.textColor = [NSColor systemRedColor];
        self.statusField.stringValue = @"未找到微信。请选择包含 com.tencent.xinWeChat 的应用。";
        self.installButton.enabled = NO;
        return;
    }

    CQAppInspection inspection{};
    NSError *error = nil;
    if (!CQInspectWeChatApp(self.sourceAppURL.path, &inspection, &error)) {
        self.statusField.textColor = [NSColor systemRedColor];
        NSMutableString *message = [NSMutableString stringWithFormat:@"当前微信不可用：%@",
            error.localizedDescription ?: @"未知错误"];
        NSArray<NSString *> *supported = CQSupportedBuildDescriptions();
        if (supported.count) {
            [message appendString:@"\n支持版本："];
            [message appendString:[supported componentsJoinedByString:@"、"]];
        }
        self.statusField.stringValue = message;
        self.installButton.enabled = NO;
        [self refreshOutputState];
        return;
    }

    self.installButton.enabled = !self.busy && (inspection.supported || !inspection.profile.buildVersion);
    if (!inspection.supported) {
        BOOL mismatch = inspection.profile.buildVersion != nullptr;
        self.statusField.textColor = mismatch ? [NSColor systemRedColor] : [NSColor systemOrangeColor];
        self.statusField.stringValue = [NSString stringWithFormat:@"%@。%@",
            inspection.failureReason.length ? inspection.failureReason : @"当前构建未完全匹配",
            mismatch ? @"文件校验失败，已停止安装。" : @"仍可生成增强版，未登记的功能保持关闭。"];
        [self refreshOutputState];
        return;
    }

    self.statusField.textColor = [NSColor systemGreenColor];
    self.statusField.stringValue = [NSString stringWithFormat:
        @"已识别微信 %@（%@），%@。",
        inspection.shortVersion ?: @"?",
        inspection.buildVersion ?: @"?",
        inspection.profile.patchAddress == 0
            ? @"已登记的入口校验通过，防撤回补丁点未登记"
            : (inspection.alreadyPatched ? @"补丁点已处于补丁状态" : @"补丁点校验通过")];
    [self refreshOutputState];
}

- (void)refreshOutputState {
    BOOL installed = self.enhancedAppURL &&
        [[NSFileManager defaultManager] fileExistsAtPath:self.enhancedAppURL.path];
    self.installedStateField.stringValue = installed ? @"已生成" : @"未生成";
    self.installedStateField.textColor = installed ? [NSColor systemGreenColor] : [NSColor secondaryLabelColor];
    self.launchButton.enabled = installed && !self.busy;
    self.revealButton.enabled = installed && !self.busy;
    [self refreshMultiInstanceState];
}

#pragma mark - 多开副本

- (NSArray<NSURL *> *)existingMultiInstanceAppURLs {
    NSMutableArray<NSURL *> *urls = [NSMutableArray array];
    for (NSUInteger number = 2; number <= 99; ++number) {
        NSURL *url = CQDefaultMultiInstanceAppURL(number);
        if ([[NSFileManager defaultManager] fileExistsAtPath:url.path]) {
            [urls addObject:url];
        }
    }
    return urls;
}

- (void)refreshMultiInstanceState {
    NSMutableArray<NSString *> *numbers = [NSMutableArray array];
    BOOL anyRunning = NO;
    for (NSUInteger number = 2; number <= 99; ++number) {
        NSURL *url = CQDefaultMultiInstanceAppURL(number);
        if (![[NSFileManager defaultManager] fileExistsAtPath:url.path]) continue;
        [numbers addObject:[NSString stringWithFormat:@"%lu", (unsigned long)number]];
        if ([NSRunningApplication
                runningApplicationsWithBundleIdentifier:CQMultiInstanceBundleIdentifier(number)].count > 0) {
            anyRunning = YES;
        }
    }
    if (numbers.count == 0) {
        self.multiStateField.stringValue = @"未生成";
        self.multiStateField.textColor = [NSColor secondaryLabelColor];
    } else {
        NSString *summary = [NSString stringWithFormat:@"%lu 个（%@）",
            (unsigned long)numbers.count, [numbers componentsJoinedByString:@"、"]];
        if (anyRunning) summary = [summary stringByAppendingString:@" · 运行中"];
        self.multiStateField.stringValue = summary;
        self.multiStateField.textColor = [NSColor systemGreenColor];
    }
    BOOL hasCopies = numbers.count > 0;
    self.launchMultiButton.enabled = hasCopies && !self.busy;
    self.deleteMultiButton.enabled = hasCopies && !self.busy;
    self.createMultiButton.enabled = self.installButton.enabled &&
        CQNextMultiInstanceNumber() != 0;
}

- (NSUInteger)multiInstanceNumberForAppURL:(NSURL *)appURL {
    for (NSUInteger number = 2; number <= 99; ++number) {
        if ([CQDefaultMultiInstanceAppURL(number).path isEqualToString:appURL.path]) return number;
    }
    return 0;
}

static BOOL CQOfficialWeChatInstalled(void) {
    NSFileManager *files = [NSFileManager defaultManager];
    for (NSString *path in @[@"/Applications/WeChat.app", @"/Applications/微信.app"]) {
        if ([files fileExistsAtPath:path]) return YES;
    }
    NSURL *applications = [CQDefaultEnhancedAppURL() URLByDeletingLastPathComponent];
    for (NSString *name in @[@"WeChat.app", @"微信.app"]) {
        if ([files fileExistsAtPath:[applications URLByAppendingPathComponent:name].path]) return YES;
    }
    return NO;
}

- (CQLeftoverScanOptions *)leftoverOptionsLimitedTo:(NSString *)bundleIdentifier {
    CQLeftoverScanOptions *options = [[CQLeftoverScanOptions alloc] init];
    options.homeDirectory = [NSURL fileURLWithPath:CQLeftoverRealHome() isDirectory:YES];
    options.applicationsDirectory = [CQDefaultEnhancedAppURL() URLByDeletingLastPathComponent];
    options.officialWeChatInstalled = CQOfficialWeChatInstalled();
    options.onlyBundleIdentifier = bundleIdentifier;
    return options;
}

- (NSSet<NSString *> *)bundleIdentifiersToQuitForLeftovers:(NSArray<CQLeftoverItem *> *)items {
    NSMutableSet<NSString *> *wanted = [NSMutableSet set];
    BOOL share = NO;
    for (CQLeftoverItem *item in items) {
        if (item.runningBundleIdentifier.length > 0) [wanted addObject:item.runningBundleIdentifier];
        if (item.quitsShareHelpers) share = YES;
    }
    NSMutableSet<NSString *> *running = [NSMutableSet set];
    for (NSRunningApplication *app in [NSWorkspace sharedWorkspace].runningApplications) {
        NSString *bundleIdentifier = app.bundleIdentifier;
        if (bundleIdentifier.length == 0 ||
            [bundleIdentifier isEqualToString:@"com.chunqing.mac.manager"]) {
            continue;
        }
        if ([wanted containsObject:bundleIdentifier]) {
            [running addObject:bundleIdentifier];
            continue;
        }
        if (!share) continue;
        if ([bundleIdentifier isEqualToString:@"com.chunqing.mac.sharehost"] ||
            [bundleIdentifier hasPrefix:@"com.chunqing.mac.entry."] ||
            [bundleIdentifier hasPrefix:@"com.chunqing.mac.share."]) {
            [running addObject:bundleIdentifier];
        }
    }
    return running;
}

- (NSSet<NSString *> *)quitBundlesForLeftovers:(NSArray<CQLeftoverItem *> *)items
                                     cancelled:(BOOL *)cancelled {
    if (cancelled) *cancelled = NO;
    NSSet<NSString *> *running = [self bundleIdentifiersToQuitForLeftovers:items];
    if (running.count == 0) return [NSSet set];

    NSMutableArray<NSString *> *names = [NSMutableArray array];
    for (NSRunningApplication *app in [NSWorkspace sharedWorkspace].runningApplications) {
        if (![running containsObject:app.bundleIdentifier]) continue;
        NSString *name = app.localizedName ?: app.bundleIdentifier;
        if (name.length > 0 && ![names containsObject:name]) [names addObject:name];
    }
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"要先退出正在运行的应用吗？";
    alert.informativeText = [NSString stringWithFormat:
        @"%@ 还开着。会请它自己退出，不会强制结束。如果退出后它还在，对应的文件会留在原地。",
        [names componentsJoinedByString:@"、"]];
    [alert addButtonWithTitle:@"退出并继续"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] != NSAlertFirstButtonReturn) {
        if (cancelled) *cancelled = YES;
        return running;
    }
    for (NSRunningApplication *app in [NSWorkspace sharedWorkspace].runningApplications) {
        if ([running containsObject:app.bundleIdentifier]) [app terminate];
    }
    for (NSUInteger attempt = 0; attempt < 8; ++attempt) {
        if ([self bundleIdentifiersToQuitForLeftovers:items].count == 0) break;
        [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.4]];
    }
    return [self bundleIdentifiersToQuitForLeftovers:items];
}

- (BOOL)leftover:(CQLeftoverItem *)item blockedByBundles:(NSSet<NSString *> *)stillRunning {
    if (item.runningBundleIdentifier &&
        [stillRunning containsObject:item.runningBundleIdentifier]) {
        return YES;
    }
    if (!item.quitsShareHelpers) return NO;
    for (NSString *bundleIdentifier in stillRunning) {
        if ([bundleIdentifier isEqualToString:@"com.chunqing.mac.sharehost"] ||
            [bundleIdentifier hasPrefix:@"com.chunqing.mac.entry."] ||
            [bundleIdentifier hasPrefix:@"com.chunqing.mac.share."]) {
            return YES;
        }
    }
    return NO;
}

- (void)applyLeftoverRemoval:(NSArray<CQLeftoverItem *> *)items
                     message:(NSString *)message
                 informative:(NSString *)informative
                  emptyAlert:(BOOL)emptyAlert {
    if (items.count == 0) {
        if (!emptyAlert) return;
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleInformational;
        alert.messageText = @"没有可清理的残留";
        alert.informativeText = @"正在使用的副本、管理器自己的文件，以及原版微信的容器都不会列出来。";
        [alert runModal];
        return;
    }
    NSArray<CQLeftoverItem *> *chosen = CQLeftoverConfirm(items, message, informative);
    if (!chosen) return;
    if (chosen.count == 0) {
        self.statusField.textColor = [NSColor secondaryLabelColor];
        self.statusField.stringValue = @"没有勾选要清理的残留。";
        return;
    }
    BOOL cancelled = NO;
    NSSet<NSString *> *stillRunning = [self quitBundlesForLeftovers:chosen cancelled:&cancelled];
    if (cancelled) return;

    NSUInteger removed = 0;
    NSUInteger skipped = 0;
    NSError *firstError = nil;
    for (CQLeftoverItem *item in chosen) {
        if ([self leftover:item blockedByBundles:stillRunning]) {
            ++skipped;
            continue;
        }
        NSError *error = nil;
        if (CQLeftoverTrash(item, &error)) {
            ++removed;
            [self appendLog:[NSString stringWithFormat:@"已清理残留: %@", item.detail]];
            CQWriteManagerLog([NSString stringWithFormat:@"leftover removed id=%@", item.identifier]);
        } else if (!firstError) {
            firstError = error;
        }
    }
    self.statusField.textColor = removed ? [NSColor systemGreenColor] : [NSColor systemRedColor];
    self.statusField.stringValue = [NSString stringWithFormat:@"已清理 %lu 项残留。",
        (unsigned long)removed];
    if (firstError || skipped > 0) {
        NSAlert *failure = [[NSAlert alloc] init];
        failure.alertStyle = NSAlertStyleWarning;
        failure.messageText = @"部分残留还在";
        NSMutableArray<NSString *> *lines = [NSMutableArray array];
        if (skipped > 0) [lines addObject:@"有的应用退出后仍在运行，对应文件留在原地。"];
        if (firstError.localizedDescription.length > 0) [lines addObject:firstError.localizedDescription];
        failure.informativeText = [lines componentsJoinedByString:@"\n"];
        [failure runModal];
    }
}

- (void)cleanupLeftovers:(id)sender {
    (void)sender;
    if (self.busy) return;
    [self applyLeftoverRemoval:CQLeftoverScan([self leftoverOptionsLimitedTo:nil])
                       message:@"清理本地残留？"
                   informative:@"只列出已经不用的纯情助手文件。原版微信的容器、缓存和整份偏好不会删除。和微信共用的偏好默认不勾，勾上后也只去掉 Chunqing 开头的键。勾选的文件移到废纸篓，可以放回。"
                    emptyAlert:YES];
}

- (void)deleteMultiCopy:(id)sender {
    (void)sender;
    if (self.busy) return;
    NSArray<NSURL *> *copies = [self existingMultiInstanceAppURLs];
    if (copies.count == 0) return;

    NSURL *selected = copies.lastObject;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"删除多开副本？";
    alert.informativeText = @"副本会移到废纸篓。随后列出只属于它的容器和偏好，默认勾选，确认后才清理。取消那一步会把这些文件留下。";
    NSPopUpButton *picker = nil;
    if (copies.count > 1) {
        picker = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 320, 26) pullsDown:NO];
        for (NSURL *url in copies) {
            [picker addItemWithTitle:url.lastPathComponent];
            picker.lastItem.representedObject = url;
        }
        alert.accessoryView = picker;
    } else {
        alert.informativeText = [NSString stringWithFormat:
            @"%@ 会移到废纸篓。随后列出只属于它的容器和偏好，默认勾选，确认后才清理。",
            selected.lastPathComponent];
    }
    [alert addButtonWithTitle:@"移到废纸篓"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    if (picker && picker.selectedItem.representedObject) {
        selected = picker.selectedItem.representedObject;
    }

    NSUInteger number = [self multiInstanceNumberForAppURL:selected];
    NSString *bundleIdentifier = number == 0 ? nil : CQMultiInstanceBundleIdentifier(number);
    if (bundleIdentifier) {
        CQLeftoverItem *runningItem = [[CQLeftoverItem alloc] init];
        runningItem.runningBundleIdentifier = bundleIdentifier;
        BOOL cancelled = NO;
        NSSet<NSString *> *stillRunning = [self quitBundlesForLeftovers:@[runningItem]
                                                               cancelled:&cancelled];
        if (cancelled) return;
        if (stillRunning.count > 0) {
            NSAlert *runningAlert = [[NSAlert alloc] init];
            runningAlert.alertStyle = NSAlertStyleWarning;
            runningAlert.messageText = @"多开副本还在运行";
            runningAlert.informativeText = [NSString stringWithFormat:
                @"%@ 没有退出，所以没有删除。", selected.lastPathComponent];
            [runningAlert runModal];
            return;
        }
    }

    CQLeftoverUnregister(selected);
    NSError *error = nil;
    NSURL *trashedURL = nil;
    if (![[NSFileManager defaultManager] trashItemAtURL:selected
                                      resultingItemURL:&trashedURL
                                                 error:&error]) {
        NSAlert *failure = [[NSAlert alloc] init];
        failure.alertStyle = NSAlertStyleCritical;
        failure.messageText = @"无法删除多开副本";
        failure.informativeText = error.localizedDescription ?: @"未知错误";
        [failure runModal];
        return;
    }

    self.statusField.textColor = [NSColor systemGreenColor];
    self.statusField.stringValue = @"多开副本已移到废纸篓。";
    [self appendLog:[NSString stringWithFormat:@"已移到废纸篓: %@",
        trashedURL.path ?: selected.path]];
    CQWriteManagerLog([NSString stringWithFormat:@"multi copy trashed output=%@",
        trashedURL.path ?: selected.path]);
    [self refreshMultiInstanceState];
    if (!bundleIdentifier) return;
    [self applyLeftoverRemoval:CQLeftoverScan([self leftoverOptionsLimitedTo:bundleIdentifier])
                       message:@"清理这个副本留下的文件？"
                   informative:@"副本已经在废纸篓。下面默认勾选只属于它的文件。去掉勾选或取消，这些文件会留下。"
                    emptyAlert:NO];
}

- (NSArray<NSURL *> *)legacyBackupURLs {
    NSURL *directory = self.enhancedAppURL.URLByDeletingLastPathComponent;
    if (!directory) return @[];
    NSError *error = nil;
    NSArray<NSURL *> *items = [[NSFileManager defaultManager]
        contentsOfDirectoryAtURL:directory
      includingPropertiesForKeys:nil
                         options:0
                           error:&error];
    if (!items) return @[];
    NSMutableArray<NSURL *> *backups = [NSMutableArray array];
    for (NSURL *url in items) {
        NSString *name = url.lastPathComponent;
        if ([name containsString:@".app.previous-"] || [name containsString:@".app.old-"]) {
            [backups addObject:url];
        }
    }
    return backups;
}

- (void)cleanupLegacyBackups:(id)sender {
    (void)sender;
    NSArray<NSURL *> *backups = [self legacyBackupURLs];
    if (backups.count == 0) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleInformational;
        alert.messageText = @"没有旧版本备份";
        alert.informativeText = @"覆盖安装不会再生成新的备份副本。";
        [alert runModal];
        return;
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = [NSString stringWithFormat:@"清理 %lu 个旧版本备份？",
        (unsigned long)backups.count];
    alert.informativeText = @"这些是早期覆盖安装留下的完整 App 副本，不是多开副本。清理后会移到废纸篓。";
    [alert addButtonWithTitle:@"移到废纸篓"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;

    NSUInteger removed = 0;
    NSError *firstError = nil;
    NSFileManager *fileManager = [NSFileManager defaultManager];
    for (NSURL *url in backups) {
        NSError *error = nil;
        if ([fileManager trashItemAtURL:url resultingItemURL:nil error:&error]) {
            ++removed;
        } else if (!firstError) {
            firstError = error;
        }
    }

    self.statusField.textColor = removed ? [NSColor systemGreenColor] : [NSColor systemRedColor];
    self.statusField.stringValue = [NSString stringWithFormat:@"已清理 %lu 个旧版本备份。",
        (unsigned long)removed];
    [self appendLog:[NSString stringWithFormat:@"旧版本备份已移到废纸篓: %lu 个",
        (unsigned long)removed]];
    CQWriteManagerLog([NSString stringWithFormat:@"legacy backups trashed count=%lu",
        (unsigned long)removed]);
    if (firstError) {
        NSAlert *failure = [[NSAlert alloc] init];
        failure.alertStyle = NSAlertStyleWarning;
        failure.messageText = @"部分旧版本备份未清理";
        failure.informativeText = firstError.localizedDescription ?: @"未知错误";
        [failure runModal];
    }
}

- (void)createMultiCopy:(id)sender {
    (void)sender;
    if (self.busy || !self.sourceAppURL) return;
    NSUInteger number = CQNextMultiInstanceNumber();
    if (number == 0) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"多开副本数量已达上限";
        [alert runModal];
        return;
    }
    NSURL *destination = CQDefaultMultiInstanceAppURL(number);
    NSString *bundleIdentifier = CQMultiInstanceBundleIdentifier(number);
    NSString *displayName = [NSString stringWithFormat:@"纯情助手微信 多开%lu",
                                                            (unsigned long)number];
    NSString *dylibPath = [[NSBundle mainBundle] pathForResource:@"Chunqing" ofType:@"dylib"];
    if (!dylibPath) {
        dylibPath = [[[NSBundle mainBundle] bundlePath]
            stringByAppendingPathComponent:@"Contents/Resources/Chunqing.dylib"];
    }

    [self appendLog:[NSString stringWithFormat:@"开始生成多开副本 %@（%@）。", destination.lastPathComponent, bundleIdentifier]];
    [self setBusy:YES progress:@"准备中…"];

    NSURL *source = self.sourceAppURL;
    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSError *error = nil;
        BOOL succeeded = CQInstallEnhancedCopyWithOptions(source,
                                                           destination,
                                                           dylibPath,
                                                           bundleIdentifier,
                                                           displayName,
                                                           NO,
                                                           ^(NSString *message) {
            [self appendLog:message];
            dispatch_async(dispatch_get_main_queue(), ^{
                self.progressField.stringValue = message;
            });
        },
                                                           &error);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setBusy:NO progress:succeeded ? @"完成" : @"失败"];
            [self refreshInspection];
            [self refreshOutputState];
            if (succeeded) {
                self.statusField.textColor = [NSColor systemGreenColor];
                self.statusField.stringValue = @"多开副本已生成，可同时运行。";
                CQWriteManagerLog([NSString stringWithFormat:@"multi install succeeded output=%@ bundleID=%@",
                                                              destination.path, bundleIdentifier]);
                [self appendLog:[NSString stringWithFormat:
                    @"多开副本 %@ 已生成。拥有独立数据目录，可与原版微信/主副本同时运行；首次启动需扫码登录。", destination.lastPathComponent]];
            } else {
                self.statusField.textColor = [NSColor systemRedColor];
                self.statusField.stringValue = error.localizedDescription ?: @"生成失败";
                CQWriteManagerLog([NSString stringWithFormat:@"multi install failed: %@",
                                                              error.localizedDescription ?: @"未知错误"]);
                [self appendLog:[NSString stringWithFormat:@"失败：%@",
                    error.localizedDescription ?: @"未知错误"]];
            }
        });
    });
}

- (void)launchMultiCopy:(id)sender {
    (void)sender;
    if (self.busy) return;

    // 多开副本拥有独立 bundle id / 沙盒容器，无需先退出原版微信。
    for (NSUInteger number = 2; number <= 99; ++number) {
        NSURL *url = CQDefaultMultiInstanceAppURL(number);
        if (![[NSFileManager defaultManager] fileExistsAtPath:url.path]) continue;
        NSString *bundleIdentifier = CQMultiInstanceBundleIdentifier(number);
        NSArray<NSRunningApplication *> *running =
            [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleIdentifier];
        if (running.count > 0) {
            [running.firstObject activateWithOptions:NSApplicationActivateIgnoringOtherApps];
            continue;
        }
        NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:url
                                              configuration:configuration
                                          completionHandler:^(NSRunningApplication *app, NSError *launchError) {
            (void)app;
            if (launchError) {
                dispatch_async(dispatch_get_main_queue(), ^{
                    NSAlert *alert = [[NSAlert alloc] init];
                    alert.alertStyle = NSAlertStyleCritical;
                    alert.messageText = @"无法启动多开副本";
                    alert.informativeText = launchError.localizedDescription;
                    [alert runModal];
                });
            } else {
                [self appendLog:[NSString stringWithFormat:@"已启动多开副本: %@",
                                                           url.lastPathComponent]];
            }
        }];
    }
}

- (void)appendLog:(NSString *)message {
    dispatch_async(dispatch_get_main_queue(), ^{
        NSString *line = [NSString stringWithFormat:@"[%@] %@\n",
            [NSDateFormatter localizedStringFromDate:[NSDate date]
                                           dateStyle:NSDateFormatterNoStyle
                                           timeStyle:NSDateFormatterMediumStyle],
            message];
        [self.logView.textStorage appendAttributedString:
            [[NSAttributedString alloc] initWithString:line attributes:@{
                NSFontAttributeName: self.logView.font,
                NSForegroundColorAttributeName: [NSColor labelColor],
            }]];
        [self.logView scrollToEndOfDocument:nil];
    });
}

- (void)setBusy:(BOOL)busy progress:(NSString *)progress {
    self.busy = busy;
    self.window.title = busy ? @"纯情助手 — 正在安装" : @"纯情助手";
    self.installButton.title = busy ? @"正在安装…" : @"生成增强版";
    self.installButton.enabled = !busy && self.sourceAppURL != nil;
    self.launchButton.enabled = !busy && self.enhancedAppURL != nil &&
        [[NSFileManager defaultManager] fileExistsAtPath:self.enhancedAppURL.path];
    self.revealButton.enabled = !busy && self.enhancedAppURL != nil &&
        [[NSFileManager defaultManager] fileExistsAtPath:self.enhancedAppURL.path];
    self.createMultiButton.enabled = !busy && self.sourceAppURL != nil &&
        CQNextMultiInstanceNumber() != 0;
    BOOL hasMultiCopies = [self existingMultiInstanceAppURLs].count > 0;
    self.launchMultiButton.enabled = !busy && hasMultiCopies;
    self.deleteMultiButton.enabled = !busy && hasMultiCopies;
    self.progressField.stringValue = progress ?: @"";
    self.spinner.hidden = !busy;
    if (busy) {
        [self.spinner startAnimation:nil];
    } else {
        [self.spinner stopAnimation:nil];
    }
}

- (void)installEnhancedCopy:(id)sender {
    (void)sender;
    if (self.busy || !self.sourceAppURL) return;

    BOOL destinationExists = [[NSFileManager defaultManager]
        fileExistsAtPath:self.enhancedAppURL.path];
    if (destinationExists) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"增强版微信已存在";
        alert.informativeText = @"重新生成会原地替换当前增强版，不会新增备份副本。";
        [alert addButtonWithTitle:@"重新生成"];
        [alert addButtonWithTitle:@"取消"];
        if ([alert runModal] != NSAlertFirstButtonReturn) return;
    }

    self.statusField.textColor = [NSColor secondaryLabelColor];
    self.statusField.stringValue = @"开始生成增强版微信…";
    CQWriteManagerLog([NSString stringWithFormat:@"install started source=%@", self.sourceAppURL.path]);
    [self appendLog:@"开始生成增强版微信。"];
    [self setBusy:YES progress:@"准备中…"];

    NSURL *source = self.sourceAppURL;
    NSURL *destination = self.enhancedAppURL;
    NSString *dylibPath = [[NSBundle mainBundle] pathForResource:@"Chunqing" ofType:@"dylib"];
    if (!dylibPath) {
        dylibPath = [[[NSBundle mainBundle] bundlePath]
            stringByAppendingPathComponent:@"Contents/Resources/Chunqing.dylib"];
    }

    __weak typeof(self) weakSelf = self;
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        __strong typeof(weakSelf) self = weakSelf;
        if (!self) return;
        NSError *error = nil;
        BOOL succeeded = CQInstallEnhancedCopy(source,
                                                 destination,
                                                 dylibPath,
                                                 YES,
                                                 ^(NSString *message) {
            [self appendLog:message];
            dispatch_async(dispatch_get_main_queue(), ^{
                self.progressField.stringValue = message;
            });
        },
                                                 &error);
        dispatch_async(dispatch_get_main_queue(), ^{
            [self setBusy:NO progress:succeeded ? @"完成" : @"失败"];
            [self refreshInspection];
            [self refreshOutputState];
            if (succeeded) {
                self.statusField.textColor = [NSColor systemGreenColor];
                self.statusField.stringValue = @"增强版微信已生成并通过代码签名验证。";
                CQWriteManagerLog([NSString stringWithFormat:@"install succeeded output=%@", self.enhancedAppURL.path]);
                [self appendLog:@"生成完成。请先完全退出原版微信，再启动增强版。"];

                NSAlert *done = [[NSAlert alloc] init];
                done.alertStyle = NSAlertStyleInformational;
                done.messageText = @"增强版微信已生成";
                done.informativeText = [NSString stringWithFormat:
                    @"产物：%@\n\n请先完全退出原版微信，再启动增强版；原版不会自动退出。",
                    self.enhancedAppURL.path];
                [done addButtonWithTitle:@"好"];
                [done runModal];
            } else {
                self.statusField.textColor = [NSColor systemRedColor];
                self.statusField.stringValue = error.localizedDescription ?: @"生成失败";
                CQWriteManagerLog([NSString stringWithFormat:@"install failed: %@",
                    error.localizedDescription ?: @"未知错误"]);
                [self appendLog:[NSString stringWithFormat:@"失败：%@",
                    error.localizedDescription ?: @"未知错误"]];
            }
        });
    });
}

- (void)launchEnhancedCopy:(id)sender {
    (void)sender;
    if (![[NSFileManager defaultManager] fileExistsAtPath:self.enhancedAppURL.path]) return;

    NSArray<NSRunningApplication *> *running =
        [NSRunningApplication runningApplicationsWithBundleIdentifier:kCQOriginalBundleIdentifier];
    NSMutableArray<NSRunningApplication *> *otherInstances = [NSMutableArray array];
    for (NSRunningApplication *application in running) {
        NSString *executablePath = application.executableURL.path;
        if (executablePath.length == 0) continue;
        if ([executablePath hasPrefix:self.enhancedAppURL.path]) {
            [application activateWithOptions:NSApplicationActivateIgnoringOtherApps];
            return;
        }
        [otherInstances addObject:application];
    }
    if (otherInstances.count > 0) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"原版微信仍在运行";
        alert.informativeText = @"请先完全退出所有微信实例，避免两个同 bundle id 的 App 争用数据目录。";
        [alert runModal];
        return;
    }

    NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
    configuration.createsNewApplicationInstance = YES;
    [[NSWorkspace sharedWorkspace] openApplicationAtURL:self.enhancedAppURL
                                          configuration:configuration
                                      completionHandler:^(NSRunningApplication *app, NSError *launchError) {
        if (launchError) {
            dispatch_async(dispatch_get_main_queue(), ^{
                NSAlert *alert = [[NSAlert alloc] init];
                alert.alertStyle = NSAlertStyleCritical;
                alert.messageText = @"无法启动增强版微信";
                alert.informativeText = launchError.localizedDescription;
                [alert runModal];
            });
        } else {
            [self appendLog:[NSString stringWithFormat:@"已启动: %@", app.bundleURL.path ?: self.enhancedAppURL.path]];
        }
    }];
}

- (void)revealEnhancedCopy:(id)sender {
    (void)sender;
    if (![[NSFileManager defaultManager] fileExistsAtPath:self.enhancedAppURL.path]) return;
    [[NSWorkspace sharedWorkspace] activateFileViewerSelectingURLs:@[self.enhancedAppURL]];
}

@end

static void CQPrintUsage(void) {
    fprintf(stderr,
        "纯情助手\n"
        "\n"
        "GUI:\n"
        "  Chunqing\n"
        "\n"
        "Diagnostics:\n"
        "  Chunqing --inspect <WeChat.app>\n"
        "  Chunqing --inject <binary> <load-path>\n"
        "  Chunqing --entitlements <binary>\n"
        "  Chunqing --install --source <WeChat.app> --output <path> "
        "--dylib <Chunqing.dylib> [--replace]\n"
        "                                  [--bundle-id <id>] [--display-name <name>]\n"
        "  Chunqing --supported\n"
        "\n"
        "多开副本：安装时传入不同的 --bundle-id（如 com.tencent.xinWeChat.WCRefineMulti2），\n"
        "副本将获得独立沙盒数据目录，可与原版微信同时运行。\n");
}

static NSString *CQArgumentValue(NSArray<NSString *> *arguments, NSString *name) {
    NSUInteger index = [arguments indexOfObject:name];
    if (index == NSNotFound || index + 1 >= arguments.count) return nil;
    return arguments[index + 1];
}

static int CQRunCLI(NSArray<NSString *> *arguments) {
    NSString *command = arguments.firstObject;
    NSError *error = nil;

    if ([command isEqualToString:@"--help"] || [command isEqualToString:@"-h"]) {
        CQPrintUsage();
        return 0;
    }
    if ([command isEqualToString:@"--supported"]) {
        for (NSString *line in CQSupportedBuildDescriptions()) {
            printf("%s\n", line.UTF8String);
        }
        return 0;
    }
    if ([command isEqualToString:@"--inspect"]) {
        if (arguments.count != 2) {
            CQPrintUsage();
            return 2;
        }
        CQAppInspection inspection{};
        if (!CQInspectWeChatApp(arguments[1], &inspection, &error)) {
            fprintf(stderr, "error: %s\n", error.localizedDescription.UTF8String ?: "unknown error");
            return 2;
        }
        printf("supported=%s\nversion=%s\nbuild=%s\n",
               inspection.supported ? "yes" : "no",
               inspection.shortVersion.UTF8String ?: "",
               inspection.buildVersion.UTF8String ?: "");
        if (inspection.supported) {
            printf("state=%s\n", inspection.alreadyPatched ? "already-patched" : "pristine");
        } else if (inspection.failureReason.length) {
            printf("note=%s\n", inspection.failureReason.UTF8String);
        }
        return inspection.supported ? 0 : 1;
    }
    if ([command isEqualToString:@"--inject"]) {
        if (arguments.count != 3) {
            CQPrintUsage();
            return 2;
        }
        if (!CQInjectDylibLoadCommand(arguments[1], arguments[2], &error)) {
            fprintf(stderr, "error: %s\n", error.localizedDescription.UTF8String ?: "unknown error");
            return 2;
        }
        printf("ok\n");
        return 0;
    }
    if ([command isEqualToString:@"--entitlements"]) {
        if (arguments.count != 2) {
            CQPrintUsage();
            return 2;
        }
        NSDictionary<NSString *, id> *entitlements = nil;
        if (!CQReadExecutableEntitlements(arguments[1], &entitlements, &error)) {
            fprintf(stderr, "error: %s\n", error.localizedDescription.UTF8String ?: "unknown error");
            return 2;
        }
        NSData *json = [NSJSONSerialization dataWithJSONObject:entitlements
                                                       options:NSJSONWritingPrettyPrinted
                                                         error:&error];
        if (!json) {
            fprintf(stderr, "error: %s\n", error.localizedDescription.UTF8String ?: "unknown error");
            return 2;
        }
        fwrite(json.bytes, 1, json.length, stdout);
        fputc('\n', stdout);
        return 0;
    }
    if ([command isEqualToString:@"--install"]) {
        NSString *source = CQArgumentValue(arguments, @"--source");
        NSString *output = CQArgumentValue(arguments, @"--output");
        NSString *dylib = CQArgumentValue(arguments, @"--dylib");
        NSString *bundleIdentifier = CQArgumentValue(arguments, @"--bundle-id");
        NSString *displayName = CQArgumentValue(arguments, @"--display-name");
        BOOL replace = [arguments containsObject:@"--replace"];
        if (!source || !output || !dylib) {
            CQPrintUsage();
            return 2;
        }
        BOOL succeeded = CQInstallEnhancedCopyWithOptions(
            [NSURL fileURLWithPath:source isDirectory:YES],
            [NSURL fileURLWithPath:output isDirectory:YES],
            dylib,
            bundleIdentifier,
            displayName,
            replace,
            ^(NSString *message) {
                fprintf(stderr, "%s\n", message.UTF8String);
            },
            &error);
        if (!succeeded) {
            fprintf(stderr, "error: %s\n", error.localizedDescription.UTF8String ?: "unknown error");
            return 2;
        }
        printf("installed=%s\n", output.UTF8String);
        return 0;
    }

    CQPrintUsage();
    return 2;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        NSMutableArray<NSString *> *arguments = [NSMutableArray array];
        for (int index = 1; index < argc; ++index) {
            [arguments addObject:@(argv[index])];
        }
        if (arguments.count > 0) {
            return CQRunCLI(arguments);
        }

        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
        CQAppDelegate *delegate = [[CQAppDelegate alloc] init];
        NSApp.delegate = delegate;
        [NSApp run];
        (void)delegate;
    }
    return 0;
}
