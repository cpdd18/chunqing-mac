#import "CQTemporaryFavorites.h"

#import "CQContactName.h"
#import "CQOriginalID.h"

#import <Cocoa/Cocoa.h>

#include <vector>

namespace {

constexpr size_t kMaxFavorites = 20;

struct Entry {
    CQTemporaryFavorite favorite;
    NSString *label;
};

std::vector<Entry> gEntries;
NSString *gOwner;

void Notice(NSString *message) {
    NSAlert *alert = [NSAlert new];
    alert.messageText = message;
    [alert runModal];
}

/// 当前账号。换了账号就先清空，避免用另一个账号转发。
NSString *CurrentOwner() {
    NSString *owner = CQOriginalIDSelfWXID();
    if (![owner isEqualToString:gOwner]) CQTemporaryFavoritesClear();
    if (!owner.length) Notice(@"无法确认当前微信账号，请先打开聊天再试。");
    return owner;
}

}  // namespace

NSString *CQTemporaryFavoriteTypeName(uint32_t type) {
    switch (type) {
        case 1: return @"文字";
        case 3: return @"图片";
        case 34: return @"语音";
        case 43: return @"视频";
        case 47: return @"表情";
        case 48: return @"位置";
        default: return nil;
    }
}

CQTemporaryFavoriteAddResult CQTemporaryFavoritesAdd(const CQTemporaryFavorite &favorite,
                                                       NSString *label) {
    for (const Entry &entry : gEntries) {
        if (entry.favorite.session == favorite.session &&
            entry.favorite.sourceID == favorite.sourceID) {
            return CQTemporaryFavoriteDuplicate;
        }
    }
    if (gEntries.size() >= kMaxFavorites) return CQTemporaryFavoriteFull;
    gEntries.push_back({favorite, [label copy]});
    return CQTemporaryFavoriteAdded;
}

size_t CQTemporaryFavoritesCount(void) {
    return gEntries.size();
}

BOOL CQTemporaryFavoritesCopy(size_t index, CQTemporaryFavorite *out) {
    if (!out || index >= gEntries.size()) return NO;
    NSString *owner = CQOriginalIDSelfWXID();
    if (!owner.length || ![owner isEqualToString:gOwner]) return NO;
    *out = gEntries[index].favorite;
    return out->message != nullptr;
}

void CQTemporaryFavoritesClear(void) {
    gEntries.clear();
    gOwner = nil;
}

void CQTemporaryFavoritesPromptSave(const CQTemporaryFavorite &source, BOOL (^isActive)(void)) {
    // 弹窗期间原菜单对象可能释放，先留一份引用。
    const CQTemporaryFavorite favorite = source;
    NSString *owner = CurrentOwner();
    NSString *kind = CQTemporaryFavoriteTypeName(favorite.type);
    if (!owner.length || !kind || !favorite.message) return;

    NSAlert *alert = [NSAlert new];
    alert.messageText = [NSString stringWithFormat:@"收藏%@到临时转发夹", kind];
    alert.informativeText = @"仅保留在本次运行的内存中，最多 20 条。关闭复读或退出后清空。";
    NSTextField *name = [NSTextField textFieldWithString:@""];
    name.frame = NSMakeRect(0, 0, 320, 26);
    name.placeholderString = @"备注（选填）";
    alert.accessoryView = name;
    [alert addButtonWithTitle:@"收藏"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] != NSAlertFirstButtonReturn || !isActive() ||
        ![owner isEqualToString:CQOriginalIDSelfWXID()]) return;

    NSString *label = [NSString stringWithFormat:@"[%@] %@ · %@", kind, name.stringValue,
                       @(favorite.session.c_str())];
    switch (CQTemporaryFavoritesAdd(favorite, label)) {
        case CQTemporaryFavoriteAdded: gOwner = [owner copy]; break;
        case CQTemporaryFavoriteDuplicate: Notice(@"这条消息已收藏。"); break;
        case CQTemporaryFavoriteFull: Notice(@"转发夹已满，请先移除一条消息。"); break;
    }
}

void CQTemporaryFavoritesPresent(BOOL (^isActive)(void),
                                  BOOL (^submit)(const CQTemporaryFavorite &, NSString *)) {
    NSString *owner = CurrentOwner();
    if (!owner.length) return;
    if (gEntries.empty()) {
        Notice(@"请先开启消息复读，右键原消息并选择「收藏到转发夹」。");
        return;
    }

    NSAlert *alert = [NSAlert new];
    alert.messageText = @"临时收藏转发";
    alert.informativeText = @"选择一条原消息和接收会话。列表仅包含近期识别到的好友和群。";
    NSPopUpButton *items = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 40, 380, 28) pullsDown:NO];
    NSPopUpButton *targets = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 0, 380, 28) pullsDown:NO];
    for (const Entry &entry : gEntries) {
        [items addItemWithTitle:[NSString stringWithFormat:@"%ld. %@",
                                 (long)items.numberOfItems + 1, entry.label]];
    }
    [targets addItemWithTitle:@"请选择收件人"];
    for (NSDictionary *row in CQOriginalIDRecentSessions()) {
        NSString *who = row[@"value"];
        if (!who.length || (![row[@"kind"] isEqual:@"用户"] && ![row[@"kind"] isEqual:@"群"])) continue;
        NSString *display = CQContactNamePreferred(who, nil);
        [targets addItemWithTitle:[NSString stringWithFormat:@"%@ · %@", display ?: @"", who]];
        targets.lastItem.representedObject = who;
    }
    NSView *view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 380, 72)];
    [view addSubview:items];
    [view addSubview:targets];
    alert.accessoryView = view;
    [alert addButtonWithTitle:@"下一步"];
    [alert addButtonWithTitle:@"取消"];
    [alert addButtonWithTitle:@"移除选中收藏"];
    const NSInteger result = [alert runModal];

    const size_t index = static_cast<size_t>(items.indexOfSelectedItem);
    if (index >= gEntries.size() || ![owner isEqualToString:CurrentOwner()]) return;
    if (result == NSAlertThirdButtonReturn) {
        gEntries.erase(gEntries.begin() + static_cast<ptrdiff_t>(index));
        return;
    }
    if (result != NSAlertFirstButtonReturn) return;
    NSString *who = targets.selectedItem.representedObject;
    if (!who.length) {
        Notice(@"未选择收件人，没有发送。");
        return;
    }

    const Entry entry = gEntries[index];
    NSAlert *confirm = [NSAlert new];
    confirm.messageText = @"确认转发原消息？";
    confirm.informativeText = [NSString stringWithFormat:@"%@\n收件人：%@",
                               entry.label, targets.titleOfSelectedItem];
    [confirm addButtonWithTitle:@"取消"];
    [confirm addButtonWithTitle:@"确认发送"];
    if ([confirm runModal] != NSAlertSecondButtonReturn) return;

    // 弹窗期间可能关掉了复读、换了账号或清空了列表。
    if (!isActive() || ![owner isEqualToString:CurrentOwner()] || index >= gEntries.size() ||
        gEntries[index].favorite.message != entry.favorite.message) return;
    if (!submit(entry.favorite, who)) {
        Notice(@"未能确认提交，请先检查聊天记录。不会自动重试或改发文件。");
    }
}
