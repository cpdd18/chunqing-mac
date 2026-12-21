#import "CQRuleWindow.h"

#import "CQAutoReply.h"
#import "CQConfigStore.h"
#import "CQLinkOpen.h"
#import "CQOriginalID.h"
#import "CQRules.h"
#import "CQSessionPicker.h"

#import <AppKit/AppKit.h>

NSString *const CQRulesDidChangeNotification = @"ChunqingRulesChanged";

/// 一组「标签 + 控件」，每个控件对应字典里的一个键。
@interface CQForm : NSObject
@property(nonatomic, strong) NSGridView *grid;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSView *> *controls;
@property(nonatomic, strong) NSMutableDictionary<NSString *, NSArray<NSString *> *> *choices;
@end

@implementation CQForm

- (instancetype)init {
    if ((self = [super init])) {
        _grid = [NSGridView gridViewWithNumberOfColumns:2 rows:0];
        _grid.rowSpacing = 8;
        _grid.columnSpacing = 10;
        _controls = [NSMutableDictionary dictionary];
        _choices = [NSMutableDictionary dictionary];
        _grid.translatesAutoresizingMaskIntoConstraints = NO;
    }
    return self;
}

- (void)addLabel:(NSString *)label view:(NSView *)view {
    NSGridRow *row = [self.grid addRowWithViews:@[[NSTextField labelWithString:label], view]];
    row.yPlacement = NSGridCellPlacementTop;
    [self.grid columnAtIndex:0].xPlacement = NSGridCellPlacementTrailing;
}

- (void)field:(NSString *)key label:(NSString *)label hint:(NSString *)hint {
    NSTextField *field = [NSTextField textFieldWithString:@""];
    field.placeholderString = hint;
    [field.widthAnchor constraintEqualToConstant:400].active = YES;
    self.controls[key] = field;
    [self addLabel:label view:field];
}

- (void)text:(NSString *)key label:(NSString *)label hint:(NSString *)hint {
    NSScrollView *scroll = [NSTextView scrollableTextView];
    scroll.borderType = NSBezelBorder;
    NSTextView *text = scroll.documentView;
    text.richText = NO;
    text.automaticQuoteSubstitutionEnabled = NO;
    text.automaticDashSubstitutionEnabled = NO;
    text.font = [NSFont systemFontOfSize:12];
    text.accessibilityLabel = label;
    scroll.toolTip = hint;
    [scroll.widthAnchor constraintEqualToConstant:400].active = YES;
    [scroll.heightAnchor constraintEqualToConstant:54].active = YES;
    self.controls[key] = text;
    [self addLabel:label view:scroll];
    NSTextField *note = [NSTextField wrappingLabelWithString:hint];
    note.font = [NSFont systemFontOfSize:11];
    note.textColor = NSColor.secondaryLabelColor;
    note.preferredMaxLayoutWidth = 400;
    [self addLabel:@"" view:note];
}

- (void)check:(NSString *)key title:(NSString *)title {
    NSButton *button = [NSButton checkboxWithTitle:title target:nil action:nil];
    self.controls[key] = button;
    [self addLabel:@"" view:button];
}

/// options 依次是 值、标题、值、标题…
- (void)popup:(NSString *)key label:(NSString *)label options:(NSArray<NSString *> *)options {
    NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    NSMutableArray *values = [NSMutableArray array];
    for (NSUInteger index = 0; index + 1 < options.count; index += 2) {
        [values addObject:options[index]];
        [popup addItemWithTitle:options[index + 1]];
    }
    self.choices[key] = values;
    self.controls[key] = popup;
    [self addLabel:label view:popup];
}

- (void)setValues:(NSDictionary *)values {
    [self.controls enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSView *view, BOOL *stop) {
        (void)stop;
        id value = values[key];
        if ([view isKindOfClass:NSPopUpButton.class]) {
            NSUInteger index = [self.choices[key] indexOfObject:[value description] ?: @""];
            [(NSPopUpButton *)view selectItemAtIndex:index == NSNotFound ? 0 : (NSInteger)index];
        } else if ([view isKindOfClass:NSButton.class]) {
            ((NSButton *)view).state = value == nil || [value boolValue]
                ? NSControlStateValueOn : NSControlStateValueOff;
        } else {
            NSString *text = [value isKindOfClass:NSArray.class]
                ? [value componentsJoinedByString:@"\n"] : [value description] ?: @"";
            if ([view isKindOfClass:NSTextView.class]) ((NSTextView *)view).string = text;
            else ((NSTextField *)view).stringValue = text;
        }
    }];
}

- (NSMutableDictionary *)values {
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    [self.controls enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSView *view, BOOL *stop) {
        (void)stop;
        if ([view isKindOfClass:NSPopUpButton.class]) {
            result[key] = self.choices[key][MAX(0, ((NSPopUpButton *)view).indexOfSelectedItem)];
        } else if ([view isKindOfClass:NSButton.class]) {
            result[key] = @(((NSButton *)view).state == NSControlStateValueOn);
        } else if ([view isKindOfClass:NSTextView.class]) {
            result[key] = [((NSTextView *)view).string copy];
        } else {
            result[key] = [((NSTextField *)view).stringValue copy];
        }
    }];
    return result;
}

/// 把微信当前打开的会话加进名单。
- (void)addFrontSessionTo:(NSString *)key {
    NSString *session = CQOriginalIDFrontValue();
    NSTextView *text = (NSTextView *)self.controls[key];
    if (session.length == 0) {
        NSBeep();
        return;
    }
    NSMutableArray *items = [CQRuleList(text.string) mutableCopy];
    if (![items containsObject:session]) [items addObject:session];
    text.string = [items componentsJoinedByString:@"\n"];
}

@end

static void PickSessions(NSWindow *window, NSTextView *text) {
    CQSessionPickerPresent(window, CQRuleList(text.string), ^(NSArray<NSString *> *sessions) {
        text.string = [sessions componentsJoinedByString:@"\n"];
    });
}

static NSWindow *MakeWindow(NSString *title, NSSize size) {
    NSWindow *window = [[NSWindow alloc]
        initWithContentRect:NSMakeRect(0, 0, size.width, size.height)
                  styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
                    backing:NSBackingStoreBuffered defer:NO];
    window.title = title;
    window.releasedWhenClosed = NO;
    return window;
}

static void Pin(NSView *view, NSView *parent, CGFloat left) {
    view.translatesAutoresizingMaskIntoConstraints = NO;
    [parent addSubview:view];
    [NSLayoutConstraint activateConstraints:@[
        [view.topAnchor constraintEqualToAnchor:parent.topAnchor constant:18],
        [view.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor constant:left],
        [view.trailingAnchor constraintLessThanOrEqualToAnchor:parent.trailingAnchor constant:-18],
        [view.bottomAnchor constraintLessThanOrEqualToAnchor:parent.bottomAnchor constant:-18],
    ]];
}

static void Warn(NSWindow *window, NSString *title, NSString *detail) {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = title;
    alert.informativeText = detail;
    [alert beginSheetModalForWindow:window completionHandler:nil];
}

static void Saved(void) {
    CQConfigStoreBumpRevision();
    [NSNotificationCenter.defaultCenter postNotificationName:CQRulesDidChangeNotification object:nil];
}

static NSString *const kListHint = @"每行一个会话 ID（wxid_…、…@chatroom、…@openim），可在「原始 ID」里复制。";

#pragma mark - 名单类设置（收款、撤回）

@interface CQFilterWindow : NSObject
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) CQForm *form;
@property(nonatomic, copy) NSString *key;
@end

@implementation CQFilterWindow

- (instancetype)initWithKey:(NSString *)key title:(NSString *)title size:(NSSize)size
                      build:(void (^)(CQForm *form))build {
    if ((self = [super init])) {
        _key = [key copy];
        _window = MakeWindow(title, size);
        _form = [[CQForm alloc] init];
        const BOOL list = ![key isEqualToString:kCQLinkRulesKey];
        if (list) {
            [_form popup:@"mode" label:@"名单" options:@[@"0", @"不限制", @"1", @"仅名单内", @"2", @"排除名单内"]];
            [_form text:@"sessions" label:@"会话" hint:kListHint];
        }
        build(_form);
        NSStackView *buttons = [NSStackView stackViewWithViews:list ? @[
            [NSButton buttonWithTitle:@"选择会话…" target:self action:@selector(pick:)],
            [NSButton buttonWithTitle:@"加入当前会话" target:self action:@selector(addFront:)],
            [NSButton buttonWithTitle:@"保存" target:self action:@selector(save:)],
        ] : @[[NSButton buttonWithTitle:@"保存" target:self action:@selector(save:)]]];
        ((NSButton *)buttons.views.lastObject).keyEquivalent = @"\r";
        [_form addLabel:@"" view:buttons];
        Pin(_form.grid, _window.contentView, 18);
    }
    return self;
}

- (void)present {
    // 勾选框缺省是勾上的，这几项要明确写成关闭。
    NSMutableDictionary *values = [@{@"notify": @NO, @"receiveOwn": @NO} mutableCopy];
    if ([self.key isEqualToString:kCQLinkRulesKey]) values[@"enabled"] = @NO;
    [values addEntriesFromDictionary:
        [NSUserDefaults.standardUserDefaults dictionaryForKey:self.key] ?: @{}];
    [self.form setValues:values];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
}

- (void)addFront:(id)sender {
    (void)sender;
    [self.form addFrontSessionTo:@"sessions"];
}

- (void)pick:(id)sender {
    (void)sender;
    PickSessions(self.window, (NSTextView *)self.form.controls[@"sessions"]);
}

- (void)showHistory:(id)sender {
    (void)sender;
    NSArray *items = [NSUserDefaults.standardUserDefaults arrayForKey:kCQReceiveHistoryKey] ?: @[];
    NSArray *head = [items subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)20, items.count))];
    Warn(self.window, [NSString stringWithFormat:@"领取记录（共 %lu 条，显示最近 20 条）", (unsigned long)items.count],
         head.count ? [head componentsJoinedByString:@"\n"] : @"还没有领取记录。");
}

- (void)clearHistory:(id)sender {
    (void)sender;
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kCQReceiveHistoryKey];
    Warn(self.window, @"领取记录已清空", @"");
}

- (void)save:(id)sender {
    (void)sender;
    NSDictionary *values = self.form.values;
    for (NSArray *pair in @[@[@"pauseStart", @"pauseEnd"]]) {
        NSString *start = values[pair[0]], *end = values[pair[1]];
        if ((start.length || end.length) && !CQRuleHasWindow(start, end)) {
            Warn(self.window, @"暂停时段无效", @"开始和结束都要填写，格式如 23:00，且不能相同。");
            return;
        }
    }
    for (NSString *line in [values[@"rules"] componentsSeparatedByString:@"\n"]) {
        NSString *browser = [[line componentsSeparatedByString:@"="].lastObject
            stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (line.length == 0) continue;
        if (![line containsString:@"="] || browser.length == 0 || !CQLinkBrowserURL(browser)) {
            Warn(self.window, @"这一行不能用", [line stringByAppendingString:
                @"\n\n格式是「域名=浏览器」，浏览器要写已安装的应用名（如 Safari）或 bundle id。"]);
            return;
        }
    }
    [NSUserDefaults.standardUserDefaults setObject:values forKey:self.key];
    Saved();
    [self.window close];
}

@end

#pragma mark - 自动回复

@interface CQAutoReplyWindow : NSObject <NSTableViewDataSource, NSTableViewDelegate>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSTableView *table;
@property(nonatomic, strong) CQForm *form;
@property(nonatomic, strong) NSTextField *testField;
@property(nonatomic, strong) NSTextView *excludeView;
@property(nonatomic, strong) NSMutableArray<NSDictionary *> *rules;
@property(nonatomic, assign) NSInteger editing;
@end

@implementation CQAutoReplyWindow

- (instancetype)init {
    if ((self = [super init])) [self build];
    return self;
}

- (void)build {
    self.editing = -1;
    self.window = MakeWindow(@"自动回复", NSMakeSize(816, 880));
    self.table = [[NSTableView alloc] initWithFrame:NSZeroRect];
    NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:@"name"];
    column.title = @"规则（靠上的优先）";
    column.editable = NO;
    column.width = 190;
    [self.table addTableColumn:column];
    self.table.dataSource = self;
    self.table.delegate = self;
    NSScrollView *scroll = [[NSScrollView alloc] init];
    scroll.documentView = self.table;
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    [scroll.widthAnchor constraintEqualToConstant:210].active = YES;
    [scroll.heightAnchor constraintEqualToConstant:380].active = YES;

    NSScrollView *excludeScroll = [NSTextView scrollableTextView];
    excludeScroll.borderType = NSBezelBorder;
    self.excludeView = excludeScroll.documentView;
    self.excludeView.richText = NO;
    [excludeScroll.widthAnchor constraintEqualToConstant:210].active = YES;
    [excludeScroll.heightAnchor constraintEqualToConstant:90].active = YES;

    NSStackView *left = [NSStackView stackViewWithViews:@[
        scroll,
        [NSStackView stackViewWithViews:@[
            [NSButton buttonWithTitle:@"新建" target:self action:@selector(add:)],
            [NSButton buttonWithTitle:@"复制" target:self action:@selector(duplicate:)],
            [NSButton buttonWithTitle:@"上移" target:self action:@selector(moveUp:)],
            [NSButton buttonWithTitle:@"删除" target:self action:@selector(remove:)],
        ]],
        [NSTextField labelWithString:@"不给谁自动回复（每行一个 ID）"],
        excludeScroll,
        [NSButton buttonWithTitle:@"选择会话…" target:self action:@selector(pickExcluded:)],
        [NSButton buttonWithTitle:@"查看回复记录" target:self action:@selector(showLog:)],
    ]];
    left.orientation = NSUserInterfaceLayoutOrientationVertical;
    left.alignment = NSLayoutAttributeLeading;
    Pin(left, self.window.contentView, 18);

    CQForm *form = [[CQForm alloc] init];
    self.form = form;
    [form field:@"name" label:@"名称" hint:@"仅用于查找"];
    [form check:@"enabled" title:@"启用这条规则"];
    [form check:@"private" title:@"私聊生效"];
    [form check:@"group" title:@"群聊生效"];
    [form text:@"sessions" label:@"对象" hint:@"留空表示所有人。每行一个会话 ID。"];
    [form popup:@"trigger" label:@"触发" options:@[@"", @"收到文字", @"mention", @"群里有人 @我", @"mentionAll", @"群里有人 @所有人", @"pat", @"别人拍一拍我"]];
    [form popup:@"match" label:@"匹配" options:@[@"contains", @"包含关键词", @"exact", @"完全匹配", @"prefix", @"以关键词开头",
                                                  @"regex", @"正则表达式", @"any", @"任意内容"]];
    [form text:@"keywords" label:@"关键词" hint:@"逗号或换行分隔；正则只按换行分隔。"];
    [form popup:@"need" label:@"多个关键词" options:@[@"any", @"命中任意一个", @"all", @"必须全部命中"]];
    [form field:@"exclude" label:@"排除词" hint:@"出现这些词就不回复，逗号分隔"];
    [form text:@"replies" label:@"回复" hint:@"每行一条。可用 {name}、{content}、{time}。单独一行写 {转发夹1} 会改发临时转发夹里的第 1 条（图片、语音、视频等，需开启消息复读；转发夹重启微信后清空）。"];
    [form popup:@"order" label:@"多条回复" options:@[@"rotate", @"轮流", @"random", @"随机"]];
    [form popup:@"delayMode" label:@"等待方式" options:@[@"", @"按下面的延迟", @"human", @"拟人（按回复长度）"]];
    [form field:@"delayMin" label:@"最短延迟" hint:@"毫秒，默认 0，最多 60000"];
    [form field:@"delayMax" label:@"最长延迟" hint:@"毫秒，大于最短延迟时取随机值"];
    [form field:@"cooldown" label:@"冷却" hint:@"秒，同一会话两次回复的最短间隔，默认 10"];
    [form field:@"start" label:@"生效开始" hint:@"如 22:00，留空表示全天"];
    [form field:@"end" label:@"生效结束" hint:@"如 07:00，可跨零点"];
    self.testField = [NSTextField textFieldWithString:@""];
    self.testField.placeholderString = @"输入一句话，试试会命中哪条规则（不会发送）";
    [self.testField.widthAnchor constraintEqualToConstant:320].active = YES;
    [form addLabel:@"试一试" view:[NSStackView stackViewWithViews:@[
        self.testField, [NSButton buttonWithTitle:@"测试" target:self action:@selector(test:)]]]];
    NSButton *save = [NSButton buttonWithTitle:@"保存" target:self action:@selector(save:)];
    [form addLabel:@"" view:[NSStackView stackViewWithViews:@[
        [NSButton buttonWithTitle:@"选择对象…" target:self action:@selector(pick:)],
        [NSButton buttonWithTitle:@"加入当前会话" target:self action:@selector(addFront:)], save]]];
    Pin(form.grid, self.window.contentView, 262);
}

- (void)present {
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    self.rules = [([defaults arrayForKey:kCQAutoReplyRulesKey] ?: @[]) mutableCopy];
    self.excludeView.string = [CQRuleList([defaults objectForKey:kCQAutoReplyExcludeKey])
        componentsJoinedByString:@"\n"];
    if (self.rules.count == 0) [self.rules addObject:[self blankRule]];
    self.editing = -1;
    [self.table reloadData];
    [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:0] byExtendingSelection:NO];
    [self loadRow:0];
    [self.window center];
    [self.window makeKeyAndOrderFront:nil];
}

- (NSDictionary *)blankRule {
    return @{@"id": NSUUID.UUID.UUIDString, @"name": @"新规则", @"enabled": @YES,
             @"private": @YES, @"group": @NO, @"cooldown": @"10"};
}

- (void)loadRow:(NSInteger)row {
    self.editing = row;
    [self.form setValues:row >= 0 && row < (NSInteger)self.rules.count ? self.rules[row] : @{}];
}

/// 表单写回正在编辑的规则。切换、测试、保存前都要调用。
- (void)commitForm {
    if (self.editing < 0 || self.editing >= (NSInteger)self.rules.count) return;
    NSMutableDictionary *rule = self.form.values;
    rule[@"id"] = self.rules[self.editing][@"id"] ?: NSUUID.UUID.UUIDString;
    if ([rule[@"cooldown"] length] == 0) [rule removeObjectForKey:@"cooldown"];
    self.rules[self.editing] = rule;
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    return self.rules.count;
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    (void)tableView;
    (void)column;
    NSDictionary *rule = self.rules[row];
    const BOOL on = rule[@"enabled"] == nil || [rule[@"enabled"] boolValue];
    return [NSString stringWithFormat:@"%@%@", on ? @"" : @"（停用）",
            [rule[@"name"] length] ? rule[@"name"] : @"未命名规则"];
}

- (void)tableViewSelectionDidChange:(NSNotification *)notification {
    (void)notification;
    const NSInteger row = self.table.selectedRow;
    if (row < 0 || row == self.editing) return;
    const NSInteger previous = self.editing;
    [self commitForm];
    [self loadRow:row];
    if (previous >= 0 && previous < (NSInteger)self.rules.count) {
        [self.table reloadDataForRowIndexes:[NSIndexSet indexSetWithIndex:previous]
                              columnIndexes:[NSIndexSet indexSetWithIndex:0]];
    }
}

- (void)selectRow:(NSInteger)row {
    self.editing = -1;
    [self.table reloadData];
    if (row >= 0) [self.table selectRowIndexes:[NSIndexSet indexSetWithIndex:row] byExtendingSelection:NO];
    [self loadRow:row];
}

- (void)add:(id)sender {
    (void)sender;
    [self commitForm];
    if (self.rules.count >= 200) {
        NSBeep();
        return;
    }
    [self.rules addObject:[self blankRule]];
    [self selectRow:self.rules.count - 1];
}

- (void)duplicate:(id)sender {
    (void)sender;
    [self commitForm];
    const NSInteger row = self.editing;
    if (row < 0 || row >= (NSInteger)self.rules.count || self.rules.count >= 200) {
        NSBeep();
        return;
    }
    NSMutableDictionary *copy = [self.rules[row] mutableCopy];
    copy[@"id"] = NSUUID.UUID.UUIDString;
    copy[@"name"] = [copy[@"name"] ?: @"" stringByAppendingString:@" 副本"];
    [self.rules insertObject:copy atIndex:row + 1];
    [self selectRow:row + 1];
}

- (void)moveUp:(id)sender {
    (void)sender;
    [self commitForm];
    const NSInteger row = self.editing;
    if (row < 1) return;
    [self.rules exchangeObjectAtIndex:row withObjectAtIndex:row - 1];
    [self selectRow:row - 1];
}

- (void)remove:(id)sender {
    (void)sender;
    const NSInteger row = self.editing;
    if (row < 0 || row >= (NSInteger)self.rules.count) return;
    [self.rules removeObjectAtIndex:row];
    [self selectRow:MIN(row, (NSInteger)self.rules.count - 1)];
}

- (void)addFront:(id)sender {
    (void)sender;
    [self.form addFrontSessionTo:@"sessions"];
}

- (void)pick:(id)sender {
    (void)sender;
    PickSessions(self.window, (NSTextView *)self.form.controls[@"sessions"]);
}

- (void)pickExcluded:(id)sender {
    (void)sender;
    PickSessions(self.window, self.excludeView);
}

- (void)test:(id)sender {
    (void)sender;
    [self commitForm];
    NSDictionary *current = self.editing >= 0 ? self.rules[self.editing] : nil;
    CQIncomingMessage *message = [CQIncomingMessage new];
    NSString *session = CQRuleList(current[@"sessions"]).firstObject;
    const BOOL onlyGroup = current && ![current[@"private"] boolValue] && [current[@"group"] boolValue];
    message.session = session ?: (onlyGroup ? @"0@chatroom" : @"wxid_test");
    message.group = [message.session hasSuffix:@"chatroom"];
    message.sender = @"";
    message.text = self.testField.stringValue;
    message.mentionsMe = [current[@"trigger"] isEqual:@"mention"];
    message.mentionsAll = [current[@"trigger"] isEqual:@"mentionAll"];
    message.pat = [current[@"trigger"] isEqual:@"pat"];
    NSDictionary *rule = CQAutoReplyMatch(self.rules, CQRuleList(self.excludeView.string),
                                           message, CQRuleMinuteNow());
    Warn(self.window, rule ? [@"命中：" stringByAppendingString:rule[@"name"] ?: @"未命名规则"] : @"没有命中",
         rule ? CQRuleRender(CQRuleList([rule[@"replies"] componentsSeparatedByString:@"\n"]).firstObject,
                              @{@"name": @"对方", @"content": message.text, @"time": @"12:00"})
              : @"检查开关、对象、生效时间和关键词。");
}

- (void)save:(id)sender {
    (void)sender;
    [self commitForm];
    for (NSUInteger index = 0; index < self.rules.count; ++index) {
        NSDictionary *rule = self.rules[index];
        NSString *problem = [rule[@"enabled"] boolValue] ? CQAutoReplyProblem(rule) : nil;
        if (problem) {
            [self selectRow:index];
            Warn(self.window, [NSString stringWithFormat:@"「%@」还不能用", rule[@"name"]], problem);
            return;
        }
    }
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults setObject:self.rules forKey:kCQAutoReplyRulesKey];
    [defaults setObject:CQRuleList(self.excludeView.string) forKey:kCQAutoReplyExcludeKey];
    Saved();
    [self.window close];
}

- (void)showLog:(id)sender {
    (void)sender;
    NSArray<NSString *> *log = CQAutoReplyLog();
    NSArray *head = [log subarrayWithRange:NSMakeRange(0, MIN((NSUInteger)20, log.count))];
    Warn(self.window, @"最近的回复记录",
         head.count ? [head componentsJoinedByString:@"\n"] : @"本次启动后还没有命中。");
}

@end

void CQRuleWindowPresentAutoReply(void) {
    static CQAutoReplyWindow *window;
    if (!window) window = [[CQAutoReplyWindow alloc] init];
    [window present];
}

void CQRuleWindowPresentReceive(void) {
    static CQFilterWindow *window;
    if (!window) {
        window = [[CQFilterWindow alloc] initWithKey:kCQReceiveRulesKey title:@"红包与转账规则"
                                                 size:NSMakeSize(560, 800) build:^(CQForm *form) {
            [form popup:@"titleMatch" label:@"标题匹配" options:@[@"contains", @"包含", @"exact", @"完全匹配", @"regex", @"正则表达式"]];
            [form field:@"titleOnly" label:@"只领这些标题" hint:@"留空不限制，多个用逗号分隔"];
            [form field:@"titleExclude" label:@"不领这些标题" hint:@"如：测试,勿领（逗号分隔），优先于上一项"];
            [form field:@"pauseStart" label:@"暂停开始" hint:@"如 23:00，留空表示不暂停"];
            [form field:@"pauseEnd" label:@"暂停结束" hint:@"如 07:00，可跨零点"];
            [form text:@"sessionPauses" label:@"单独暂停" hint:@"每行「会话ID=23:00-07:00」，只对该会话暂停。"];
            [form field:@"randomDelay" label:@"随机延迟" hint:@"在领取延迟上再加 0 到这个毫秒数"];
            [form text:@"sessionDelays" label:@"单独延迟" hint:@"每行「会话ID=毫秒」，优先于上面的延迟，最多 20000。"];
            [form check:@"receiveOwn" title:@"领取自己发的群红包"];
            [form check:@"notify" title:@"领取成功后发系统通知"];
            [form field:@"forward" label:@"结果转发给" hint:@"会话 ID，留空不转发"];
            [form field:@"template" label:@"转发内容" hint:@"默认：已领取{kind} {amount} 来自 {session}"];
        }];
        [window.form addLabel:@"" view:[NSStackView stackViewWithViews:@[
            [NSButton buttonWithTitle:@"查看领取记录" target:window action:@selector(showHistory:)],
            [NSButton buttonWithTitle:@"清空领取记录" target:window action:@selector(clearHistory:)]]]];
    }
    [window present];
}

void CQRuleWindowPresentLinks(void) {
    static CQFilterWindow *window;
    if (!window) {
        window = [[CQFilterWindow alloc] initWithKey:kCQLinkRulesKey title:@"按网站选择浏览器"
                                                 size:NSMakeSize(560, 200) build:^(CQForm *form) {
            [form check:@"enabled" title:@"启用"];
            [form text:@"rules" label:@"规则"
                  hint:@"每行「域名=浏览器」，如 github.com=Google Chrome；*=Safari 表示其余网站。"
                       @"只影响交给系统打开的链接，微信自带浏览器里打开的不受影响。"];
        }];
    }
    [window present];
}

void CQRuleWindowPresentRecall(void) {
    static CQFilterWindow *window;
    if (!window) {
        window = [[CQFilterWindow alloc] initWithKey:kCQRecallRulesKey title:@"撤回提示与通知范围"
                                                 size:NSMakeSize(540, 320) build:^(CQForm *form) {
            [form check:@"private" title:@"私聊"];
            [form check:@"group" title:@"群聊"];
            [form check:@"openim" title:@"企业微信联系人"];
        }];
    }
    [window present];
}
