#import "CQPanel.h"

@implementation CQPanelItem
@end

@implementation CQPanelSection
+ (instancetype)title:(NSString *)title items:(NSArray<CQPanelItem *> *)items {
    return [self title:title items:items footer:nil];
}
+ (instancetype)title:(NSString *)title items:(NSArray<CQPanelItem *> *)items footer:(NSString *)footer {
    CQPanelSection *section = [[self alloc] init];
    section.title = title;
    section.items = items;
    section.footer = footer;
    return section;
}
@end

@implementation CQPanelPage
+ (instancetype)title:(NSString *)title
               symbol:(NSString *)symbol
                color:(NSColor *)color
             sections:(NSArray<CQPanelSection *> *)sections {
    CQPanelPage *page = [[self alloc] init];
    page.title = title;
    page.symbol = symbol;
    page.color = color;
    page.sections = sections;
    return page;
}
@end

static const CGFloat kContentWidth = 560;
static const CGFloat kRowInset = 14;

static NSColor *Dynamic(CGFloat light, CGFloat dark) {
    return [NSColor colorWithName:nil dynamicProvider:^NSColor *(NSAppearance *appearance) {
        const BOOL isDark = [[appearance bestMatchFromAppearancesWithNames:
            @[NSAppearanceNameAqua, NSAppearanceNameDarkAqua]] isEqualToString:NSAppearanceNameDarkAqua];
        return [NSColor colorWithWhite:isDark ? 1 : 0 alpha:isDark ? dark : light];
    }];
}

static NSTextField *Label(NSString *text, NSFont *font, NSColor *color) {
    NSTextField *label = [NSTextField wrappingLabelWithString:text ?: @""];
    label.font = font;
    label.textColor = color;
    label.selectable = NO;
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [label setContentCompressionResistancePriority:NSLayoutPriorityDefaultLow
                                    forOrientation:NSLayoutConstraintOrientationHorizontal];
    return label;
}

@interface CQFlippedView : NSView
@end
@implementation CQFlippedView
- (BOOL)isFlipped { return YES; }
@end

#pragma mark - 一行

@interface CQPanelRow : NSView
@property(nonatomic, strong) CQPanelItem *item;
@property(nonatomic, strong) NSTextField *titleLabel;
@property(nonatomic, strong) NSTextField *detailLabel;
@property(nonatomic, strong) NSView *control;
@end

@implementation CQPanelRow

- (instancetype)initWithItem:(CQPanelItem *)item {
    if (!(self = [super initWithFrame:NSZeroRect])) return nil;
    _item = item;
    self.translatesAutoresizingMaskIntoConstraints = NO;
    _titleLabel = Label(item.title, [NSFont systemFontOfSize:13], NSColor.labelColor);
    _detailLabel = Label(@"", [NSFont systemFontOfSize:11], NSColor.secondaryLabelColor);
    NSStackView *text = [NSStackView stackViewWithViews:@[_titleLabel, _detailLabel]];
    text.orientation = NSUserInterfaceLayoutOrientationVertical;
    text.alignment = NSLayoutAttributeLeading;
    text.spacing = 2;
    text.translatesAutoresizingMaskIntoConstraints = NO;
    _control = [self makeControl];
    _control.translatesAutoresizingMaskIntoConstraints = NO;
    [_control setContentHuggingPriority:NSLayoutPriorityRequired
                         forOrientation:NSLayoutConstraintOrientationHorizontal];
    [_control setContentCompressionResistancePriority:NSLayoutPriorityRequired
                                       forOrientation:NSLayoutConstraintOrientationHorizontal];
    [self addSubview:text];
    [self addSubview:_control];
    [NSLayoutConstraint activateConstraints:@[
        [text.leadingAnchor constraintEqualToAnchor:self.leadingAnchor constant:kRowInset],
        [text.trailingAnchor constraintLessThanOrEqualToAnchor:_control.leadingAnchor constant:-16],
        [text.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [text.topAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor constant:9],
        [_control.trailingAnchor constraintEqualToAnchor:self.trailingAnchor constant:-kRowInset],
        [_control.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [_control.topAnchor constraintGreaterThanOrEqualToAnchor:self.topAnchor constant:8],
        [self.heightAnchor constraintGreaterThanOrEqualToConstant:40],
    ]];
    [self reload];
    return self;
}

- (NSView *)makeControl {
    CQPanelItem *item = self.item;
    if (item.control) return item.control;
    if (item.submenu) {
        NSButton *button = [NSButton buttonWithTitle:item.buttonTitle ?: @"选择" target:self action:@selector(openMenu:)];
        button.image = [NSImage imageWithSystemSymbolName:@"chevron.down" accessibilityDescription:nil];
        button.imagePosition = NSImageTrailing;
        button.symbolConfiguration = [NSImageSymbolConfiguration configurationWithPointSize:9
                                                                                     weight:NSFontWeightSemibold];
        return button;
    }
    if (!item.action) {
        NSTextField *value = [NSTextField labelWithString:@""];
        value.textColor = NSColor.secondaryLabelColor;
        value.selectable = YES;
        return value;
    }
    if ([NSStringFromSelector(item.action) hasPrefix:@"toggle"]) {
        NSSwitch *toggle = [[NSSwitch alloc] initWithFrame:NSZeroRect];
        toggle.controlSize = NSControlSizeSmall;
        toggle.target = self;
        toggle.action = @selector(perform:);
        return toggle;
    }
    return [NSButton buttonWithTitle:item.buttonTitle ?: @"设置…" target:self action:@selector(perform:)];
}

- (void)reload {
    CQPanelItem *item = self.item;
    self.titleLabel.stringValue = item.title;
    self.titleLabel.textColor = item.enabled ? NSColor.labelColor : NSColor.tertiaryLabelColor;
    NSString *detail = item.toolTip.length ? item.toolTip : item.detail;
    self.detailLabel.stringValue = detail ?: @"";
    self.detailLabel.hidden = detail.length == 0;
    if ([self.control isKindOfClass:NSControl.class]) {
        ((NSControl *)self.control).enabled = item.enabled;
        self.control.accessibilityLabel = item.title;
    }
    if ([self.control isKindOfClass:NSSwitch.class]) {
        ((NSSwitch *)self.control).state = item.state;
    } else if (item.submenu && item.buttonTitle) {
        ((NSButton *)self.control).title = item.buttonTitle;
    } else if (!item.action && !item.submenu && !item.control) {
        ((NSTextField *)self.control).stringValue = item.value ?: @"";
    }
}

- (void)perform:(id)sender {
    (void)sender;
    CQPanelItem *item = self.item;
    [NSApp sendAction:item.action to:item.target from:item];
    // 动作被拒绝时，开关要弹回真实状态。
    [self reload];
}

- (void)openMenu:(NSButton *)button {
    [self.item.submenu popUpMenuPositioningItem:nil
                                     atLocation:NSMakePoint(0, button.isFlipped ? NSMaxY(button.bounds) + 4 : -4)
                                         inView:button];
}

@end

#pragma mark - 一组

static NSView *SectionCard(CQPanelSection *section, NSMutableArray<CQPanelRow *> *rows) {
    NSBox *card = [[NSBox alloc] initWithFrame:NSZeroRect];
    card.boxType = NSBoxCustom;
    card.titlePosition = NSNoTitle;
    card.cornerRadius = 10;
    card.borderWidth = 1;
    card.borderColor = Dynamic(0.07, 0.08);
    card.fillColor = Dynamic(0.025, 0.05);
    card.contentViewMargins = NSZeroSize;
    card.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *content = [[CQFlippedView alloc] initWithFrame:NSZeroRect];
    card.contentView = content;
    NSLayoutYAxisAnchor *top = content.topAnchor;
    for (CQPanelItem *item in section.items) {
        CQPanelRow *row = [[CQPanelRow alloc] initWithItem:item];
        [rows addObject:row];
        [content addSubview:row];
        if (item != section.items.firstObject) {
            NSBox *line = [[NSBox alloc] initWithFrame:NSZeroRect];
            line.boxType = NSBoxCustom;
            line.borderWidth = 0;
            line.fillColor = Dynamic(0.07, 0.08);
            line.translatesAutoresizingMaskIntoConstraints = NO;
            [content addSubview:line];
            [NSLayoutConstraint activateConstraints:@[
                [line.heightAnchor constraintEqualToConstant:1],
                [line.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:kRowInset],
                [line.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-kRowInset],
                [line.topAnchor constraintEqualToAnchor:row.topAnchor],
            ]];
        }
        [NSLayoutConstraint activateConstraints:@[
            [row.topAnchor constraintEqualToAnchor:top],
            [row.leadingAnchor constraintEqualToAnchor:content.leadingAnchor],
            [row.trailingAnchor constraintEqualToAnchor:content.trailingAnchor],
        ]];
        top = row.bottomAnchor;
    }
    [content.bottomAnchor constraintEqualToAnchor:top].active = YES;
    return card;
}

#pragma mark - 窗口

@interface CQPanel () <NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate, NSSearchFieldDelegate>
@property(nonatomic, copy) NSArray<CQPanelPage *> *pages;
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSTableView *table;
@property(nonatomic, strong) NSSearchField *search;
@property(nonatomic, strong) NSScrollView *scroll;
@property(nonatomic, strong) NSMutableArray<CQPanelRow *> *rows;
@end

@implementation CQPanel

- (instancetype)initWithPages:(NSArray<CQPanelPage *> *)pages {
    if ((self = [super init])) {
        _pages = [pages copy];
        _rows = [NSMutableArray array];
    }
    return self;
}

- (void)show {
    if (!self.window) [self build];
    if (self.willRefresh) self.willRefresh();
    [self.window makeKeyAndOrderFront:nil];
    [NSApp activateIgnoringOtherApps:YES];
}

- (void)reload {
    if (!self.window.visible) return;
    for (CQPanelRow *row in self.rows) [row reload];
}

- (void)build {
    self.search = [[NSSearchField alloc] initWithFrame:NSZeroRect];
    self.search.placeholderString = @"搜索功能";
    self.search.delegate = self;
    self.search.translatesAutoresizingMaskIntoConstraints = NO;

    self.table = [[NSTableView alloc] initWithFrame:NSZeroRect];
    self.table.style = NSTableViewStyleSourceList;
    self.table.headerView = nil;
    self.table.rowHeight = 32;
    self.table.backgroundColor = NSColor.clearColor;
    self.table.dataSource = self;
    self.table.delegate = self;
    [self.table addTableColumn:[[NSTableColumn alloc] initWithIdentifier:@"page"]];
    NSScrollView *list = [[NSScrollView alloc] initWithFrame:NSZeroRect];
    list.documentView = self.table;
    list.drawsBackground = NO;
    list.hasVerticalScroller = YES;
    list.autohidesScrollers = YES;
    list.translatesAutoresizingMaskIntoConstraints = NO;

    NSViewController *sidebar = [[NSViewController alloc] init];
    sidebar.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 200, 600)];
    [sidebar.view addSubview:self.search];
    [sidebar.view addSubview:list];
    [NSLayoutConstraint activateConstraints:@[
        [self.search.topAnchor constraintEqualToAnchor:sidebar.view.safeAreaLayoutGuide.topAnchor constant:6],
        [self.search.leadingAnchor constraintEqualToAnchor:sidebar.view.leadingAnchor constant:12],
        [self.search.trailingAnchor constraintEqualToAnchor:sidebar.view.trailingAnchor constant:-12],
        [list.topAnchor constraintEqualToAnchor:self.search.bottomAnchor constant:8],
        [list.leadingAnchor constraintEqualToAnchor:sidebar.view.leadingAnchor],
        [list.trailingAnchor constraintEqualToAnchor:sidebar.view.trailingAnchor],
        [list.bottomAnchor constraintEqualToAnchor:sidebar.view.bottomAnchor],
    ]];

    self.scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, kContentWidth + 60, 600)];
    self.scroll.drawsBackground = NO;
    self.scroll.hasVerticalScroller = YES;
    self.scroll.autohidesScrollers = YES;
    NSViewController *detail = [[NSViewController alloc] init];
    detail.view = self.scroll;

    NSSplitViewController *split = [[NSSplitViewController alloc] init];
    NSSplitViewItem *left = [NSSplitViewItem sidebarWithViewController:sidebar];
    left.minimumThickness = 190;
    left.maximumThickness = 240;
    left.canCollapse = NO;
    NSSplitViewItem *right = [NSSplitViewItem splitViewItemWithViewController:detail];
    right.minimumThickness = kContentWidth + 40;
    split.splitViewItems = @[left, right];

    self.window = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, 840, 620)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                            NSWindowStyleMaskResizable | NSWindowStyleMaskFullSizeContentView
                    backing:NSBackingStoreBuffered
                      defer:NO];
    self.window.releasedWhenClosed = NO;
    self.window.delegate = self;
    self.window.toolbar = [[NSToolbar alloc] initWithIdentifier:@"ChunqingPanel"];
    self.window.toolbarStyle = NSWindowToolbarStyleUnified;
    self.window.contentViewController = split;
    [self.window setContentSize:NSMakeSize(840, 620)];
    self.window.contentMinSize = NSMakeSize(800, 420);
    [self.window center];
    self.window.initialFirstResponder = self.table;
    [self.table reloadData];
    [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
}

- (void)windowDidBecomeKey:(NSNotification *)notification {
    (void)notification;
    if (self.willRefresh) self.willRefresh();
}

#pragma mark 侧栏

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    return (NSInteger)self.pages.count;
}

- (NSView *)tableView:(NSTableView *)tableView viewForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    (void)tableView;
    (void)column;
    CQPanelPage *page = self.pages[(NSUInteger)row];
    NSTableCellView *cell = [[NSTableCellView alloc] initWithFrame:NSZeroRect];
    NSBox *tile = [[NSBox alloc] initWithFrame:NSZeroRect];
    tile.boxType = NSBoxCustom;
    tile.borderWidth = 0;
    tile.cornerRadius = 5.5;
    tile.fillColor = page.color;
    tile.contentViewMargins = NSZeroSize;
    tile.translatesAutoresizingMaskIntoConstraints = NO;
    NSImage *symbol = [[NSImage imageWithSystemSymbolName:page.symbol accessibilityDescription:nil]
        imageWithSymbolConfiguration:[NSImageSymbolConfiguration configurationWithPointSize:11
                                                                                     weight:NSFontWeightSemibold]];
    NSImageView *icon = [NSImageView imageViewWithImage:symbol ?: [[NSImage alloc] init]];
    icon.contentTintColor = NSColor.whiteColor;
    icon.translatesAutoresizingMaskIntoConstraints = NO;
    NSTextField *label = [NSTextField labelWithString:page.title];
    label.translatesAutoresizingMaskIntoConstraints = NO;
    [cell addSubview:tile];
    [cell addSubview:icon];
    [cell addSubview:label];
    cell.textField = label;
    [NSLayoutConstraint activateConstraints:@[
        [tile.leadingAnchor constraintEqualToAnchor:cell.leadingAnchor constant:2],
        [tile.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
        [tile.widthAnchor constraintEqualToConstant:22],
        [tile.heightAnchor constraintEqualToConstant:22],
        [icon.centerXAnchor constraintEqualToAnchor:tile.centerXAnchor],
        [icon.centerYAnchor constraintEqualToAnchor:tile.centerYAnchor],
        [label.leadingAnchor constraintEqualToAnchor:tile.trailingAnchor constant:8],
        [label.trailingAnchor constraintLessThanOrEqualToAnchor:cell.trailingAnchor],
        [label.centerYAnchor constraintEqualToAnchor:cell.centerYAnchor],
    ]];
    return cell;
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    (void)notification;
    if (self.table.selectedRow < 0) return;
    self.search.stringValue = @"";
    CQPanelPage *page = self.pages[(NSUInteger)self.table.selectedRow];
    [self showTitle:page.title sections:page.sections];
}

- (void)controlTextDidChange:(NSNotification *)notification {
    (void)notification;
    NSString *query = [self.search.stringValue
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    if (query.length == 0) {
        if (self.table.selectedRow < 0) {
            [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
        }
        return;
    }
    [self.table deselectAll:nil];
    NSMutableSet *seen = [NSMutableSet set];
    NSMutableArray *sections = [NSMutableArray array];
    // 概览页的常用项在别的页里也有，从后面的页找起就不会重复。
    for (CQPanelPage *page in self.pages.reverseObjectEnumerator) {
        NSMutableArray *matches = [NSMutableArray array];
        for (CQPanelSection *section in page.sections) {
            for (CQPanelItem *item in section.items) {
                NSString *text = [NSString stringWithFormat:@"%@ %@ %@ %@", page.title, section.title ?: @"",
                    item.title, item.toolTip.length ? item.toolTip : (item.detail ?: @"")];
                if ([seen containsObject:item] || ![text localizedCaseInsensitiveContainsString:query]) continue;
                [seen addObject:item];
                [matches addObject:item];
            }
        }
        if (matches.count) [sections insertObject:[CQPanelSection title:page.title items:matches] atIndex:0];
    }
    if (sections.count == 0) [sections addObject:[CQPanelSection title:@"没有找到相关功能" items:@[]]];
    [self showTitle:@"搜索结果" sections:sections];
}

#pragma mark 内容

- (void)showTitle:(NSString *)title sections:(NSArray<CQPanelSection *> *)sections {
    self.window.title = title;
    [self.rows removeAllObjects];
    NSStackView *stack = [[NSStackView alloc] initWithFrame:NSZeroRect];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 6;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    for (CQPanelSection *section in sections) {
        NSView *last = nil;
        if (section.title.length) {
            last = Label(section.title, [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold], NSColor.labelColor);
            [stack addArrangedSubview:last];
        }
        if (section.items.count) {
            last = SectionCard(section, self.rows);
            [stack addArrangedSubview:last];
            [last.widthAnchor constraintEqualToAnchor:stack.widthAnchor].active = YES;
        }
        if (section.footer.length) {
            last = Label(section.footer, [NSFont systemFontOfSize:11], NSColor.secondaryLabelColor);
            [stack addArrangedSubview:last];
        }
        if (last) [stack setCustomSpacing:20 afterView:last];
    }
    CQFlippedView *document = [[CQFlippedView alloc] initWithFrame:NSZeroRect];
    document.translatesAutoresizingMaskIntoConstraints = NO;
    [document addSubview:stack];
    self.scroll.documentView = document;
    NSView *clip = self.scroll.contentView;
    NSLayoutConstraint *fill = [stack.widthAnchor constraintEqualToAnchor:document.widthAnchor constant:-40];
    fill.priority = NSLayoutPriorityDefaultHigh;
    [NSLayoutConstraint activateConstraints:@[
        [document.topAnchor constraintEqualToAnchor:clip.topAnchor],
        [document.leadingAnchor constraintEqualToAnchor:clip.leadingAnchor],
        [document.widthAnchor constraintEqualToAnchor:clip.widthAnchor],
        [stack.topAnchor constraintEqualToAnchor:document.topAnchor constant:10],
        [stack.bottomAnchor constraintEqualToAnchor:document.bottomAnchor constant:-24],
        [stack.centerXAnchor constraintEqualToAnchor:document.centerXAnchor],
        [stack.widthAnchor constraintLessThanOrEqualToConstant:680],
        fill,
    ]];
    [self.scroll layoutSubtreeIfNeeded];
    [document scrollPoint:NSMakePoint(0, -self.scroll.contentInsets.top)];
}

@end
