#import "CQSessionPicker.h"

#import "CQContactName.h"
#import "CQContactPicker.h"
#import "CQOriginalID.h"

@interface CQSessionPicker : NSObject <NSTableViewDataSource, NSTableViewDelegate>
@property(nonatomic, strong) NSWindow *window;
@property(nonatomic, strong) NSTableView *table;
@property(nonatomic, strong) NSSearchField *search;
@property(nonatomic, strong) NSArray<NSMutableDictionary<NSString *, id> *> *rows;
@property(nonatomic, strong) NSArray<NSMutableDictionary<NSString *, id> *> *visible;
@property(nonatomic, copy) NSArray<NSString *> *extra;
@property(nonatomic, copy) void (^completion)(NSArray<NSString *> *);
@end

static NSString *Title(NSDictionary *row) {
    for (NSString *field in @[@"remark", @"groupNickname", @"nickname", @"alias"]) {
        if ([row[field] isKindOfClass:NSString.class] && [row[field] length]) return row[field];
    }
    return row[@"userName"] ?: @"";
}

@implementation CQSessionPicker

- (instancetype)init {
    if ((self = [super init])) {
        _window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 460, 440)
                                              styleMask:NSWindowStyleMaskTitled
                                                backing:NSBackingStoreBuffered defer:NO];
        _window.releasedWhenClosed = NO;
        NSView *content = _window.contentView;
        _search = [[NSSearchField alloc] initWithFrame:NSMakeRect(18, 396, 424, 26)];
        _search.placeholderString = @"搜索名称或 ID";
        _search.target = self;
        _search.action = @selector(filter:);
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(18, 84, 424, 300)];
        scroll.hasVerticalScroller = YES;
        scroll.borderType = NSBezelBorder;
        _table = [[NSTableView alloc] initWithFrame:scroll.bounds];
        for (NSArray *item in @[@[@"notify", @"选择", @44], @[@"name", @"名称", @180], @[@"userName", @"ID", @180]]) {
            NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:item[0]];
            column.title = item[1];
            column.width = [item[2] doubleValue];
            if ([item[0] isEqual:@"notify"]) {
                NSButtonCell *cell = [[NSButtonCell alloc] init];
                cell.buttonType = NSButtonTypeSwitch;
                cell.title = @"";
                column.dataCell = cell;
            } else {
                column.editable = NO;
            }
            [_table addTableColumn:column];
        }
        _table.dataSource = self;
        _table.delegate = self;
        scroll.documentView = _table;
        NSTextField *hint = [NSTextField labelWithString:@"只列出最近会话和见过的联系人；没有的可以在外面手填 ID。"];
        hint.font = [NSFont systemFontOfSize:11];
        hint.textColor = NSColor.secondaryLabelColor;
        hint.frame = NSMakeRect(18, 58, 424, 18);
        NSButton *done = [NSButton buttonWithTitle:@"完成" target:self action:@selector(done:)];
        done.keyEquivalent = @"\r";
        done.frame = NSMakeRect(354, 14, 90, 32);
        NSButton *cancel = [NSButton buttonWithTitle:@"取消" target:self action:@selector(cancel:)];
        cancel.keyEquivalent = @"\033";
        cancel.frame = NSMakeRect(260, 14, 90, 32);
        for (NSView *view in @[_search, scroll, hint, done, cancel]) [content addSubview:view];
    }
    return self;
}

- (void)filter:(id)sender {
    (void)sender;
    NSString *query = self.search.stringValue.lowercaseString;
    self.visible = query.length == 0 ? self.rows : [self.rows filteredArrayUsingPredicate:
        [NSPredicate predicateWithBlock:^BOOL(NSDictionary *row, NSDictionary *bindings) {
            (void)bindings;
            return [Title(row).lowercaseString containsString:query] ||
                   [[row[@"userName"] lowercaseString] containsString:query];
        }]];
    [self.table reloadData];
}

- (NSInteger)numberOfRowsInTableView:(NSTableView *)tableView {
    (void)tableView;
    return self.visible.count;
}

- (id)tableView:(NSTableView *)tableView objectValueForTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    (void)tableView;
    NSDictionary *item = self.visible[row];
    return [column.identifier isEqualToString:@"name"] ? Title(item) : item[column.identifier];
}

- (void)tableView:(NSTableView *)tableView setObjectValue:(id)object
   forTableColumn:(NSTableColumn *)column row:(NSInteger)row {
    (void)tableView;
    if ([column.identifier isEqualToString:@"notify"]) self.visible[row][@"notify"] = @([object boolValue]);
}

- (void)close {
    [self.window.sheetParent endSheet:self.window];
}

- (void)cancel:(id)sender {
    (void)sender;
    [self close];
}

- (void)done:(id)sender {
    (void)sender;
    NSMutableArray *chosen = [self.extra mutableCopy];
    for (NSDictionary *row in self.rows) {
        if ([row[@"notify"] boolValue]) [chosen addObject:row[@"userName"]];
    }
    [self close];
    if (self.completion) self.completion(chosen);
}

@end

void CQSessionPickerPresent(NSWindow *parent, NSArray<NSString *> *selected,
                             void (^completion)(NSArray<NSString *> *)) {
    static CQSessionPicker *picker;
    if (!picker) picker = [[CQSessionPicker alloc] init];
    if (picker.window.sheetParent) return;
    picker.completion = completion;
    picker.rows = CQContactPickerBuildRows(CQOriginalIDRecentSessions(), CQContactNameRecords(), selected);
    // 手填的、列表不认识的 ID 原样保留，不能因为打开过选择器就丢掉。
    NSMutableArray *extra = [selected mutableCopy];
    for (NSDictionary *row in picker.rows) [extra removeObject:row[@"userName"]];
    picker.extra = extra;
    picker.search.stringValue = @"";
    [picker filter:nil];
    [parent beginSheet:picker.window completionHandler:nil];
}
