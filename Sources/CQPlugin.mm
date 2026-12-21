#import <AppKit/AppKit.h>
#import <Foundation/Foundation.h>
#import <objc/message.h>
#import <objc/runtime.h>
#import <os/log.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>

#import "CQPatchProfiles.h"
#import "CQRecallTip.h"
#import "CQOriginalID.h"
#import "CQFloatingID.h"
#import "CQVoiceForward.h"
#import "CQFavoriteVoice.h"
#import "CQInterface.h"
#import "CQGroupRole.h"
#import "CQLinkOpen.h"
#import "CQAccountProfile.h"
#import "CQVoiceAutoText.h"
#import "CQAvatarRound.h"
#import "CQMessageRepeat.h"
#import "CQMessageDecrypt.h"
#import "CQCommentRepeat.h"
#import "CQMessageBlock.h"
#import "CQMessageCapture.h"
#import "CQAutoReply.h"
#import "CQRules.h"
#import "CQRuleWindow.h"
#import "CQAutoReceive.h"
#import "CQGroupLeaveMonitor.h"
#import "CQScreenCapture.h"
#import "CQAutoUpdate.h"
#import "CQSessionSelect.h"
#import "CQRecallNotify.h"
#import "CQMultiSelectLimit.h"
#import "CQForwardLimit.h"
#import "CQAutoMerge.h"
#import "CQIDSearch.h"
#import "CQMessageFold.h"
#import "CQContactName.h"
#import "CQContactPicker.h"
#import "CQConfigStore.h"
#import "CQMigration.h"
#import "CQPanel.h"
#import "CQOtherApps.h"

#include <cstring>
#include <cstdlib>
#include <pthread.h>
#include <unistd.h>

static NSString *const kCQDefaultsKeyAntiRevokeEnabled = @"ChunqingAntiRevokeEnabled";
static NSString *const kCQDefaultsKeyRecallTipEnabled = @"ChunqingRecallTipEnabled";
static NSString *const kCQDefaultsKeyRecallContentEnabled = @"ChunqingRecallContentEnabled";
static NSString *const kCQDefaultsKeyOriginalIDEnabled = @"ChunqingOriginalIDEnabled";
static NSString *const kCQDefaultsKeyFloatingIDEnabled = @"ChunqingFloatingIDEnabled";
static NSString *const kCQDefaultsKeyVoiceForwardEnabled = @"ChunqingVoiceForwardEnabled";
static NSString *const kCQDefaultsKeyFavoriteVoiceEnabled = @"ChunqingFavoriteVoiceEnabled";
static NSString *const kCQDefaultsKeyMessageRepeatEnabled = @"ChunqingMessageRepeatEnabled";
static NSString *const kCQDefaultsKeyMessageDecryptEnabled = @"ChunqingMessageDecryptEnabled";
static NSString *const kCQDefaultsKeyEmoticonSaveEnabled = @"ChunqingEmoticonSaveEnabled";
static NSString *const kCQDefaultsKeyMenuIconFillEnabled = @"ChunqingMenuIconFillEnabled";
static NSString *const kCQDefaultsKeyMultiSelectLimitEnabled = @"ChunqingMultiSelectLimitEnabled";
static NSString *const kCQDefaultsKeyForwardLimitEnabled = @"ChunqingForwardLimitEnabled";
static NSString *const kCQDefaultsKeyAutoMergeEnabled = @"ChunqingAutoMergeEnabled";
static NSString *const kCQDefaultsKeyIDSearchEnabled = @"ChunqingIDSearchEnabled";
static NSString *const kCQDefaultsKeyMessageNoFoldEnabled = @"ChunqingMessageNoFoldEnabled";
static NSString *const kCQDefaultsKeyCommentRepeatEnabled = @"ChunqingCommentRepeatEnabled";
static NSString *const kCQDefaultsKeyAvatarRoundEnabled = @"ChunqingAvatarRoundEnabled";
static NSString *const kCQDefaultsKeyGroupLeaveEnabled = @"ChunqingGroupLeaveEnabled";
static NSString *const kCQDefaultsKeyScreenCaptureBypassEnabled = @"ChunqingScreenCaptureBypassEnabled";
static NSString *const kCQDefaultsKeyAutoUpdateDisabled = @"ChunqingAutoUpdateDisabled";

/// 菜单里展示的插件版本号；随功能变更手动递增。
static NSString *const kCQPluginVersion = @"1.0";

/// Menu items with a tag >= this value are rebuilt every time the submenu
/// opens (original-ID rows and the option-key diagnostics entry).
static const NSInteger kCQDynamicItemTag = 2422600;

static os_log_t CQLog(void) {
    static os_log_t log;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        log = os_log_create("com.chunqing.mac", "plugin");
    });
    return log;
}

@class CQMenuController;
static CQMenuController *gMenuController = nil;
static void CQRefreshMenu(void);

static void CQMigrateReceiptPreferences(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    for (NSString *key in @[@"ChunqingAutoRedPacketPrivate", @"ChunqingAutoRedPacketGroup"]) {
        if ([defaults objectForKey:key]) [defaults removeObjectForKey:key];
    }
    for (NSString *key in @[kCQRedPacketPrivateKey, kCQRedPacketGroupKey,
                            kCQTransferPrivateAccountKey, kCQTransferGroupAccountKey]) {
        if ([defaults objectForKey:key] && [defaults dataForKey:key].length != 32) {
            [defaults removeObjectForKey:key];
        }
    }
    // 旧版共用的自动回复文本迁移到红包/转账两个独立键。
    NSString *legacyReplyKey = @"ChunqingAutoReceiveReplyText";
    NSString *legacyReply = [defaults stringForKey:legacyReplyKey];
    if (legacyReply.length) {
        if ([defaults objectForKey:kCQAutoReceivePacketReplyKey] == nil) {
            [defaults setObject:legacyReply forKey:kCQAutoReceivePacketReplyKey];
        }
        if ([defaults objectForKey:kCQAutoReceiveTransferReplyKey] == nil) {
            [defaults setObject:legacyReply forKey:kCQAutoReceiveTransferReplyKey];
        }
        [defaults removeObjectForKey:legacyReplyKey];
    }
    // 手动绑定账号已移除，清掉遗留值。
    if ([defaults objectForKey:@"ChunqingAutoReceiveManualAccount"]) {
        [defaults removeObjectForKey:@"ChunqingAutoReceiveManualAccount"];
    }
    if ([defaults objectForKey:kCQTransferAccountKey] == nil) return;
    NSData *legacy = [defaults dataForKey:kCQTransferAccountKey];
    if (legacy.length == 32) {
        if ([defaults objectForKey:kCQTransferPrivateAccountKey] == nil) {
            [defaults setObject:legacy forKey:kCQTransferPrivateAccountKey];
        }
        if ([defaults objectForKey:kCQTransferGroupAccountKey] == nil) {
            [defaults setObject:legacy forKey:kCQTransferGroupAccountKey];
        }
    }
    [defaults removeObjectForKey:kCQTransferAccountKey];
}

/// 消息捕获点观察者分发：捕获模块只留一个观察者槽位，原始 ID 记录、
/// 退群监控和撤回通知都在这里转发。必须同步返回，不能把对象留到别的线程。
static void CQMessageCaptureDispatch(const void *object) {
    CQOriginalIDObserveObject(object);
    CQGroupLeaveOnMessage(object);
    CQRecallNotifyObserveWrap(object);
    CQAutoReplyObserveObject(object);
}

static NSString *CQRecallNotifyTargetLabel(void) {
    NSString *target = CQRecallNotifyTargetSession();
    if (target.length == 0) return @"给自己";
    NSString *name = CQContactNameDisplay(target);
    if (name.length == 0) name = target;
    return ([target hasSuffix:@"@chatroom"] || [target hasSuffix:@"@im.chatroom"])
        ? [NSString stringWithFormat:@"群 · %@", name]
        : [NSString stringWithFormat:@"联系人 · %@", name];
}

@interface CQMenuController : NSObject <NSMenuDelegate>
@property(nonatomic, strong) CQPanelItem *toggleItem;
@property(nonatomic, strong) CQPanelItem *tipItem;
@property(nonatomic, strong) CQPanelItem *contentItem;
@property(nonatomic, strong) CQPanelItem *templateItem;
@property(nonatomic, strong) CQPanelItem *recallNotifyItem;
@property(nonatomic, strong) CQPanelItem *recallNotifySelfItem;
@property(nonatomic, strong) CQPanelItem *recallNotifyTargetItem;
@property(nonatomic, strong) NSMenu *recallNotifyTargetMenu;
@property(nonatomic, strong) CQPanelItem *recallNotifySessionItem;
@property(nonatomic, strong) CQPanelItem *recallNotifyForwardItem;
@property(nonatomic, strong) CQPanelItem *recallForwardTypesItem;
@property(nonatomic, strong) CQPanelItem *recallNotifyTemplateItem;
@property(nonatomic, strong) CQPanelItem *recallNotifyContactsItem;
@property(nonatomic, strong) CQPanelItem *recallNotifyContactsPickerItem;
@property(nonatomic, strong) CQPanelItem *voiceForwardItem;
@property(nonatomic, strong) CQPanelItem *favoriteVoiceItem;
@property(nonatomic, strong) CQPanelItem *accountProfileItem;
@property(nonatomic, copy) NSArray<CQPanelItem *> *interfaceItems;
@property(nonatomic, strong) CQPanelItem *autoReplyItem;
@property(nonatomic, strong) CQPanelItem *payAlertItem;
@property(nonatomic, strong) CQPanelItem *messageBlockSelfItem;
@property(nonatomic, strong) CQPanelItem *voiceAutoTextPrivateItem;
@property(nonatomic, strong) CQPanelItem *voiceAutoTextGroupItem;
@property(nonatomic, strong) CQPanelItem *voiceAutoTextIgnoreSelfItem;
@property(nonatomic, strong) CQPanelItem *messageRepeatItem;
@property(nonatomic, strong) CQPanelItem *emoticonSaveItem;
@property(nonatomic, strong) CQPanelItem *menuIconFillItem;
@property(nonatomic, strong) CQPanelItem *messageDecryptItem;
@property(nonatomic, strong) CQPanelItem *multiSelectLimitItem;
@property(nonatomic, strong) CQPanelItem *forwardLimitItem;
@property(nonatomic, strong) CQPanelItem *autoMergeItem;
@property(nonatomic, strong) CQPanelItem *idSearchItem;
@property(nonatomic, strong) CQPanelItem *messageFoldItem;
@property(nonatomic, strong) CQPanelItem *commentRepeatItem;
@property(nonatomic, strong) CQPanelItem *redPacketPrivateItem;
@property(nonatomic, strong) CQPanelItem *redPacketGroupItem;
@property(nonatomic, strong) CQPanelItem *transferPrivateItem;
@property(nonatomic, strong) CQPanelItem *transferGroupItem;
@property(nonatomic, strong) CQPanelItem *autoReceivePacketReplyItem;
@property(nonatomic, strong) CQPanelItem *autoReceiveTransferReplyItem;
@property(nonatomic, strong) CQPanelItem *messageBlockItem;
@property(nonatomic, strong) CQPanelItem *messageBlockPickerItem;
@property(nonatomic, strong) CQPanelItem *messageBlockCurrentItem;
@property(nonatomic, strong) NSMenu *messageBlockManageMenu;
@property(nonatomic, strong) CQPanelItem *messageBlockAllTypesItem;
@property(nonatomic, strong) NSArray<CQPanelItem *> *messageBlockTypeItems;
@property(nonatomic, strong) CQPanelItem *messageBlockShowTipItem;
@property(nonatomic, strong) CQPanelItem *avatarToggleItem;
@property(nonatomic, strong) CQPanelItem *groupLeaveItem;
@property(nonatomic, strong) CQPanelItem *groupLeaveTemplateItem;
@property(nonatomic, strong) CQPanelItem *groupLeaveNotifySessionItem;
@property(nonatomic, strong) CQPanelItem *groupLeaveNotifySelfItem;
@property(nonatomic, strong) CQPanelItem *screenCaptureItem;
@property(nonatomic, strong) CQPanelItem *autoUpdateItem;
@property(nonatomic, strong) NSArray<CQPanelItem *> *otherAppItems;
@property(nonatomic, strong) CQPanelItem *originalIDToggleItem;
@property(nonatomic, strong) CQPanelItem *petSizeItem;
@property(nonatomic, strong) NSSlider *petSizeSlider;
@property(nonatomic, strong) CQPanelItem *petHueItem;
@property(nonatomic, strong) NSSlider *petHueSlider;
@property(nonatomic, strong) NSBox *petHueSwatch;
@property(nonatomic, strong) CQPanel *panel;
@property(nonatomic, strong) CQPanelItem *statusItem;
@property(nonatomic, strong) CQPanelItem *autoReceiveDelayItem;
@property(nonatomic, strong) NSSlider *avatarSlider;
@property(nonatomic, strong) NSTextField *avatarValue;
@property(nonatomic, strong) NSMenuItem *versionItem;
@property(nonatomic, strong) NSMenuItem *topMenuItem;
/// 记录最近一次活跃的窗口：菜单打开时 NSApp.mainWindow 可能为空，
/// 而用户关心的恰恰是“刚才在看的那个窗口”（比如资料页）。
@property(nonatomic, weak) NSWindow *lastActiveWindow;
- (BOOL)attachMenuToMainMenu:(NSMenu *)mainMenu;
- (BOOL)moveTopItemToEndOfMainMenu:(NSMenu *)mainMenu;
- (void)ensureMenu;
- (BOOL)antiRevokeEnabled;
- (BOOL)applyConfiguredMode:(NSError **)error;
/// 圆角头像跟随偏好安装。失败不清偏好：启动时 wechat.dylib 可能还没映射。
- (BOOL)syncAvatarRound:(NSError **)error;
/// 语音转发跟随偏好安装菜单入口。关闭时卸掉。
/// wechat.dylib 还没映射时保留偏好，启动重试再装。
- (BOOL)syncVoiceForward:(NSError **)error;
- (BOOL)syncFavoriteVoice:(NSError **)error;
- (BOOL)syncInterface:(NSError **)error;
/// 私聊或群聊语音自动转文字开着就安装语音视图构造钩子。两个都关才卸掉。
/// 「忽略自己发的语音」只读偏好，不单独装钩子。
- (BOOL)syncVoiceAutoText:(NSError **)error;
/// 消息复读跟随偏好安装长按菜单 Hook。关闭时卸掉，菜单立即恢复原生。
- (BOOL)syncMessageRepeat:(NSError **)error;
- (BOOL)syncEmoticonSave:(NSError **)error;
- (BOOL)syncMenuIconFill:(NSError **)error;
- (BOOL)syncMessageDecrypt:(NSError **)error;
/// 多选突破跟随偏好改写条数上限和转发校验。关闭时恢复原来的 100 条。
- (BOOL)syncMultiSelectLimit:(NSError **)error;
/// 转发突破上限跟随偏好改写转发弹窗会话多选上限。关闭时恢复原来的 9 个聊天。
- (BOOL)syncForwardLimit:(NSError **)error;
/// 自动勾选合并跟随偏好把多图合并从 3 张改成 2 张，并默认勾选。关闭时写回原指令。
- (BOOL)syncAutoMerge:(NSError **)error;
- (BOOL)autoMergeEnabled;
- (void)setAutoMergeEnabled:(BOOL)enabled;
- (BOOL)currentProfileSupportsAutoMerge;
- (void)toggleAutoMerge:(NSMenuItem *)sender;
- (BOOL)syncIDSearch:(NSError **)error;
/// 禁用消息折叠跟随偏好改掉长消息截断。关闭时恢复「…更多」。
- (BOOL)syncMessageFold:(NSError **)error;
/// 朋友圈评论复读跟随偏好安装评论菜单 Hook。关闭时卸掉。
- (BOOL)syncCommentRepeat:(NSError **)error;
/// 消息屏蔽跟随偏好安装新消息过滤 Hook。关闭时恢复微信原生行为。
- (BOOL)syncMessageBlock:(NSError **)error;
- (BOOL)currentProfileSupportsMessageBlock;
- (BOOL)currentProfileSupportsOriginalID;
@end

static BOOL CQMenuItemChecked(NSMenuItem *item) {
    return item.state == NSControlStateValueOn;
}

@implementation CQMenuController

- (BOOL)antiRevokeEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyAntiRevokeEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)recallTipEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyRecallTipEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)recallContentEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyRecallContentEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)originalIDEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyOriginalIDEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)favoriteVoiceEnabled {
    return [[NSUserDefaults standardUserDefaults] boolForKey:kCQDefaultsKeyFavoriteVoiceEnabled];
}

- (BOOL)voiceForwardEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyVoiceForwardEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)voiceAutoTextEnabledForKey:(NSString *)key {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:key];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)voiceAutoTextPrivateEnabled {
    return [self voiceAutoTextEnabledForKey:kCQVoiceAutoTextPrivateEnabledKey];
}

- (BOOL)voiceAutoTextGroupEnabled {
    return [self voiceAutoTextEnabledForKey:kCQVoiceAutoTextGroupEnabledKey];
}

- (BOOL)voiceAutoTextIgnoreSelfEnabled {
    return [self voiceAutoTextEnabledForKey:kCQVoiceAutoTextIgnoreSelfEnabledKey];
}

- (BOOL)messageRepeatEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyMessageRepeatEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)emoticonSaveEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyEmoticonSaveEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)menuIconFillEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyMenuIconFillEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)messageDecryptEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyMessageDecryptEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)multiSelectLimitEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyMultiSelectLimitEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)forwardLimitEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyForwardLimitEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)autoMergeEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyAutoMergeEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)idSearchEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyIDSearchEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)messageNoFoldEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyMessageNoFoldEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)commentRepeatEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyCommentRepeatEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)messageBlockEnabled {
    return CQMessageBlockEnabled();
}

- (BOOL)avatarRoundEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyAvatarRoundEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)groupLeaveEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyGroupLeaveEnabled];
    return stored ? [stored boolValue] : NO;
}

- (BOOL)screenCaptureBypassEnabled {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kCQDefaultsKeyScreenCaptureBypassEnabled];
    return stored ? [stored boolValue] : YES;
}

- (BOOL)autoUpdateDisabled {
    id stored = [[NSUserDefaults standardUserDefaults]
        objectForKey:kCQDefaultsKeyAutoUpdateDisabled];
    return stored ? [stored boolValue] : YES;
}

- (void)setAntiRevokeEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyAntiRevokeEnabled];
}

- (void)setRecallTipEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyRecallTipEnabled];
}

- (void)setRecallContentEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyRecallContentEnabled];
}

- (void)setOriginalIDEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyOriginalIDEnabled];
}

- (BOOL)floatingIDEnabled {
    id stored = [[NSUserDefaults standardUserDefaults] objectForKey:kCQDefaultsKeyFloatingIDEnabled];
    return stored ? [stored boolValue] : YES;
}

- (void)setFloatingIDEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyFloatingIDEnabled];
}

- (void)setFavoriteVoiceEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyFavoriteVoiceEnabled];
}

- (void)setVoiceForwardEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyVoiceForwardEnabled];
}

- (void)setMessageRepeatEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyMessageRepeatEnabled];
}

- (void)setEmoticonSaveEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyEmoticonSaveEnabled];
}

- (void)setMenuIconFillEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyMenuIconFillEnabled];
}

- (void)setMessageDecryptEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyMessageDecryptEnabled];
}

- (void)setMultiSelectLimitEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyMultiSelectLimitEnabled];
}

- (void)setForwardLimitEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyForwardLimitEnabled];
}

- (void)setAutoMergeEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyAutoMergeEnabled];
}

- (void)setIDSearchEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyIDSearchEnabled];
}

- (void)setMessageNoFoldEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyMessageNoFoldEnabled];
}

- (void)setCommentRepeatEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyCommentRepeatEnabled];
}

- (void)setMessageBlockEnabled:(BOOL)enabled {
    CQMessageBlockSetEnabled(enabled);
}

- (void)setAvatarRoundEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyAvatarRoundEnabled];
}

- (void)setGroupLeaveEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:kCQDefaultsKeyGroupLeaveEnabled];
}

- (void)setScreenCaptureBypassEnabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled
                                           forKey:kCQDefaultsKeyScreenCaptureBypassEnabled];
}

- (void)setAutoUpdateDisabled:(BOOL)enabled {
    [[NSUserDefaults standardUserDefaults] setBool:enabled
                                           forKey:kCQDefaultsKeyAutoUpdateDisabled];
}

- (BOOL)currentProfileSupportsRecallTip {
    NSError *error = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&error);
    return profile && profile->revokeParserAddress != 0 &&
           profile->revokeNewMsgIdOffset != 0 && profile->revokeReplaceMsgOffset != 0;
}

- (BOOL)currentProfileSupportsFavoriteVoice {
    return CQFavoriteVoiceSupportsProfile(CQCurrentProcessProfile(nil));
}

- (BOOL)currentProfileSupportsVoiceForward {
    NSError *error = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&error);
    return CQVoiceForwardSupportsProfile(profile);
}

- (BOOL)currentProfileSupportsVoiceAutoText {
    NSError *error = nil;
    return CQVoiceAutoTextSupportsProfile(CQCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsMessageRepeat {
    NSError *error = nil;
    return CQMessageRepeatSupportsProfile(CQCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsMultiSelectLimit {
    NSError *error = nil;
    return CQMultiSelectLimitSupportsProfile(CQCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsForwardLimit {
    NSError *error = nil;
    return CQForwardLimitSupportsProfile(CQCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsAutoMerge {
    NSError *error = nil;
    return CQAutoMergeSupportsProfile(CQCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsIDSearch {
    NSError *error = nil;
    return CQIDSearchSupportsProfile(CQCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsMessageFold {
    NSError *error = nil;
    return CQMessageFoldSupportsProfile(CQCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsCommentRepeat {
    NSError *error = nil;
    return CQCommentRepeatSupportsProfile(CQCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsMessageBlock {
    NSError *error = nil;
    return CQMessageBlockSupportsProfile(CQCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsGroupLeave {
    NSError *error = nil;
    return CQGroupLeaveMonitorSupportsProfile(CQCurrentProcessProfile(&error));
}

- (BOOL)currentProfileSupportsOriginalID {
    NSError *error = nil;
    return CQMessageCaptureSupportsProfile(CQCurrentProcessProfile(&error));
}

/// 消息收口 Hook 的统一装/卸：撤回原文捕获、原始 ID 记录与退群监控共用
/// 同一个 messageFinalizer Hook（CQMessageCapture 独占安装，各消费方经
/// 观察者分发器取数据），任一开启就需要它，全部关闭才卸载。
- (BOOL)syncMessageCapture:(NSError **)error {
    CQMigrateReceiptPreferences();
    BOOL groupLeaveRequested = [self groupLeaveEnabled];
    BOOL groupLeaveActive = NO;
    NSError *profileError = nil;
    NSError *leaveError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);

    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSData *privatePacketAccount = [defaults dataForKey:kCQRedPacketPrivateKey];
    NSData *groupPacketAccount = [defaults dataForKey:kCQRedPacketGroupKey];
    NSData *privateTransferAccount = [defaults dataForKey:kCQTransferPrivateAccountKey];
    NSData *groupTransferAccount = [defaults dataForKey:kCQTransferGroupAccountKey];
    BOOL transferRequested = (privateTransferAccount.length || groupTransferAccount.length) &&
                             CQTransferReceiveSupportsProfile(profile);
    BOOL receiveRequested = (privatePacketAccount.length || groupPacketAccount.length || transferRequested) &&
                            CQAutoReceiveSupportsProfile(profile);
    if (!receiveRequested) {
        NSString *state = [NSString stringWithFormat:
            @"sync off profile=%p build=%s supports=%d transferSupports=%d pktPriv=%lu pktGroup=%lu trPriv=%lu trGroup=%lu installed=%d",
            profile, profile && profile->buildVersion ? profile->buildVersion : "(nil)",
            CQAutoReceiveSupportsProfile(profile) ? 1 : 0,
            CQTransferReceiveSupportsProfile(profile) ? 1 : 0,
            (unsigned long)privatePacketAccount.length, (unsigned long)groupPacketAccount.length,
            (unsigned long)privateTransferAccount.length, (unsigned long)groupTransferAccount.length,
            CQMessageCaptureIsInstalled() ? 1 : 0];
        // 每次刷新菜单都会走到这里，状态没变就不再写日志。
        static NSString *lastState;
        if (![state isEqualToString:lastState]) {
            lastState = state;
            CQAutoReceiveDebugLog(state);
        }
        CQAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
    }

    if (groupLeaveRequested) {
        if (CQGroupLeaveMonitorInstall(profile, &leaveError)) {
            groupLeaveActive = YES;
        } else {
            os_log_error(CQLog(), "group-leave monitor install failed: %{public}@",
                         leaveError.localizedDescription ?: @"unknown");
        }
    } else {
        CQGroupLeaveMonitorUninstall(nil);
    }
    CQRecallNotifySetLeaveMonitorActive(groupLeaveActive);

    // 正文跟「撤回提示」开关走，不等提示钩子装上。启动后最先流过终结器的
    // 消息若只记到空正文，撤回时「撤回内容」这一行就会缺。
    BOOL tipNeedsCapture = [self antiRevokeEnabled] && [self recallTipEnabled] &&
                           profile && profile->revokeParserAddress != 0;
    // 有防撤回补丁点时，原始 ID 仍跟着防撤回开关。这一版没登记补丁点时，
    // 原始 ID 和当前会话置顶只看自己的开关，避免关掉无效的防撤回把它们一起卸掉。
    BOOL antiRevokeSite = profile && profile->patchAddress != 0;
    BOOL originalIDNeedsCapture = [self originalIDEnabled] &&
        (antiRevokeSite ? [self antiRevokeEnabled] : YES) &&
        profile && CQMessageCaptureSupportsProfile(profile);
    // 通知借用同一条收口拍文字外壳和原消息快照。正文捕获仍只跟撤回提示走。
    BOOL notifyWanted = ((([self antiRevokeEnabled] && CQRecallNotifyWantsCapture()) ||
                          CQRecallNotifyLeaveWantsCapture()) &&
                         CQRecallNotifySupportsProfile(profile));
    BOOL autoReplyWanted = CQAutoReplyEnabled() && CQAutoReplySupportsProfile(profile);
    CQAutoReplyConfigure(autoReplyWanted ? profile : nullptr);
    BOOL payAlertWanted = [defaults boolForKey:kCQPayAlertKey] && CQAutoReceiveSupportsProfile(profile);
    BOOL notifyNeedsCapture = NO;
    if (notifyWanted) {
        NSError *notifyError = nil;
        if (!CQRecallNotifyPrepare(&notifyError)) {
            os_log_error(CQLog(), "recall notify prepare failed: %{public}@",
                         notifyError.localizedDescription ?: @"unknown");
        }
        notifyNeedsCapture = CQRecallNotifyIsReady();
    } else {
        CQRecallNotifyReleaseHeldMessages();
    }
    CQMessageCaptureSetContentCaptureEnabled(tipNeedsCapture);
    BOOL captureNeeded = groupLeaveActive || tipNeedsCapture || originalIDNeedsCapture ||
                         notifyNeedsCapture || autoReplyWanted || payAlertWanted;
    BOOL captureReady = YES;
    if (!captureNeeded && !receiveRequested) {
        NSError *uninstallError = nil;
        if (!CQMessageCaptureUninstall(&uninstallError)) {
            if (error) *error = uninstallError;
            captureReady = NO;
        }
    } else if (!CQMessageCaptureIsInstalled()) {
        if (!profile) {
            if (error) *error = profileError;
            captureReady = NO;
        } else {
            NSError *installError = nil;
            captureReady = CQMessageCaptureInstall(profile, &installError);
            if (!captureReady) {
                CQAutoReceiveDebugLog([NSString stringWithFormat:
                    @"capture install failed: %@", installError.localizedDescription ?: @"(null)"]);
            }
            if (error && !captureReady && installError) *error = installError;
        }
    }
    CQMessageCaptureSetPreCaptureActive(captureNeeded && captureReady);

    // 当前窗口置顶：270135 的 OnSelectedSession。原始 ID 和消息屏蔽都需要
    // 知道当前会话；消息屏蔽关闭后才允许随原始 ID 一起卸掉。
    // wechat.dylib 还没映射时跟收口 Hook 一样失败，启动重试会再装。
    BOOL sessionSelectNeeded = originalIDNeedsCapture || [self messageBlockEnabled];
    if (!sessionSelectNeeded) {
        NSError *sessionError = nil;
        if (!CQSessionSelectUninstall(&sessionError)) {
            if (error && !*error) *error = sessionError;
            captureReady = NO;
        }
    } else if (profile && !CQSessionSelectIsInstalled()) {
        NSError *sessionError = nil;
        if (!CQSessionSelectInstall(profile, &sessionError)) {
            NSString *message = sessionError.localizedDescription ?: @"";
            if ([message containsString:@"尚未加载"]) {
                if (error && !*error) *error = sessionError;
                captureReady = NO;
            } else {
                os_log_error(CQLog(), "session select hook skipped: %{public}@", message);
            }
        } else {
            os_log_info(CQLog(), "session select hook installed");
        }
    }

    if (receiveRequested) {
        BOOL ready = CQMessageCaptureIsInstalled();
        NSError *configureError = nil;
        if (!ready ||
            !CQAutoReceiveConfigure(profile, privatePacketAccount, groupPacketAccount,
                                     transferRequested ? privateTransferAccount : nil,
                                     transferRequested ? groupTransferAccount : nil,
                                     &configureError)) {
            CQAutoReceiveDebugLog([NSString stringWithFormat:
                @"sync configure failed ready=%d error=%@", ready ? 1 : 0,
                configureError.localizedDescription ?: @"(null)"]);
            CQAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
            if (error && configureError) *error = configureError;
            return NO;
        }
    }

    NSError *payAlertError = nil;
    if (!CQPayAlertConfigure(profile, payAlertWanted && captureReady && CQMessageCaptureIsInstalled(),
                             &payAlertError) && payAlertWanted) {
        if (error && !*error) *error = payAlertError;
        captureReady = NO;
    }

    // 开关打开但监控没装上时必须失败，否则菜单勾着、记录永远是空的。
    if (groupLeaveRequested && !groupLeaveActive) {
        if (error && !*error) *error = leaveError;
        return NO;
    }
    return captureReady;
}

/// 头像圆角开着，且当前构建登记了形状绘制点时安装钩子。
/// 关着只刷新透传缓存，已装上的钩子留着（绘制前看到开关关闭就原样返回）。
/// 启动调用方忽略返回值：wechat.dylib 还没映射时保持偏好，稍后重试。
- (BOOL)syncAvatarRound:(NSError **)error {
    CQAvatarRoundRefreshPrefs();
    if (![self avatarRoundEnabled] || CQAvatarRoundIsInstalled()) return YES;
    NSError *installError = nil;
    if (CQAvatarRoundInstall(&installError)) return YES;
    NSString *message = installError.localizedDescription ?: @"";
    if ([message containsString:@"尚未加载"]) {
        os_log_debug(CQLog(), "avatar round waiting for wechat.dylib");
    } else {
        os_log_error(CQLog(), "avatar round install failed: %{public}@", message);
    }
    if (error) *error = installError;
    return NO;
}

/// 收藏语音转发开着就安装，关掉就卸掉。wechat.dylib 没映射时保留偏好。
- (BOOL)syncFavoriteVoice:(NSError **)error {
    if (![self favoriteVoiceEnabled]) return CQFavoriteVoiceUninstall(error);
    if (CQFavoriteVoiceIsInstalled()) return YES;
    const CQPatchProfile *profile = CQCurrentProcessProfile(error);
    return profile && CQFavoriteVoiceInstall(profile, error);
}

- (BOOL)syncInterface:(NSError **)error {
    return CQInterfaceSync(CQCurrentProcessProfile(nil), error);
}

/// 语音转发开着就安装菜单入口钩子，关掉就卸掉。
/// 启动时 wechat.dylib 可能还没映射，这种失败保留偏好。
- (BOOL)syncVoiceForward:(NSError **)error {
    // 消息复读也要经过微信的原生消息菜单。语音消息的原生菜单入口由同一个
    // 门控打开：复读已安装时即使“语音转发”独立开关关闭，也必须保留这项
    // 门控，否则语音消息不会出现长按菜单。
    BOOL repeatNeedsVoiceMenu = [self messageRepeatEnabled] &&
                                CQMessageRepeatIsInstalled();
    if (![self voiceForwardEnabled] && !repeatNeedsVoiceMenu) {
        return CQVoiceForwardUninstall(error);
    }
    if (CQVoiceForwardIsInstalled()) return YES;
    NSError *profileError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return CQVoiceForwardInstall(profile, error);
}

/// 私聊或群聊任一打开就安装。两个都关才卸掉。
/// 忽略自己发的语音由钩子每次读偏好，这里不处理。
/// 构建没登记时安装会失败；启动重试留下偏好，菜单仍可关掉。
- (BOOL)syncVoiceAutoText:(NSError **)error {
    BOOL wanted = [self voiceAutoTextPrivateEnabled] || [self voiceAutoTextGroupEnabled];
    if (!wanted) return CQVoiceAutoTextUninstall(error);
    if (CQVoiceAutoTextIsInstalled()) return YES;
    NSError *profileError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return CQVoiceAutoTextInstall(profile, error);
}

/// 消息复读打开时安装长按菜单 Hook；关闭时恢复原生菜单。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
- (BOOL)syncMessageRepeat:(NSError **)error {
    if (![self messageRepeatEnabled]) {
        if (!CQMessageRepeatUninstall(error)) return NO;
        return [self syncVoiceForward:error];
    }

    if (!CQMessageRepeatIsInstalled()) {
        NSError *profileError = nil;
        const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!CQMessageRepeatInstall(profile, error)) return NO;
    }
    // 语音消息的菜单可见性由 CQVoiceForward 的门控负责。复读开启时也要求
    // 这个门控存在，但不改变“启用语音转发”的独立偏好。
    return [self syncVoiceForward:error];
}

/// 表情保存打开时复用消息右键菜单 Hook，在表情消息右键菜单中追加「保存本地」。
- (BOOL)syncEmoticonSave:(NSError **)error {
    if (![self emoticonSaveEnabled]) {
        return CQMessageRepeatUninstallEmoticonSave(error);
    }

    if (!CQMessageRepeatIsEmoticonSaveInstalled()) {
        NSError *profileError = nil;
        const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!CQMessageRepeatInstallEmoticonSave(profile, error)) return NO;
    }
    return YES;
}

/// 补全菜单图标打开时复用消息右键菜单 Hook，为缺失图标的原生条目补齐微信内置图标。
- (BOOL)syncMenuIconFill:(NSError **)error {
    if (![self menuIconFillEnabled]) {
        return CQMessageRepeatUninstallMenuIconFill(error);
    }

    if (!CQMessageRepeatIsMenuIconFillInstalled()) {
        NSError *profileError = nil;
        const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!CQMessageRepeatInstallMenuIconFill(profile, error)) return NO;
    }
    return YES;
}

/// 消息解密打开时复用消息右键菜单 Hook，追加「解密」入口；关闭时卸载（若复读也未开）。
- (BOOL)syncMessageDecrypt:(NSError **)error {
    if (![self messageDecryptEnabled]) {
        return CQMessageRepeatUninstallDecrypt(error);
    }

    if (!CQMessageRepeatIsDecryptInstalled()) {
        NSError *profileError = nil;
        const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!CQMessageRepeatInstallDecrypt(profile, error)) return NO;
    }
    return YES;
}

/// 多选突破打开时改内存里的上限和转发校验；关闭时写回原指令。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
/// 已经打开的多选面板仍拿着旧的 100，要退出重进才按新上限计。
- (BOOL)syncMultiSelectLimit:(NSError **)error {
    if (![self multiSelectLimitEnabled]) {
        return CQMultiSelectLimitUninstall(error);
    }
    if (CQMultiSelectLimitIsInstalled()) return YES;
    NSError *profileError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return CQMultiSelectLimitInstall(profile, error);
}

/// 转发突破上限打开时把转发弹窗的会话多选上限从 9 改成 0（不设上限）；关闭时写回原指令。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
/// 已经打开的转发窗口仍拿着旧的 9，关闭重开后生效。
- (BOOL)syncForwardLimit:(NSError **)error {
    if (![self forwardLimitEnabled]) {
        return CQForwardLimitUninstall(error);
    }
    if (CQForwardLimitIsInstalled()) return YES;
    NSError *profileError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return CQForwardLimitInstall(profile, error);
}

/// 自动勾选合并打开时，2 张及以上图片或视频显示「发送后合并展示照片」并默认勾选，
/// 发送路径同样在 2 张及以上时合并分组。关闭时写回原来的 3 张阈值和默认不勾选。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
- (BOOL)syncAutoMerge:(NSError **)error {
    if (![self autoMergeEnabled]) {
        return CQAutoMergeUninstall(error);
    }
    if (CQAutoMergeIsInstalled()) return YES;
    NSError *profileError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return CQAutoMergeInstall(profile, error);
}

/// 原始 ID 搜索打开时，搜索框直接输入好友 wxid 或群 ID（至少 4 个 ASCII 字符）也能搜出结果。
/// 原微信号/备注/昵称 FTS 搜索完全保留，命中结果按匹配度追加到末尾。默认关闭。
- (BOOL)syncIDSearch:(NSError **)error {
    if (![self idSearchEnabled]) {
        return CQIDSearchUninstall(error);
    }
    if (CQIDSearchIsInstalled()) return YES;
    NSError *profileError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return CQIDSearchInstall(profile, error);
}

/// 禁用消息折叠打开时，长消息不再截成前几个字加「…更多」；关闭时写回原跳转。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
/// 已经打开的会话仍是旧排版，重新进入后才显示全文。
- (BOOL)syncMessageFold:(NSError **)error {
    if (![self messageNoFoldEnabled]) {
        return CQMessageFoldUninstall(error);
    }
    if (CQMessageFoldIsInstalled()) return YES;
    NSError *profileError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return CQMessageFoldInstall(profile, error);
}

/// 朋友圈评论复读打开时安装评论菜单 Hook；关闭时恢复原生菜单。
/// 启动早期 wechat.dylib 还没映射时保留偏好，由启动重试补装。
- (BOOL)syncCommentRepeat:(NSError **)error {
    if (![self commentRepeatEnabled]) {
        return CQCommentRepeatUninstall(error);
    }
    if (CQCommentRepeatIsInstalled()) return YES;
    NSError *profileError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
    if (!profile) {
        if (error) *error = profileError;
        return NO;
    }
    return CQCommentRepeatInstall(profile, error);
}

/// 消息屏蔽打开时安装新消息过滤 Hook；关闭时恢复微信原生行为。
/// 同时让会话切换钩子可用，菜单才能知道“当前会话”是哪一个。
- (BOOL)syncMessageBlock:(NSError **)error {
    if (![self messageBlockEnabled]) {
        if (!CQMessageBlockUninstall(error)) return NO;
        return [self syncMessageCapture:error];
    }

    if (!CQMessageBlockIsInstalled()) {
        NSError *profileError = nil;
        const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
        if (!profile) {
            if (error) *error = profileError;
            return NO;
        }
        if (!CQMessageBlockInstall(profile, error)) return NO;
    }
    return [self syncMessageCapture:error];
}

- (CQPatchState)currentState {
    if (CQRecallTipIsInstalled()) return CQPatchStateApplied;
    NSError *error = nil;
    return CQCurrentProcessPatchState(&error);
}

- (BOOL)applyConfiguredMode:(NSError **)error {
    if (![self antiRevokeEnabled]) {
        if (!CQRecallTipUninstall(error)) return NO;
        // 退群监控独立于防撤回开关：收口 Hook 是否保留交给 sync 统一裁决。
        if (![self syncMessageCapture:error]) return NO;
        return CQRestoreAntiRevokePatch(error);
    }

    NSError *operationError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&operationError);
    if (!profile) {
        if (error) *error = operationError;
        return NO;
    }

    if ([self recallTipEnabled] && profile->revokeParserAddress != 0) {
        // Tip mode must run the real parser, so first remove the silent guard patch.
        if (!CQRestoreAntiRevokePatch(&operationError)) {
            if (error) *error = operationError;
            return NO;
        }
        if (CQRecallTipInstall(profile, &operationError)) {
            // 收口 Hook 服务撤回原文捕获与退群监控，统一由 sync 装/卸；
            // 只是增强：失败不影响防撤回。
            [self syncMessageCapture:nil];
            return YES;
        }

        NSError *tipError = operationError;
        os_log_error(CQLog(), "recall tip install failed: %{public}@",
                     tipError.localizedDescription ?: @"unknown");
        CQRecallTipUninstall(nil);
        if (!CQApplyAntiRevokePatch(&operationError)) {
            if (error) *error = operationError ?: tipError;
            return NO;
        }
        if (error) *error = tipError;
        return NO;
    }

    if (!CQRecallTipUninstall(&operationError)) {
        if (error) *error = operationError;
        return NO;
    }
    BOOL ok = CQApplyAntiRevokePatch(error);
    // 收口 Hook（撤回原文捕获/原始 ID 记录/退群监控共用）由 sync 统一装/卸。
    [self syncMessageCapture:nil];
    return ok;
}

- (void)ensureMenu {
    NSMenu *mainMenu = [NSApp mainMenu];
    if (!mainMenu) return;
    [self attachMenuToMainMenu:mainMenu];
    [self refreshState];
}

- (BOOL)moveTopItemToEndOfMainMenu:(NSMenu *)mainMenu {
    NSMenuItem *topItem = self.topMenuItem;
    if (!mainMenu || !topItem || topItem.menu != mainMenu) return NO;
    NSArray<NSMenuItem *> *items = mainMenu.itemArray;
    if (items.count == 0 || items.lastObject == topItem) return NO;
    [mainMenu removeItem:topItem];
    [mainMenu addItem:topItem];
    NSMutableArray<NSString *> *titles = [NSMutableArray array];
    for (NSMenuItem *item in mainMenu.itemArray) {
        [titles addObject:item.title ?: @""];
    }
    os_log_info(CQLog(), "Chunqing menu moved to end (order=%{public}@)",
                [titles componentsJoinedByString:@","]);
    return YES;
}

- (BOOL)attachMenuToMainMenu:(NSMenu *)mainMenu {
    if (!mainMenu) return NO;

    for (NSMenuItem *item in mainMenu.itemArray) {
        if (item == self.topMenuItem) {
            return [self moveTopItemToEndOfMainMenu:mainMenu];
        }
        if ([item.title isEqualToString:@"纯情助手"]) {
            return NO;
        }
    }

    if (self.topMenuItem) {
        if (self.topMenuItem.menu && self.topMenuItem.menu != mainMenu) {
            [self.topMenuItem.menu removeItem:self.topMenuItem];
        }
        [mainMenu addItem:self.topMenuItem];
        return YES;
    }

    self.topMenuItem = [self buildTopItem];
    [mainMenu addItem:self.topMenuItem];

    os_log_info(CQLog(), "Chunqing menu installed (items=%lu)", (unsigned long)mainMenu.numberOfItems);

    static dispatch_once_t windowTrackingOnce;
    dispatch_once(&windowTrackingOnce, ^{
        NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
        NSOperationQueue *queue = [NSOperationQueue mainQueue];
        [center addObserverForName:NSWindowDidBecomeMainNotification
                            object:nil
                             queue:queue
                        usingBlock:^(NSNotification *note) {
            if (note.object) gMenuController.lastActiveWindow = note.object;
                        }];
        [center addObserverForName:NSWindowDidBecomeKeyNotification
                            object:nil
                             queue:queue
                        usingBlock:^(NSNotification *note) {
            if (note.object) gMenuController.lastActiveWindow = note.object;
                        }];
    });

    [self refreshState];
    return YES;
}

#pragma mark - 功能清单

- (CQPanelItem *)item:(NSString *)title detail:(NSString *)detail action:(SEL)action {
    CQPanelItem *item = [[CQPanelItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    item.detail = detail;
    return item;
}

- (CQPanelItem *)button:(NSString *)title label:(NSString *)label detail:(NSString *)detail action:(SEL)action {
    CQPanelItem *item = [self item:title detail:detail action:action];
    item.buttonTitle = label;
    return item;
}

- (CQPanelItem *)choice:(NSString *)title detail:(NSString *)detail menu:(NSMenu *)menu {
    CQPanelItem *item = [self item:title detail:detail action:nil];
    menu.delegate = self;
    menu.autoenablesItems = NO;
    item.submenu = menu;
    return item;
}

/// 打开子菜单时临时生成的勾选行。
- (NSMenuItem *)checkItemWithTitle:(NSString *)title action:(SEL)action menu:(NSMenu *)menu {
    NSMenuItem *item = [menu addItemWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    return item;
}

- (NSStackView *)sliderRow:(NSSlider *)slider trailing:(NSView *)trailing {
    slider.controlSize = NSControlSizeSmall;
    [slider.widthAnchor constraintEqualToConstant:160].active = YES;
    [trailing.widthAnchor constraintEqualToConstant:34].active = YES;
    NSStackView *row = [NSStackView stackViewWithViews:@[slider, trailing]];
    row.spacing = 8;
    return row;
}

- (NSTextField *)sliderValue {
    NSTextField *value = [NSTextField labelWithString:@""];
    value.alignment = NSTextAlignmentRight;
    value.font = [NSFont monospacedDigitSystemFontOfSize:12 weight:NSFontWeightRegular];
    value.textColor = NSColor.secondaryLabelColor;
    return value;
}

- (NSArray<CQPanelPage *> *)buildPages {
    // 防撤回
    self.toggleItem = [self item:@"消息防撤回" detail:@"对方撤回后，消息仍留在聊天里" action:@selector(toggleAntiRevoke:)];
    self.tipItem = [self item:@"显示撤回提示" detail:@"在聊天里用灰字写明谁撤回了消息" action:@selector(toggleRecallTip:)];
    self.contentItem = [self item:@"显示撤回内容" detail:@"提示里带上被撤回的原文" action:@selector(toggleRecallContent:)];
    self.templateItem = [self button:@"提示格式" label:@"编辑…" detail:nil action:@selector(editRecallTemplate:)];
    self.recallNotifyItem = [self item:@"撤回时通知我" detail:@"总开关，去向在下面选择" action:@selector(toggleRecallNotify:)];
    self.recallNotifySelfItem = [self item:@"发给接收会话" detail:nil action:@selector(toggleRecallNotifySelf:)];
    self.recallNotifyTargetMenu = [[NSMenu alloc] initWithTitle:@"接收会话"];
    self.recallNotifyTargetItem = [self choice:@"接收会话" detail:nil menu:self.recallNotifyTargetMenu];
    self.recallNotifySessionItem = [self item:@"发到当前会话" detail:@"对方也能看到这条通知"
                                       action:@selector(toggleRecallNotifySession:)];
    self.recallNotifyForwardItem = [self item:@"转发原消息给自己" detail:nil action:@selector(toggleRecallNotifyForward:)];
    self.recallForwardTypesItem = [self button:@"原样转发的类型" label:@"选择…"
                                        detail:@"勾选的类型撤回后原样转发，其余发文字通知（实验）"
                                        action:@selector(chooseRecallForwardTypes:)];
    self.recallNotifyContactsItem = [self item:@"通知指定联系人" detail:nil action:@selector(toggleNotifyContacts:)];
    self.recallNotifyContactsPickerItem = [self button:@"通知联系人名单" label:@"选择…" detail:nil
                                                action:@selector(presentNotifyContacts:)];
    self.recallNotifyTemplateItem = [self button:@"通知格式" label:@"编辑…" detail:nil
                                          action:@selector(editRecallNotifyTemplate:)];
    CQPanelItem *recallRules = [self button:@"适用范围" label:@"设置…" detail:@"选择哪些会话显示提示、发送通知"
                                     action:@selector(openRecallRules:)];

    // 语音与转发
    self.voiceForwardItem = [self item:@"语音转发" detail:@"右键语音消息，多一项「转发」" action:@selector(toggleVoiceForward:)];
    self.favoriteVoiceItem = [self item:@"收藏语音转发" detail:@"收藏里的语音也能发给别人，对方收到的是语音条"
                                 action:@selector(toggleFavoriteVoice:)];
    self.voiceAutoTextPrivateItem = [self item:@"私聊语音" detail:nil action:@selector(toggleVoiceAutoTextPrivate:)];
    self.voiceAutoTextGroupItem = [self item:@"群聊语音" detail:nil action:@selector(toggleVoiceAutoTextGroup:)];
    self.voiceAutoTextIgnoreSelfItem = [self item:@"忽略自己发的语音" detail:nil
                                           action:@selector(toggleVoiceAutoTextIgnoreSelf:)];
    CQPanelItem *favorites = [self button:@"临时收藏转发" label:@"打开…" detail:@"把暂存的消息发给选定的好友或群"
                                   action:@selector(openFavorites:)];
    self.multiSelectLimitItem = [self item:@"多选突破上限" detail:nil action:@selector(toggleMultiSelectLimit:)];
    self.forwardLimitItem = [self item:@"转发突破上限" detail:nil action:@selector(toggleForwardLimit:)];
    self.autoMergeItem = [self item:@"自动勾选合并" detail:nil action:@selector(toggleAutoMerge:)];

    // 聊天工具
    self.messageRepeatItem = [self item:@"消息复读" detail:@"右键消息，多一项「复读」" action:@selector(toggleMessageRepeat:)];
    self.commentRepeatItem = [self item:@"朋友圈评论复读" detail:@"在评论菜单里多一项「复读」"
                                 action:@selector(toggleCommentRepeat:)];
    self.emoticonSaveItem = [self item:@"表情保存到本地" detail:nil action:@selector(toggleEmoticonSave:)];
    self.menuIconFillItem = [self item:@"补全右键菜单图标" detail:nil action:@selector(toggleMenuIconFill:)];
    self.idSearchItem = [self item:@"原始 ID 搜索" detail:nil action:@selector(toggleIDSearch:)];
    self.originalIDToggleItem = [self item:@"原始账号查询" detail:@"右下角出现小宠物，点一下复制当前会话的原始 ID"
                                    action:@selector(toggleOriginalID:)];
    NSTextField *petSizeValue = [self sliderValue];
    petSizeValue.tag = 91;
    self.petSizeSlider = [NSSlider sliderWithValue:CQFloatingIDFontSize() minValue:9 maxValue:28
                                            target:self action:@selector(slideFloatingIDSize:)];
    self.petSizeItem = [self item:@"宠物大小" detail:nil action:nil];
    self.petSizeItem.control = [self sliderRow:self.petSizeSlider trailing:petSizeValue];
    self.petHueSlider = [NSSlider sliderWithValue:CQFloatingIDHue() minValue:0 maxValue:360
                                           target:self action:@selector(slideFloatingIDHue:)];
    NSBox *swatch = [[NSBox alloc] initWithFrame:NSZeroRect];
    swatch.boxType = NSBoxCustom;
    swatch.cornerRadius = 5;
    swatch.borderWidth = 0;
    [swatch.heightAnchor constraintEqualToConstant:18].active = YES;
    self.petHueSwatch = swatch;
    self.petHueItem = [self item:@"宠物颜色" detail:nil action:nil];
    self.petHueItem.control = [self sliderRow:self.petHueSlider trailing:swatch];
    self.messageDecryptItem = [self item:@"右键解密消息" detail:nil action:@selector(toggleMessageDecrypt:)];
    CQPanelItem *decryptFile = [self button:@"解密本地文件" label:@"选择…" detail:nil action:@selector(decryptLocalFile:)];
    CQPanelItem *decryptText = [self button:@"解密剪贴板文字" label:@"解密" detail:nil
                                     action:@selector(decryptClipboardText:)];

    // 显示
    self.messageFoldItem = [self item:@"长消息显示全文" detail:nil action:@selector(toggleMessageFold:)];
    self.avatarToggleItem = [self item:@"圆角头像" detail:@"打开后用下面的滑杆调整" action:@selector(toggleAvatarRound:)];
    self.avatarValue = [self sliderValue];
    self.avatarSlider = [NSSlider sliderWithValue:CQAvatarRoundRadiusPercent() minValue:0 maxValue:100
                                           target:self action:@selector(slideAvatarRadius:)];
    self.avatarSlider.continuous = NO;
    CQPanelItem *avatarRadius = [self item:@"圆角大小" detail:@"0 是直角，100 是正圆" action:nil];
    avatarRadius.control = [self sliderRow:self.avatarSlider trailing:self.avatarValue];
    NSMutableArray<CQPanelItem *> *chatOptions = [NSMutableArray array];
    NSMutableArray<CQPanelItem *> *shieldOptions = [NSMutableArray array];
    NSMutableArray<CQPanelItem *> *fileOptions = [NSMutableArray array];
    size_t interfaceCount = 0;
    const CQInterfaceOption *options = CQInterfaceOptions(&interfaceCount);
    for (size_t index = 0; index < interfaceCount; ++index) {
        CQPanelItem *item = [self item:options[index].title detail:nil action:@selector(toggleInterfaceOption:)];
        item.tag = (NSInteger)index;
        if (CQInterfaceIsFileOption(index)) {
            item.detail = @"收到文件就自动下载，微信自带的 20 MB 上限放宽到约 4 GB";
            [fileOptions addObject:item];
        } else {
            [CQInterfaceIsChatOption(index) ? chatOptions : shieldOptions addObject:item];
        }
    }
    self.interfaceItems = [[chatOptions arrayByAddingObjectsFromArray:shieldOptions]
                              arrayByAddingObjectsFromArray:fileOptions];
    CQPanelItem *linkRules = [self button:@"按网站选择浏览器" label:@"设置…" detail:@"不同网址用不同浏览器打开"
                                   action:@selector(openLinkRules:)];

    // 自动化
    self.redPacketPrivateItem = [self item:@"私聊红包" detail:nil action:@selector(toggleAutoReceive:)];
    self.redPacketGroupItem = [self item:@"群聊红包" detail:nil action:@selector(toggleAutoReceive:)];
    self.transferPrivateItem = [self item:@"私聊转账" detail:nil action:@selector(toggleAutoReceive:)];
    self.transferGroupItem = [self item:@"群聊转账" detail:nil action:@selector(toggleAutoReceive:)];
    self.autoReceiveDelayItem = [self button:@"领取延迟" label:@"修改…" detail:nil action:@selector(promptAutoReceiveDelay:)];
    self.autoReceivePacketReplyItem = [self button:@"领红包后回复" label:@"编辑…" detail:nil
                                            action:@selector(promptAutoReceiveReply:)];
    self.autoReceivePacketReplyItem.representedObject = @NO;
    self.autoReceiveTransferReplyItem = [self button:@"收转账后回复" label:@"编辑…" detail:nil
                                              action:@selector(promptAutoReceiveReply:)];
    self.autoReceiveTransferReplyItem.representedObject = @YES;
    CQPanelItem *receiveRules = [self button:@"领取规则" label:@"设置…" detail:@"按会话、金额和时间决定领不领"
                                      action:@selector(openReceiveRules:)];
    CQPanelItem *tintColor = [self button:@"撤回底色颜色" label:@"修改…" detail:@"默认浅红，可选几种颜色或填 #RRGGBB"
                                   action:@selector(promptRecallTintColor:)];
    self.autoReplyItem = [self item:@"自动回复" detail:nil action:@selector(toggleAutoReply:)];
    self.payAlertItem = [self item:@"收到红包或转账时提醒" detail:@"发系统通知，只提醒不领取"
                            action:@selector(togglePayAlert:)];
    CQPanelItem *replyRules = [self button:@"回复规则" label:@"设置…" detail:nil action:@selector(openAutoReplyRules:)];

    // 屏蔽
    self.messageBlockItem = [self item:@"消息屏蔽" detail:@"不再收到名单里会话的消息" action:@selector(toggleMessageBlock:)];
    self.messageBlockPickerItem = [self button:@"屏蔽名单" label:@"选择…" detail:nil
                                        action:@selector(presentMessageBlockPicker:)];
    self.messageBlockManageMenu = [[NSMenu alloc] initWithTitle:@"已屏蔽会话"];
    CQPanelItem *blocked = [self choice:@"已屏蔽会话" detail:@"取消屏蔽，或给某个会话单独指定类型"
                                   menu:self.messageBlockManageMenu];
    blocked.buttonTitle = @"管理";
    self.messageBlockCurrentItem = [self item:@"屏蔽当前会话" detail:nil
                                       action:@selector(toggleCurrentSessionMessageBlock:)];
    self.messageBlockSelfItem = [self item:@"包括自己在其他设备发出的" detail:nil action:@selector(toggleMessageBlockSelf:)];
    self.messageBlockShowTipItem = [self item:@"显示屏蔽提示" detail:nil action:@selector(toggleMessageBlockShowTip:)];
    self.messageBlockAllTypesItem = [self item:@"全部类型" detail:nil action:@selector(toggleMessageBlockAllTypes:)];
    NSMutableArray<CQPanelItem *> *types = [NSMutableArray array];
    for (NSString *key in CQMessageBlockAllTypeKeys()) {
        CQPanelItem *row = [self item:CQMessageBlockTitleForTypeKey(key) detail:nil action:@selector(toggleMessageBlockType:)];
        row.representedObject = key;
        [types addObject:row];
    }
    self.messageBlockTypeItems = types;

    // 退群监控
    self.groupLeaveItem = [self item:@"退群监控" detail:@"有人退群时，在群里显示一条只有自己看得到的灰字"
                              action:@selector(toggleGroupLeave:)];
    self.groupLeaveTemplateItem = [self button:@"提示格式" label:@"编辑…" detail:nil action:@selector(editGroupLeaveTemplate:)];
    self.groupLeaveNotifySessionItem = [self item:@"发送通知到当前群" detail:@"群里所有人都能看到"
                                           action:@selector(toggleGroupLeaveNotifySession:)];
    self.groupLeaveNotifySelfItem = [self item:@"发送通知给自己" detail:nil action:@selector(toggleGroupLeaveNotifySelf:)];

    // 多开与扩展
    NSMenu *multiOpenMenu = [[NSMenu alloc] initWithTitle:@"微信多开"];
    for (NSInteger count = 1; count <= 5; ++count) {
        NSMenuItem *item = [self checkItemWithTitle:[NSString stringWithFormat:@"再开 %ld 个微信", (long)count]
                                             action:@selector(launchMultiInstances:) menu:multiOpenMenu];
        item.representedObject = @(count);
    }
    CQPanelItem *multiOpen = [self choice:@"微信多开" detail:@"每个多开副本登录一个账号，数据互相独立" menu:multiOpenMenu];
    multiOpen.buttonTitle = @"再开";
    self.accountProfileItem = [self item:@"不同账号分开保存设置" detail:@"换账号登录时，自动换成那个账号的开关"
                                  action:@selector(toggleAccountProfiles:)];
    NSMutableArray<CQPanelItem *> *otherApps = [NSMutableArray array];
    NSUInteger otherAppCount = 0;
    const CQOtherAppSpec *specs = CQOtherAppSpecs(&otherAppCount);
    for (NSUInteger index = 0; index < otherAppCount; ++index) {
        CQPanelItem *row = [self item:specs[index].title detail:nil action:@selector(toggleOtherApp:)];
        row.representedObject = specs[index].identifier;
        [otherApps addObject:row];
    }
    self.otherAppItems = otherApps;

    // 通用
    self.screenCaptureItem = [self item:@"允许截图和录屏" detail:@"关闭微信的防截图，截图工具能正常拍到微信窗口"
                                 action:@selector(toggleScreenCaptureBypass:)];
    self.autoUpdateItem = [self item:@"禁用微信更新" detail:@"更新会覆盖掉插件，建议保持打开" action:@selector(toggleAutoUpdate:)];
    CQPanelItem *exportConfig = [self button:@"导出配置" label:@"导出…" detail:nil action:@selector(exportConfig:)];
    CQPanelItem *importConfig = [self button:@"导入配置" label:@"导入…" detail:@"导入前会自动备份现在的配置"
                                      action:@selector(importConfig:)];
    CQPanelItem *menuTitle = [self button:@"菜单栏标题" label:@"修改…" detail:@"微信菜单栏里显示的名字"
                                   action:@selector(promptMenuTitle:)];

    // 概览
    NSBundle *bundle = NSBundle.mainBundle;
    CQPanelItem *wechat = [self item:@"微信版本" detail:nil action:nil];
    wechat.value = [NSString stringWithFormat:@"%@（%@）",
        [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"?",
        [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?"];
    CQPanelItem *plugin = [self item:@"插件版本" detail:nil action:nil];
    plugin.value = kCQPluginVersion;
    self.statusItem = [self item:@"运行情况" detail:nil action:nil];
    self.statusItem.value = @"检查中…";

    auto section = ^(NSString *title, NSArray *items) { return [CQPanelSection title:title items:items]; };
    auto page = ^(NSString *title, NSString *symbol, NSColor *color, NSArray *sections) {
        return [CQPanelPage title:title symbol:symbol color:color sections:sections];
    };
    return @[
        page(@"概览", @"heart.fill", NSColor.systemPinkColor, @[
            section(@"状态", @[self.statusItem, wechat, plugin]),
            section(@"常用", @[self.toggleItem, self.voiceForwardItem, self.favoriteVoiceItem, chatOptions.firstObject,
                               self.messageRepeatItem, favorites, multiOpen]),
        ]),
        page(@"防撤回", @"arrow.uturn.backward", NSColor.systemOrangeColor, @[
            section(@"聊天内提示", @[self.toggleItem, self.tipItem, self.contentItem, self.templateItem, recallRules]),
            section(@"撤回通知", @[self.recallNotifyItem, self.recallNotifySelfItem, self.recallNotifyTargetItem,
                                   self.recallNotifySessionItem, self.recallNotifyForwardItem,
                                   self.recallForwardTypesItem, self.recallNotifyContactsItem, self.recallNotifyContactsPickerItem,
                                   self.recallNotifyTemplateItem]),
        ]),
        page(@"语音与转发", @"waveform", NSColor.systemGreenColor, @[
            section(@"转发语音", @[self.voiceForwardItem, self.favoriteVoiceItem]),
            section(@"语音自动转文字", @[self.voiceAutoTextPrivateItem, self.voiceAutoTextGroupItem,
                                         self.voiceAutoTextIgnoreSelfItem]),
            section(@"转发消息", @[favorites, self.multiSelectLimitItem, self.forwardLimitItem, self.autoMergeItem]),
        ]),
        page(@"聊天工具", @"wrench.and.screwdriver.fill", NSColor.systemBlueColor, @[
            section(@"右键菜单", @[self.messageRepeatItem, self.commentRepeatItem, self.emoticonSaveItem,
                                   self.menuIconFillItem]),
            section(@"查找账号", @[self.idSearchItem, self.originalIDToggleItem, self.petSizeItem, self.petHueItem]),
            section(@"消息解密", @[self.messageDecryptItem, decryptFile, decryptText]),
        ]),
        page(@"显示与链接", @"eye.fill", NSColor.systemTealColor, @[
            section(@"聊天显示", [chatOptions arrayByAddingObjectsFromArray:@[tintColor, self.messageFoldItem]]),
            section(@"头像", @[self.avatarToggleItem, avatarRadius]),
            section(@"链接", @[linkRules]),
        ]),
        page(@"自动化", @"bolt.fill", NSColor.systemYellowColor, @[
            section(@"自动领红包", @[self.redPacketPrivateItem, self.redPacketGroupItem, self.autoReceivePacketReplyItem]),
            section(@"自动收转账", @[self.transferPrivateItem, self.transferGroupItem, self.autoReceiveTransferReplyItem]),
            section(@"红包与转账共用", @[self.payAlertItem, self.autoReceiveDelayItem, receiveRules]),
            section(@"自动回复", @[self.autoReplyItem, replyRules]),
            section(@"自动下载", fileOptions),
        ]),
        page(@"屏蔽", @"hand.raised.fill", NSColor.systemRedColor, @[
            section(@"消息屏蔽", @[self.messageBlockItem, self.messageBlockPickerItem, blocked,
                                   self.messageBlockCurrentItem, self.messageBlockSelfItem, self.messageBlockShowTipItem]),
            section(@"屏蔽哪些类型", [@[self.messageBlockAllTypesItem] arrayByAddingObjectsFromArray:types]),
            [CQPanelSection title:@"界面与上报" items:shieldOptions footer:@"改动后重启微信生效。"],
        ]),
        page(@"退群监控", @"person.2.fill", NSColor.systemIndigoColor, @[
            section(nil, @[self.groupLeaveItem, self.groupLeaveTemplateItem]),
            section(@"通知", @[self.groupLeaveNotifySelfItem, self.groupLeaveNotifySessionItem]),
        ]),
        page(@"多开与扩展", @"square.on.square", NSColor.systemPurpleColor, @[
            section(@"账号", @[multiOpen, self.accountProfileItem]),
            section(@"微信「其他应用」", otherApps),
        ]),
        page(@"通用", @"gearshape.fill", NSColor.systemGrayColor, @[
            section(@"微信", @[self.screenCaptureItem, self.autoUpdateItem]),
            section(@"配置", @[exportConfig, importConfig, menuTitle]),
        ]),
    ];
}

- (void)openPanel:(id)sender {
    (void)sender;
    [self.panel show];
}

- (NSMenuItem *)buildTopItem {
    self.panel = [[CQPanel alloc] initWithPages:[self buildPages]];
    __weak CQMenuController *weakSelf = self;
    self.panel.willRefresh = ^{ [weakSelf refreshState]; };

    NSMenu *menu = [[NSMenu alloc] initWithTitle:@"纯情助手"];
    menu.delegate = self;
    menu.autoenablesItems = NO;
    [self checkItemWithTitle:@"打开设置…" action:@selector(openPanel:) menu:menu];
    [menu addItem:[NSMenuItem separatorItem]];
    [self checkItemWithTitle:@"临时收藏转发…" action:@selector(openFavorites:) menu:menu];
    [menu addItem:self.messageBlockCurrentItem];
    [menu addItem:[NSMenuItem separatorItem]];
    self.versionItem = [menu addItemWithTitle:@"" action:nil keyEquivalent:@""];
    self.versionItem.enabled = NO;

    NSMenuItem *top = [[NSMenuItem alloc] initWithTitle:@"纯情助手" action:nil keyEquivalent:@""];
    top.submenu = menu;
    return top;
}

- (void)menuWillOpen:(NSMenu *)menu {
    (void)menu;
    [self refreshState];
}

- (void)menuNeedsUpdate:(NSMenu *)menu {
    for (NSMenuItem *item in [menu.itemArray copy]) {
        if (item.tag >= kCQDynamicItemTag) [menu removeItem:item];
    }

    if (menu == self.messageBlockManageMenu) {
        NSArray<NSString *> *sessions = CQMessageBlockSessions();
        if (sessions.count == 0) {
            NSMenuItem *empty = [[NSMenuItem alloc] initWithTitle:@"暂无已屏蔽会话"
                                                           action:nil
                                                    keyEquivalent:@""];
            empty.enabled = NO;
            empty.tag = kCQDynamicItemTag;
            [menu addItem:empty];
        } else {
            for (NSString *session in sessions) {
                NSString *name = CQContactNameDisplay(session);
                if (name.length == 0) name = session;
                NSMenu *personMenu = [[NSMenu alloc] initWithTitle:name];
                personMenu.autoenablesItems = NO;
                NSMenuItem *unblock = [[NSMenuItem alloc] initWithTitle:@"取消屏蔽"
                                                                 action:@selector(unblockMessageBlockSession:)
                                                          keyEquivalent:@""];
                unblock.target = self;
                unblock.representedObject = session;
                unblock.tag = kCQDynamicItemTag;
                [personMenu addItem:unblock];
                [personMenu addItem:[NSMenuItem separatorItem]];
                NSMenuItem *follow = [self checkItemWithTitle:@"跟随全局类型"
                                                                action:@selector(toggleMessageBlockSessionFollowGlobal:)
                                                                  menu:personMenu];
                follow.representedObject = session;
                follow.tag = kCQDynamicItemTag;
                for (NSString *key in CQMessageBlockAllTypeKeys()) {
                    NSMenuItem *typeRow = [self checkItemWithTitle:CQMessageBlockTitleForTypeKey(key)
                                                                     action:@selector(toggleMessageBlockSessionType:)
                                                                       menu:personMenu];
                    typeRow.representedObject = @{@"session": session, @"type": key};
                    typeRow.tag = kCQDynamicItemTag;
                }
                [self applySessionTypeChecksInMenu:personMenu session:session];
                NSMenuItem *parent = [[NSMenuItem alloc] initWithTitle:name
                                                                action:nil
                                                         keyEquivalent:@""];
                parent.submenu = personMenu;
                parent.representedObject = session;
                parent.tag = kCQDynamicItemTag;
                BOOL custom = CQMessageBlockSessionUsesCustomTypes(session);
                parent.toolTip = custom
                    ? [NSString stringWithFormat:@"%@\n单独指定类型", session]
                    : [NSString stringWithFormat:@"%@\n跟随全局类型", session];
                [menu addItem:parent];
            }
            NSMenuItem *separator = [NSMenuItem separatorItem];
            separator.tag = kCQDynamicItemTag;
            [menu addItem:separator];
            NSMenuItem *clear = [[NSMenuItem alloc] initWithTitle:@"清空屏蔽列表"
                                                           action:@selector(clearMessageBlockSessions:)
                                                    keyEquivalent:@""];
            clear.target = self;
            clear.tag = kCQDynamicItemTag;
            [menu addItem:clear];
        }
        [self refreshState];
        return;
    }

    // 接收会话：默认给自己，也可以从最近见过的会话里选群或联系人。
    if (menu == self.recallNotifyTargetMenu) {
        NSString *selected = CQRecallNotifyTargetSession();
        BOOL selectedAdded = selected.length == 0;

        NSMenuItem *selfRow = [self checkItemWithTitle:@"给自己（默认）"
                                                         action:@selector(selectRecallNotifyTarget:)
                                                           menu:menu];
        selfRow.representedObject = @"";
        selfRow.state = selected.length == 0 ? NSControlStateValueOn : NSControlStateValueOff;
        selfRow.tag = kCQDynamicItemTag;

        NSString *front = CQOriginalIDFrontValue();
        if (front.length) {
            NSString *frontName = CQContactNameDisplay(front);
            if (frontName.length == 0) frontName = front;
            NSString *frontKind = ([front hasSuffix:@"@chatroom"] || [front hasSuffix:@"@im.chatroom"])
                ? @"群" : @"联系人";
            NSMenuItem *frontRow = [self checkItemWithTitle:
                [NSString stringWithFormat:@"当前会话 · %@ · %@", frontKind, frontName]
                                                             action:@selector(selectRecallNotifyTarget:)
                                                               menu:menu];
            frontRow.representedObject = front;
            frontRow.toolTip = front;
            frontRow.state = [front isEqualToString:selected]
                ? NSControlStateValueOn : NSControlStateValueOff;
            frontRow.tag = kCQDynamicItemTag;
            if ([front isEqualToString:selected]) selectedAdded = YES;
        }

        NSMenuItem *recentSeparator = [NSMenuItem separatorItem];
        recentSeparator.tag = kCQDynamicItemTag;
        [menu addItem:recentSeparator];

        for (NSDictionary<NSString *, NSString *> *record in CQOriginalIDRecentSessions()) {
            NSString *value = record[@"value"];
            if (![value isKindOfClass:[NSString class]] || value.length == 0) continue;
            if (front.length && [value isEqualToString:front]) continue;
            NSString *name = CQContactNameDisplay(value);
            if (name.length == 0) name = value;
            NSString *kind = record[@"kind"] ?: @"会话";
            NSString *seen = record[@"lastSeen"] ?: @"";
            NSString *title = seen.length
                ? [NSString stringWithFormat:@"%@ · %@ · %@", kind, name, seen]
                : [NSString stringWithFormat:@"%@ · %@", kind, name];
            NSMenuItem *row = [self checkItemWithTitle:title
                                                         action:@selector(selectRecallNotifyTarget:)
                                                           menu:menu];
            row.representedObject = value;
            row.toolTip = value;
            row.state = [value isEqualToString:selected]
                ? NSControlStateValueOn : NSControlStateValueOff;
            row.tag = kCQDynamicItemTag;
            if ([value isEqualToString:selected]) selectedAdded = YES;
        }

        if (!selectedAdded) {
            NSString *name = CQContactNameDisplay(selected);
            if (name.length == 0) name = selected;
            NSMenuItem *row = [self checkItemWithTitle:
                [NSString stringWithFormat:@"当前 · %@", name]
                                                         action:@selector(selectRecallNotifyTarget:)
                                                           menu:menu];
            row.representedObject = selected;
            row.toolTip = selected;
            row.state = NSControlStateValueOn;
            row.tag = kCQDynamicItemTag;
        }

        NSMenuItem *manualSeparator = [NSMenuItem separatorItem];
        manualSeparator.tag = kCQDynamicItemTag;
        [menu addItem:manualSeparator];

        NSMenuItem *manual = [[NSMenuItem alloc]
            initWithTitle:@"手动输入会话 ID…"
                  action:@selector(promptRecallNotifyTarget:)
           keyEquivalent:@""];
        manual.target = self;
        manual.tag = kCQDynamicItemTag;
        [menu addItem:manual];
        [self refreshState];
    }
}

#pragma mark - 退群监控

- (void)toggleScreenCaptureBypass:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setScreenCaptureBypassEnabled:enable];
    CQScreenCaptureSetBypassEnabled(enable);
    [self refreshState];
    os_log_info(CQLog(), "screen-capture bypass changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleOtherApp:(NSMenuItem *)sender {
    NSString *identifier = [sender.representedObject isKindOfClass:[NSString class]]
        ? sender.representedObject : nil;
    const CQOtherAppSpec *spec = CQOtherAppSpecForIdentifier(identifier);
    if (!spec || !CQOtherAppIsInstalled(spec)) return;
    BOOL enable = !CQMenuItemChecked(sender);
    if (!CQOtherAppsHostInstalled()) {
        NSMenu *root = sender.menu;
        while (root.supermenu) root = root.supermenu;
        if (root) [root cancelTracking];
        NSError *error = [NSError errorWithDomain:@"com.chunqing.mac.other-apps"
                                              code:1
                                          userInfo:@{NSLocalizedDescriptionKey :
                                              @"其他应用扩展还没安装。请重新覆盖安装纯情助手。"}];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self showFailureTitle:@"无法加入其他应用" error:error];
        });
        return;
    }
    CQOtherAppSetEnabled(spec, enable);
    [self refreshState];
}

- (void)toggleAutoUpdate:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setAutoUpdateDisabled:enable];
    CQAutoUpdateSetEnabled(enable);
    [self refreshState];
    os_log_info(CQLog(), "auto-update block changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)applyAutoReceiveToggleForSender:(NSMenuItem *)sender
                                    key:(NSString *)key
                                 enable:(BOOL)enable
                               transfer:(BOOL)transfer
                               previous:(id)previous {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (enable) {
        NSError *accountError = nil;
        NSData *value = CQAutoReceiveAccountTokenWithError(&accountError);
        if (!value) {
            [self showFailureTitle:@"无法识别登录账号"
                             error:accountError ?: [NSError errorWithDomain:@"com.chunqing.mac.autoreceive"
                                                                       code:1
                                                                   userInfo:@{NSLocalizedDescriptionKey :
                                                                       @"暂时无法从微信读取当前登录账号，请确认微信已登录后再试。"}]];
            [self refreshState];
            return;
        }
        [defaults setObject:value forKey:key];
    } else {
        [defaults removeObjectForKey:key];
    }
    NSError *error = nil;
    if (![self syncMessageCapture:&error] && enable) {
        if (previous) [defaults setObject:previous forKey:key];
        else [defaults removeObjectForKey:key];
        [self syncMessageCapture:nil];
        NSString *title = transfer
            ? (sender == self.transferGroupItem ? @"无法开启群聊转账" : @"无法开启私聊转账")
            : @"无法开启自动领取红包";
        [self showFailureTitle:title error:error];
    }
    [self refreshState];
}

- (void)toggleAutoReceive:(NSMenuItem *)sender {
    CQMigrateReceiptPreferences();
    BOOL transfer = sender == self.transferPrivateItem || sender == self.transferGroupItem;
    NSString *key = nil;
    if (transfer) {
        key = sender == self.transferGroupItem
            ? kCQTransferGroupAccountKey : kCQTransferPrivateAccountKey;
    } else {
        key = sender == self.redPacketGroupItem ? kCQRedPacketGroupKey : kCQRedPacketPrivateKey;
    }
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    id previous = [defaults objectForKey:key];
    BOOL enable = !CQAutoReceiveEnabledForKey(key);
    const CQPatchProfile *profile = CQCurrentProcessProfile(nil);
    if (enable && !(transfer ? CQTransferReceiveSupportsProfile(profile)
                             : CQAutoReceiveSupportsProfile(profile))) return;
    if (enable && !CQAutoReceiveAccountToken()) {
        // 开关项点击时菜单仍在跟踪，直接弹提示会被菜单压住。
        // 先收起整个菜单，下一轮主队列再弹失败提示并保持关闭。
        NSMenu *root = sender.menu;
        while (root.supermenu) root = root.supermenu;
        [root cancelTracking];
        dispatch_async(dispatch_get_main_queue(), ^{
            [self applyAutoReceiveToggleForSender:sender key:key enable:YES
                                        transfer:transfer previous:previous];
        });
        return;
    }
    [self applyAutoReceiveToggleForSender:sender key:key enable:enable
                                transfer:transfer previous:previous];
}

- (void)addActionItem:(NSString *)title action:(SEL)action menu:(NSMenu *)menu {
    NSMenuItem *item = [[NSMenuItem alloc] initWithTitle:title action:action keyEquivalent:@""];
    item.target = self;
    [menu addItem:item];
}

- (void)toggleAutoReply:(NSMenuItem *)sender {
    (void)sender;
    const BOOL enabling = !CQAutoReplyEnabled();
    if (enabling && [[NSUserDefaults standardUserDefaults] arrayForKey:kCQAutoReplyRulesKey].count == 0) {
        CQRuleWindowPresentAutoReply();
        return;
    }
    CQAutoReplySetEnabled(enabling);
    NSError *error = nil;
    if (![self syncMessageCapture:&error] && enabling) {
        CQAutoReplySetEnabled(NO);
        [self syncMessageCapture:nil];
        [self showFailureTitle:@"无法开启自动回复" error:error];
    }
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)promptRecallTintColor:(id)sender {
    (void)sender;
    NSArray<NSArray *> *presets = @[
        @[@"浅红（默认）", @(CQGroupRoleDefaultTintColor)],
        @[@"浅黄", @(0xFFC30030u)],
        @[@"浅蓝", @(0x1485EE2Cu)],
        @[@"浅绿", @(0x07C1602Cu)],
        @[@"浅灰", @(0x8C8C8C30u)],
        @[@"自定义", @0],
    ];
    const uint32_t current = CQGroupRoleTintColor();
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"撤回底色颜色";
    alert.informativeText = @"选一种颜色，或选「自定义」后填 #RRGGBB（也可以 #RRGGBBAA，最后两位是透明度）。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    NSPopUpButton *popup = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0, 30, 220, 26) pullsDown:NO];
    NSInteger selected = presets.count - 1;
    for (NSUInteger index = 0; index < presets.count; ++index) {
        [popup addItemWithTitle:presets[index][0]];
        if ([presets[index][1] unsignedIntValue] == current) selected = static_cast<NSInteger>(index);
    }
    [popup selectItemAtIndex:selected];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 220, 24)];
    field.placeholderString = @"#FA5151";
    field.stringValue = [NSString stringWithFormat:@"#%08X", current];
    NSView *accessory = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 220, 56)];
    [accessory addSubview:popup];
    [accessory addSubview:field];
    alert.accessoryView = accessory;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    uint32_t color = [presets[static_cast<NSUInteger>(popup.indexOfSelectedItem)][1] unsignedIntValue];
    if (!color) color = CQGroupRoleParseTintColor(field.stringValue);
    if (!color) {
        [self showFailureTitle:@"颜色格式不对" error:[NSError errorWithDomain:@"Chunqing" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"请填 #RRGGBB 或 #RRGGBBAA，例如 #FA5151。"}]];
        return;
    }
    [NSUserDefaults.standardUserDefaults setObject:@(color) forKey:kCQRecallTintColorKey];
    CQGroupRoleSetTintColor(color);
    [self syncInterface:nil];
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)togglePayAlert:(id)sender {
    (void)sender;
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    const BOOL enabling = ![defaults boolForKey:kCQPayAlertKey];
    [defaults setBool:enabling forKey:kCQPayAlertKey];
    NSError *error = nil;
    if (![self syncMessageCapture:&error] && enabling) {
        [defaults setBool:NO forKey:kCQPayAlertKey];
        [self syncMessageCapture:nil];
        [self showFailureTitle:@"无法开启红包转账提醒" error:error];
    }
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)openAutoReplyRules:(id)sender {
    (void)sender;
    CQRuleWindowPresentAutoReply();
}

- (void)openReceiveRules:(id)sender {
    (void)sender;
    CQRuleWindowPresentReceive();
}

- (void)openRecallRules:(id)sender {
    (void)sender;
    CQRuleWindowPresentRecall();
}

- (void)toggleMessageBlockSelf:(NSMenuItem *)sender {
    (void)sender;
    CQMessageBlockSetIncludesSelf(!CQMessageBlockIncludesSelf());
    CQConfigStoreBumpRevision();
    [self refreshState];
}

static NSString *CQMenuTitle(void) {
    NSString *title = [[[NSUserDefaults standardUserDefaults] stringForKey:kCQMenuTitleKey]
        stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return title.length ? [title substringToIndex:MIN((NSUInteger)20, title.length)] : @"纯情助手";
}

- (void)promptMenuTitle:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"菜单栏标题";
    alert.informativeText = @"微信菜单栏里显示的名字，最多 20 个字。留空恢复为纯情助手。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 240, 24)];
    field.stringValue = [[NSUserDefaults standardUserDefaults] stringForKey:kCQMenuTitleKey] ?: @"";
    field.placeholderString = @"纯情助手";
    alert.accessoryView = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    [[NSUserDefaults standardUserDefaults] setObject:field.stringValue forKey:kCQMenuTitleKey];
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)promptAutoReceiveDelay:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"领取延迟";
    alert.informativeText = @"收到红包或转账后等待多少毫秒再领取。范围 0–10000 毫秒，默认 300。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 160, 24)];
    field.stringValue = [NSString stringWithFormat:@"%lld",
        (long long)CQAutoReceiveDelayMilliseconds()];
    alert.accessoryView = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSInteger milliseconds = field.stringValue.integerValue;
    if (milliseconds < 0 || milliseconds > 10000) {
        NSAlert *invalid = [[NSAlert alloc] init];
        invalid.alertStyle = NSAlertStyleWarning;
        invalid.messageText = @"延迟无效";
        invalid.informativeText = @"请输入 0 到 10000 之间的整数毫秒。";
        [invalid runModal];
        return;
    }
    CQAutoReceiveSetDelayMilliseconds(milliseconds);
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)promptAutoReceiveReply:(NSMenuItem *)sender {
    BOOL transfer = [sender.representedObject isKindOfClass:[NSNumber class]] &&
                    [sender.representedObject boolValue];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = transfer ? @"转账领取后自动回复" : @"红包领取后自动回复";
    alert.informativeText = [NSString stringWithFormat:
        @"%@领取成功后在来源会话发送这句话；留空关闭%@自动回复。",
        transfer ? @"转账" : @"红包", transfer ? @"转账" : @"红包"];
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 360, 24)];
    field.placeholderString = @"例如：收到，谢谢！";
    field.stringValue = CQAutoReceiveReplyText(transfer) ?: @"";
    alert.accessoryView = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    CQAutoReceiveSetReplyText(field.stringValue, transfer);
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)toggleGroupLeave:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setGroupLeaveEnabled:enable];
    // 收口 Hook 由消息捕获模块独占，退群监控经观察者分发器复用；装/卸
    // 统一由 sync 裁决（撤回原文捕获/原始 ID 记录可能仍需要 Hook）。
    NSError *error = nil;
    BOOL ok = [self syncMessageCapture:&error];
    if (enable && !ok) {
        // 先关掉偏好再同步一次，避免 Install 已置位但收口 Hook 没装上。
        [self setGroupLeaveEnabled:NO];
        [self syncMessageCapture:nil];
        [self showFailureTitle:@"无法开启退群监控" error:error];
    }
    [self refreshState];
    os_log_info(CQLog(), "group leave monitor changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)applyGroupLeaveNotifyChange:(BOOL)enabling
                       failureTitle:(NSString *)title
                             revert:(void (^)(void))revert {
    if (enabling && [self groupLeaveEnabled]) {
        NSError *error = nil;
        if (!CQRecallNotifyPrepare(&error)) {
            NSString *message = error.localizedDescription ?: @"";
            if (![message containsString:@"尚未加载"]) {
                if (revert) revert();
                [self syncMessageCapture:nil];
                [self showFailureTitle:title error:error];
                [self refreshState];
                return;
            }
        }
    }
    [self refreshState];
}

- (void)toggleGroupLeaveNotifySession:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    CQRecallNotifySetLeaveSessionEnabled(enable);
    [self applyGroupLeaveNotifyChange:enable
                         failureTitle:@"无法开启退群通知"
                               revert:^{
        CQRecallNotifySetLeaveSessionEnabled(!enable);
    }];
    os_log_info(CQLog(), "group leave notify session changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleGroupLeaveNotifySelf:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    CQRecallNotifySetLeaveSelfEnabled(enable);
    [self applyGroupLeaveNotifyChange:enable
                         failureTitle:@"无法开启退群通知"
                               revert:^{
        CQRecallNotifySetLeaveSelfEnabled(!enable);
    }];
    os_log_info(CQLog(), "group leave notify self changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)editGroupLeaveTemplate:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"自定义退群格式";
    alert.informativeText =
        @"可用变量：{name} 群昵称（有用户名时可以点开资料页）　{time} 逃离时间（精确到秒）\n"
        @"{wxid} 对方用户名　{group} 群 ID\n"
        @"灰色气泡由微信渲染，无法改字体颜色，可用 emoji 增色。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"恢复默认"];
    [alert addButtonWithTitle:@"取消"];

    NSTextView *editor = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    editor.string = CQGroupLeaveStoredTemplate();
    editor.font = [NSFont userFixedPitchFontOfSize:12];
    editor.autoresizingMask = NSViewWidthSizable;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.documentView = editor;
    alert.accessoryView = scroll;

    NSModalResponse response = [alert runModal];
    if (response == NSAlertFirstButtonReturn) {
        CQGroupLeaveSetStoredTemplate(editor.string);
        os_log_info(CQLog(), "group leave template updated (%{public}lu chars)",
                    (unsigned long)editor.string.length);
    } else if (response == NSAlertSecondButtonReturn) {
        CQGroupLeaveSetStoredTemplate(nil);
    }
}

- (void)refreshState {
    self.topMenuItem.title = CQMenuTitle();
    self.topMenuItem.submenu.title = CQMenuTitle();
    const BOOL autoReplySupported = CQAutoReplySupportsProfile(CQCurrentProcessProfile(nil));
    self.autoReplyItem.enabled = autoReplySupported;
    self.autoReplyItem.state = autoReplySupported && CQAutoReplyEnabled()
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.autoReplyItem.toolTip = autoReplySupported
        ? @"别人发来的新消息命中规则后，在原会话回一条文字" : @"当前微信构建尚未登记消息捕获或发送入口";
    const BOOL payAlertSupported = CQAutoReceiveSupportsProfile(CQCurrentProcessProfile(nil));
    self.payAlertItem.enabled = payAlertSupported;
    self.payAlertItem.state = payAlertSupported && [NSUserDefaults.standardUserDefaults boolForKey:kCQPayAlertKey]
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageBlockSelfItem.state = CQMessageBlockIncludesSelf()
        ? NSControlStateValueOn : NSControlStateValueOff;
    CQMigrateReceiptPreferences();
    BOOL enabled = [self antiRevokeEnabled];
    BOOL tipEnabled = [self recallTipEnabled];
    BOOL supportsTip = [self currentProfileSupportsRecallTip];
    NSError *error = nil;
    CQPatchState state = CQRecallTipIsInstalled()
        ? CQPatchStateApplied
        : CQCurrentProcessPatchState(&error);

    NSString *statusLabel = nil;
    NSString *statusDetail = nil;
    const CQPatchProfile *statusProfile = CQCurrentProcessProfile(nil);
    BOOL antiRevokeSite = statusProfile && statusProfile->patchAddress != 0;
    if (statusProfile && !antiRevokeSite) {
        // 构建已登记，但防撤回 cbz 对不上。不要报“字节不匹配”或“重试中”。
        statusLabel = enabled ? @"异常" : @"正常";
        statusDetail = @"防撤回未登记";
    } else switch (state) {
        case CQPatchStateApplied:
            // 防撤回（静默或带提示）已生效，插件工作正常。
            statusLabel = @"正常";
            statusDetail = @"防撤回已生效";
            break;
        case CQPatchStatePristine:
            statusLabel = enabled ? @"异常" : @"正常";
            statusDetail = enabled ? @"防撤回未生效，重试中" : @"防撤回已关闭";
            break;
        case CQPatchStateInvalidBytes:
            statusLabel = @"异常";
            statusDetail = @"补丁点字节不匹配";
            break;
        case CQPatchStateUnavailable:
        default:
            statusLabel = @"异常";
            statusDetail = error.localizedDescription ?: @"不支持当前微信构建";
            break;
    }
    self.statusItem.value = statusLabel;
    self.statusItem.toolTip = statusDetail;
    self.versionItem.title = [NSString stringWithFormat:@"插件 %@（%@）", kCQPluginVersion, statusLabel];

    // 未登记防撤回时，开着的开关仍要能关掉；关掉之后置灰，避免再点开去写不存在的补丁。
    // 完全没有版本配置时保持置灰。
    BOOL available = !statusProfile ? NO
        : (antiRevokeSite ? (state != CQPatchStateUnavailable) : enabled);
    self.toggleItem.state = enabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.toggleItem.enabled = available;
    self.tipItem.state = tipEnabled ? NSControlStateValueOn : NSControlStateValueOff;
    self.tipItem.enabled = supportsTip && enabled && available;
    self.contentItem.state = [self recallContentEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    self.contentItem.enabled = tipEnabled && supportsTip && enabled;
    self.templateItem.enabled = tipEnabled && supportsTip && enabled;
    const CQPatchProfile *notifyProfile = CQCurrentProcessProfile(nil);
    BOOL notifyAvailable = enabled && CQRecallNotifySupportsProfile(notifyProfile);
    BOOL originalForward = CQRecallNotifySupportsOriginalForward(notifyProfile);
    self.recallNotifyItem.state = CQRecallNotifyMasterEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.recallNotifyItem.enabled = notifyAvailable;
    // 子项在总开关关闭时仍可勾，方便先选好去向。真正发送还要总开关打开。
    self.recallNotifySelfItem.state = CQRecallNotifySelfEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.recallNotifyTargetItem.buttonTitle = CQRecallNotifyTargetLabel();
    NSString *targetSession = CQRecallNotifyTargetSession();
    self.recallNotifyTargetItem.toolTip = [NSString stringWithFormat:@"接收会话为%@。\n%@",
        targetSession.length ? targetSession : @"自己",
        originalForward ? @"文字直接发送，其他支持的类型调用微信转发。" : @"当前版本仅发送文字通知。"];
    self.recallNotifyTargetItem.enabled = YES;
    self.recallNotifySessionItem.state = CQRecallNotifySessionEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.recallNotifyForwardItem.state = CQRecallNotifyForwardSelfEnabled() ? NSControlStateValueOn : NSControlStateValueOff;
    self.recallNotifySelfItem.enabled = notifyAvailable;
    self.recallNotifySessionItem.enabled = notifyAvailable;
    self.recallNotifyForwardItem.enabled = notifyAvailable;
    self.recallNotifyForwardItem.title = originalForward ? @"转发原消息给自己" : @"仅转发文字原文给自己";
    self.recallForwardTypesItem.enabled = notifyAvailable && originalForward;
    NSUInteger forwardTypeCount = CQRecallNotifyForwardTypes().count;
    self.recallForwardTypesItem.buttonTitle = forwardTypeCount
        ? [NSString stringWithFormat:@"已选 %lu 项…", (unsigned long)forwardTypeCount] : @"选择…";
    self.recallNotifyTemplateItem.enabled = notifyAvailable;
    self.recallNotifyContactsItem.state = CQContactNameNotifyEnabled()
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.recallNotifyContactsItem.enabled = notifyAvailable;
    self.recallNotifyContactsPickerItem.enabled = YES;
    self.voiceForwardItem.state = [self voiceForwardEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    // 语音转发独立于防撤回。只看当前构建有没有登记气泡菜单入口。
    self.voiceForwardItem.enabled = [self currentProfileSupportsVoiceForward];
    self.favoriteVoiceItem.state = [self favoriteVoiceEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    self.favoriteVoiceItem.enabled = [self currentProfileSupportsFavoriteVoice];
    self.accountProfileItem.state = [NSUserDefaults.standardUserDefaults boolForKey:kCQAccountProfilesEnabledKey]
        ? NSControlStateValueOn : NSControlStateValueOff;
    const BOOL interfaceSupported = CQInterfaceSupportsProfile(CQCurrentProcessProfile(nil));
    for (NSMenuItem *item in self.interfaceItems) {
        item.state = CQInterfaceOptionEnabled(item.tag) ? NSControlStateValueOn : NSControlStateValueOff;
        item.enabled = interfaceSupported;
    }
    BOOL supportsVoiceAutoText = [self currentProfileSupportsVoiceAutoText];
    BOOL voiceAutoPrivateOn = [self voiceAutoTextPrivateEnabled];
    BOOL voiceAutoGroupOn = [self voiceAutoTextGroupEnabled];
    BOOL voiceAutoIgnoreOn = [self voiceAutoTextIgnoreSelfEnabled];
    NSString *voiceAutoUnsupported = @"当前微信版本还没有登记语音自动转文字";
    self.voiceAutoTextPrivateItem.state = voiceAutoPrivateOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.voiceAutoTextGroupItem.state = voiceAutoGroupOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.voiceAutoTextIgnoreSelfItem.state = voiceAutoIgnoreOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    // 未登记时置灰。已经打开的仍可点，方便关掉写不进去的钩子。
    self.voiceAutoTextPrivateItem.enabled = supportsVoiceAutoText || voiceAutoPrivateOn;
    self.voiceAutoTextGroupItem.enabled = supportsVoiceAutoText || voiceAutoGroupOn;
    self.voiceAutoTextIgnoreSelfItem.enabled = supportsVoiceAutoText || voiceAutoIgnoreOn;
    self.voiceAutoTextPrivateItem.toolTip = supportsVoiceAutoText
        ? @"私聊语音自动使用微信的「转文字」"
        : voiceAutoUnsupported;
    self.voiceAutoTextGroupItem.toolTip = supportsVoiceAutoText
        ? @"群聊语音自动使用微信的「转文字」"
        : voiceAutoUnsupported;
    self.voiceAutoTextIgnoreSelfItem.toolTip = supportsVoiceAutoText
        ? @"打开后，自己发出的语音不会自动转文字"
        : voiceAutoUnsupported;
    BOOL supportsMessageRepeat = [self currentProfileSupportsMessageRepeat];
    self.messageRepeatItem.state = (supportsMessageRepeat && [self messageRepeatEnabled])
        ? NSControlStateValueOn : NSControlStateValueOff;
    // 复读依赖已登记构建的长按菜单收口和动作对象布局；未登记构建置灰。
    self.messageRepeatItem.enabled = supportsMessageRepeat;

    BOOL emoticonSaveOn = [self emoticonSaveEnabled];
    self.emoticonSaveItem.state = (supportsMessageRepeat && emoticonSaveOn)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.emoticonSaveItem.enabled = supportsMessageRepeat || emoticonSaveOn;
    self.emoticonSaveItem.toolTip = @"右键聊天中的表情包，点击「保存本地」即可导出原图或动图";

    BOOL menuIconFillOn = [self menuIconFillEnabled];
    self.menuIconFillItem.state = (supportsMessageRepeat && menuIconFillOn)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.menuIconFillItem.enabled = supportsMessageRepeat || menuIconFillOn;
    self.menuIconFillItem.toolTip = @"为聊天右键菜单中微信未配置的条目（复制、多选、提醒、访达、另存为等）补齐原生图标，若新版微信已自带可关闭";

    BOOL messageDecryptOn = [self messageDecryptEnabled];
    self.messageDecryptItem.state = (supportsMessageRepeat && messageDecryptOn)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageDecryptItem.enabled = supportsMessageRepeat || messageDecryptOn;
    BOOL supportsMultiSelect = [self currentProfileSupportsMultiSelectLimit];
    self.multiSelectLimitItem.state = (supportsMultiSelect && [self multiSelectLimitEnabled])
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.multiSelectLimitItem.enabled = supportsMultiSelect;
    self.multiSelectLimitItem.toolTip = supportsMultiSelect
        ? @"可以选择并转发超过 100 条。提示和条数判断不再读对象里旧的 100。"
        : @"当前微信版本还不支持多选突破 100 条";
    BOOL supportsForwardLimit = [self currentProfileSupportsForwardLimit];
    self.forwardLimitItem.state = (supportsForwardLimit && [self forwardLimitEnabled])
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.forwardLimitItem.enabled = supportsForwardLimit;
    self.forwardLimitItem.toolTip = supportsForwardLimit
        ? @"转发选择会话不设上限，不再停在 9 个聊天。重新打开转发窗口后生效。"
        : @"当前微信版本还不支持转发突破上限";
    BOOL supportsAutoMerge = [self currentProfileSupportsAutoMerge];
    BOOL autoMergeOn = [self autoMergeEnabled];
    self.autoMergeItem.state = (supportsAutoMerge && autoMergeOn)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.autoMergeItem.enabled = supportsAutoMerge || autoMergeOn;
    self.autoMergeItem.toolTip = supportsAutoMerge
        ? @"发送 2 张及以上图片或视频时自动显示并默认勾选「发送后合并展示照片」，多图多媒体直接合并发送；仍可手动取消勾选。"
        : @"当前微信版本还不支持自动勾选合并";
    BOOL supportsIDSearch = [self currentProfileSupportsIDSearch];
    BOOL idSearchOn = [self idSearchEnabled];
    self.idSearchItem.state = (supportsIDSearch && idSearchOn)
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.idSearchItem.enabled = supportsIDSearch || idSearchOn;
    self.idSearchItem.toolTip = supportsIDSearch
        ? @"在搜索框直接输入好友 wxid 或群 ID（至少 4 个字符）也能搜出结果，不影响原微信号搜索。"
        : @"当前微信版本还不支持原始 ID 搜索";
    BOOL supportsMessageFold = [self currentProfileSupportsMessageFold];
    BOOL messageFoldOn = [self messageNoFoldEnabled];
    self.messageFoldItem.state = messageFoldOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageFoldItem.enabled = supportsMessageFold || messageFoldOn;
    self.messageFoldItem.toolTip = supportsMessageFold
        ? @"长消息显示全文，不再收成开头几个字和「…更多」。重新进入会话后生效。"
        : @"当前微信版本还不支持禁用消息折叠";
    BOOL supportsCommentRepeat = [self currentProfileSupportsCommentRepeat];
    self.commentRepeatItem.state = (supportsCommentRepeat && [self commentRepeatEnabled])
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.commentRepeatItem.enabled = supportsCommentRepeat;

    BOOL receiveSupported = CQAutoReceiveSupportsProfile(statusProfile);
    BOOL privatePackets = receiveSupported && CQAutoReceiveEnabledForKey(kCQRedPacketPrivateKey);
    BOOL groupPackets = receiveSupported && CQAutoReceiveEnabledForKey(kCQRedPacketGroupKey);
    self.redPacketPrivateItem.state = privatePackets ? NSControlStateValueOn : NSControlStateValueOff;
    self.redPacketGroupItem.state = groupPackets ? NSControlStateValueOn : NSControlStateValueOff;
    self.redPacketPrivateItem.enabled = receiveSupported;
    self.redPacketGroupItem.enabled = receiveSupported;
    BOOL transferSupported = CQTransferReceiveSupportsProfile(statusProfile);
    BOOL privateTransfers = transferSupported && CQAutoReceiveEnabledForKey(kCQTransferPrivateAccountKey);
    BOOL groupTransfers = transferSupported && CQAutoReceiveEnabledForKey(kCQTransferGroupAccountKey);
    self.transferPrivateItem.state = privateTransfers ? NSControlStateValueOn : NSControlStateValueOff;
    self.transferGroupItem.state = groupTransfers ? NSControlStateValueOn : NSControlStateValueOff;
    self.transferPrivateItem.enabled = transferSupported;
    self.transferGroupItem.enabled = transferSupported;

    NSString *packetStatus = CQAutoReceiveStatusText(NO);
    NSString *transferStatus = CQAutoReceiveStatusText(YES);
    self.redPacketPrivateItem.toolTip = packetStatus.length
        ? packetStatus : @"收到私聊红包后自动领取";
    self.redPacketGroupItem.toolTip = packetStatus.length
        ? packetStatus : @"收到群聊红包后自动领取";
    self.transferPrivateItem.toolTip = transferStatus.length
        ? transferStatus : @"收到私聊转账后自动收款";
    self.transferGroupItem.toolTip = transferStatus.length
        ? transferStatus : @"收到群聊转账后自动收款";
    NSString *delayTip = [NSString stringWithFormat:@"当前延迟 %lld 毫秒",
        (long long)CQAutoReceiveDelayMilliseconds()];
    self.autoReceiveDelayItem.toolTip = delayTip;
    NSString *packetReply = CQAutoReceiveReplyText(NO);
    self.autoReceivePacketReplyItem.toolTip = packetReply.length
        ? [@"红包自动回复：" stringByAppendingString:packetReply] : @"未启用红包自动回复";
    NSString *transferReply = CQAutoReceiveReplyText(YES);
    self.autoReceiveTransferReplyItem.toolTip = transferReply.length
        ? [@"转账自动回复：" stringByAppendingString:transferReply] : @"未启用转账自动回复";

    BOOL supportsMessageBlock = [self currentProfileSupportsMessageBlock];
    BOOL messageBlockOn = [self messageBlockEnabled];
    self.messageBlockItem.state = messageBlockOn
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageBlockItem.enabled = supportsMessageBlock || messageBlockOn;
    NSString *frontSession = CQOriginalIDFrontValue();
    BOOL frontBlocked = frontSession.length > 0 &&
                        CQMessageBlockIsSessionBlocked(frontSession);
    self.messageBlockCurrentItem.state = frontBlocked
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageBlockCurrentItem.enabled = supportsMessageBlock && messageBlockOn &&
                                            frontSession.length > 0;
    self.messageBlockPickerItem.enabled = supportsMessageBlock;
    NSUInteger blockedCount = CQMessageBlockSessions().count;
    self.messageBlockPickerItem.toolTip = blockedCount == 0
        ? @"从最近会话里勾选联系人或群，也可以手填用户名"
        : [NSString stringWithFormat:@"已屏蔽 %lu 个会话", (unsigned long)blockedCount];
    BOOL allMessageTypes = CQMessageBlockSelectedTypes().count == 0;
    self.messageBlockAllTypesItem.state = allMessageTypes
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageBlockAllTypesItem.enabled = supportsMessageBlock;
    NSArray<NSString *> *selectedTypes = CQMessageBlockSelectedTypes();
    for (NSMenuItem *row in self.messageBlockTypeItems) {
        NSString *key = [row.representedObject isKindOfClass:[NSString class]]
            ? row.representedObject : @"";
        BOOL typeOn = allMessageTypes || [selectedTypes containsObject:key];
        row.state = typeOn ? NSControlStateValueOn : NSControlStateValueOff;
        row.enabled = supportsMessageBlock;
    }
    self.messageBlockShowTipItem.state = CQMessageBlockShowTip()
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.messageBlockShowTipItem.enabled = supportsMessageBlock;
    self.messageBlockShowTipItem.toolTip = CQMessageBlockShowTip()
        ? @"被屏蔽的消息会变成一条灰字提示，写进这个会话。"
        : @"关闭时直接丢掉，会话里不留痕迹。";
    if (frontSession.length == 0) {
        self.messageBlockCurrentItem.title = @"屏蔽当前会话（未选择）";
        self.messageBlockCurrentItem.toolTip = @"先打开一个联系人或群聊";
    } else {
        NSString *frontName = CQContactNameDisplay(frontSession);
        if (frontName.length == 0) frontName = frontSession;
        self.messageBlockCurrentItem.title = @"屏蔽当前会话";
        self.messageBlockCurrentItem.toolTip = [NSString stringWithFormat:
            @"%@\n%@", frontName, frontSession];
    }
    self.avatarToggleItem.state = [self avatarRoundEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    // 容器行也要反映开关状态（用户期望：开启即打勾）。
    // 圆角头像开关始终可点：已登记构建会装形状钩子，未登记构建只保存偏好。
    self.avatarToggleItem.enabled = YES;
    const NSInteger avatarRadius = CQAvatarRoundRadiusPercent();
    self.avatarSlider.integerValue = avatarRadius;
    self.avatarValue.stringValue = [NSString stringWithFormat:@"%ld", (long)avatarRadius];
    self.groupLeaveItem.state = [self groupLeaveEnabled] ? NSControlStateValueOn : NSControlStateValueOff;
    self.screenCaptureItem.state = [self screenCaptureBypassEnabled]
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.screenCaptureItem.enabled = YES;
    self.autoUpdateItem.state = [self autoUpdateDisabled]
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.autoUpdateItem.enabled = YES;
    // 退群监控复用消息捕获的收口 Hook，只在登记了收口几何信息的构建上可用
    // （与语音转发同一门控策略：没有登记就置灰，绝不猜测地址）。
    BOOL supportsGroupLeave = [self currentProfileSupportsGroupLeave];
    BOOL groupLeaveOn = [self groupLeaveEnabled];
    // 构建还不支持时，已经打开的开关仍要能关掉。置灰会把点击直接吃掉。
    self.groupLeaveItem.enabled = supportsGroupLeave || groupLeaveOn;
    self.groupLeaveTemplateItem.enabled = supportsGroupLeave;
    BOOL groupLeaveNotifyAvailable = [self groupLeaveEnabled] && supportsGroupLeave &&
                                     CQRecallNotifySupportsProfile(notifyProfile);
    self.groupLeaveNotifySessionItem.state = CQRecallNotifyLeaveSessionEnabled()
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.groupLeaveNotifySelfItem.state = CQRecallNotifyLeaveSelfEnabled()
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.groupLeaveNotifySessionItem.enabled = groupLeaveNotifyAvailable;
    self.groupLeaveNotifySelfItem.enabled = groupLeaveNotifyAvailable;
    BOOL supportsOriginalID = [self currentProfileSupportsOriginalID];
    self.originalIDToggleItem.state = (supportsOriginalID && [self originalIDEnabled])
        ? NSControlStateValueOn : NSControlStateValueOff;
    self.originalIDToggleItem.enabled = supportsOriginalID;
    self.petSizeItem.enabled = supportsOriginalID;
    if (self.petSizeSlider) {
        self.petSizeSlider.enabled = supportsOriginalID;
        CGFloat size = CQFloatingIDFontSize();
        if (fabs(self.petSizeSlider.doubleValue - size) >= 0.5) {
            self.petSizeSlider.doubleValue = size;
        }
        NSView *value = [self.petSizeSlider.superview viewWithTag:91];
        if ([value isKindOfClass:[NSTextField class]]) {
            ((NSTextField *)value).stringValue = [NSString stringWithFormat:@"%.0f", size];
        }
    }
    self.petHueItem.enabled = supportsOriginalID;
    if (self.petHueSlider) {
        self.petHueSlider.enabled = supportsOriginalID;
        CGFloat hue = CQFloatingIDHue();
        if (fabs(self.petHueSlider.doubleValue - hue) >= 0.5) {
            self.petHueSlider.doubleValue = hue;
        }
        self.petHueSwatch.fillColor = CQFloatingIDHueColor(hue);
    }
    [self refreshOtherApps];
    [self.panel reload];
}

- (void)refreshOtherApps {
    for (NSMenuItem *row in self.otherAppItems) {
        NSString *identifier = [row.representedObject isKindOfClass:[NSString class]]
            ? row.representedObject : nil;
        const CQOtherAppSpec *spec = CQOtherAppSpecForIdentifier(identifier);
        if (!spec) continue;
        BOOL installed = CQOtherAppIsInstalled(spec);
        BOOL on = installed && CQOtherAppEnabled(spec);
        row.state = on ? NSControlStateValueOn : NSControlStateValueOff;
        row.enabled = installed;
        row.toolTip = CQOtherAppTooltip(spec);
    }
    NSError *syncError = nil;
    if (![self CQ_syncOtherApps:&syncError] && syncError) {
        os_log_error(CQLog(), "other apps sync: %{public}@", syncError.localizedDescription);
    }
}

- (BOOL)CQ_syncOtherApps:(NSError **)error {
    return CQOtherAppsRequestSyncIfSelectionChanged(error);
}

- (void)showFailureTitle:(NSString *)title error:(NSError *)error {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = title;
    alert.informativeText = error.localizedDescription ?: @"未知错误";
    [alert runModal];
}

- (void)toggleAntiRevoke:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    NSError *error = nil;
    BOOL ok = NO;
    if (enable) {
        [self setAntiRevokeEnabled:YES];
        ok = [self applyConfiguredMode:&error];
    } else {
        NSError *tipError = nil;
        if (!CQRecallTipUninstall(&tipError)) {
            error = tipError;
        } else {
            ok = CQRestoreAntiRevokePatch(&error);
            if (ok) [self setAntiRevokeEnabled:NO];
            // 收口 Hook 是否保留（退群监控/原始 ID 记录可能仍需要）由 sync 裁决。
            [self syncMessageCapture:nil];
        }
    }

    if (!ok) {
        if (enable) [self setAntiRevokeEnabled:NO];
        [self showFailureTitle:enable ? @"无法开启防撤回" : @"无法恢复微信行为" error:error];
        [self refreshState];
        return;
    }

    [self refreshState];
    os_log_info(CQLog(), "anti-revoke changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleRecallTip:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setRecallTipEnabled:enable];
    NSError *error = nil;
    if ([self antiRevokeEnabled] && ![self applyConfiguredMode:&error]) {
        // 失败时恢复原偏好，避免“开关已关但 Hook 仍在”的不一致。
        [self setRecallTipEnabled:!enable];
        [self syncMessageCapture:nil];
        [self showFailureTitle:@"显示撤回提示切换失败" error:error];
    }
    [self refreshState];
}

- (void)toggleRecallContent:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    // 提示文案在每次撤回到达时实时读取默认值，这里只需保存，无需重装补丁。
    [self setRecallContentEnabled:enable];
    [self refreshState];
}

- (void)editRecallTemplate:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"自定义撤回格式";
    alert.informativeText =
        @"可用变量：{name} 撤回人　{time} 撤回时间（秒）　{content} 内容（前 20 字）\n"
        @"{wxid} 对方 wxid　{session} 会话 ID　{group} 群名\n"
        @"关闭“显示撤回内容”时，含 {content} 的整行会被去掉。读不到群名时，含 {group} 的整行也会去掉。\n"
        @"灰色气泡由微信渲染，无法改字体颜色，可用 emoji 增色。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"恢复默认"];
    [alert addButtonWithTitle:@"取消"];

    NSTextView *editor = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    editor.string = CQRecallTipStoredTemplate();
    editor.font = [NSFont userFixedPitchFontOfSize:12];
    editor.autoresizingMask = NSViewWidthSizable;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.documentView = editor;
    alert.accessoryView = scroll;

    NSModalResponse response = [alert runModal];
    if (response == NSAlertFirstButtonReturn) {
        CQRecallTipSetStoredTemplate(editor.string);
        os_log_info(CQLog(), "recall tip template updated (%{public}lu chars)",
                    (unsigned long)editor.string.length);
    } else if (response == NSAlertSecondButtonReturn) {
        CQRecallTipSetStoredTemplate(nil);
    }
}

- (void)applyRecallNotifyChange:(BOOL)enabling
                   failureTitle:(NSString *)title
                         revert:(void (^)(void))revert {
    if (enabling && [self antiRevokeEnabled] && CQRecallNotifyWantsCapture()) {
        NSError *error = nil;
        if (!CQRecallNotifyPrepare(&error)) {
            NSString *message = error.localizedDescription ?: @"";
            if (![message containsString:@"尚未加载"]) {
                if (revert) revert();
                [self syncMessageCapture:nil];
                [self showFailureTitle:title error:error];
                [self refreshState];
                return;
            }
        }
    }
    [self syncMessageCapture:nil];
    [self refreshState];
}

- (void)toggleRecallNotify:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    CQRecallNotifySetMasterEnabled(enable);
    [self applyRecallNotifyChange:enable failureTitle:@"无法开启撤回消息通知" revert:^{
        CQRecallNotifySetMasterEnabled(NO);
    }];
    os_log_info(CQLog(), "recall notify changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleRecallNotifySelf:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    CQRecallNotifySetSelfEnabled(enable);
    [self applyRecallNotifyChange:enable && CQRecallNotifyMasterEnabled()
                     failureTitle:@"无法开启撤回消息通知"
                           revert:^{
        CQRecallNotifySetSelfEnabled(!enable);
    }];
}

- (void)selectRecallNotifyTarget:(NSMenuItem *)sender {
    NSString *value = [sender.representedObject isKindOfClass:[NSString class]]
        ? sender.representedObject : @"";
    if (!CQRecallNotifySetTargetSession(value.length ? value : nil)) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleWarning;
        alert.messageText = @"接收会话无效";
        alert.informativeText = @"请选择最近会话，或输入 wxid / 数字@chatroom。";
        [alert runModal];
        return;
    }
    CQConfigStoreBumpRevision();
    [self refreshState];
    os_log_info(CQLog(), "recall notify target changed (%{public}lu chars)",
                (unsigned long)value.length);
}

- (void)promptRecallNotifyTarget:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"选择接收会话";
    alert.informativeText = [NSString stringWithFormat:@"输入 wxid 或数字@chatroom。留空恢复“通知给自己”。\n%@",
        CQRecallNotifySupportsOriginalForward(CQCurrentProcessProfile(nil))
            ? @"文字撤回直接发送文字通知，其他支持的类型调用微信转发。"
            : @"当前版本仅发送文字通知。"];
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];

    NSTextField *field = [[NSTextField alloc] initWithFrame:NSMakeRect(0, 0, 360, 24)];
    field.placeholderString = @"例如 wxid_abcde 或 123456@chatroom";
    field.stringValue = CQRecallNotifyTargetSession();
    alert.accessoryView = field;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    if (!CQRecallNotifySetTargetSession(field.stringValue)) {
        NSAlert *errorAlert = [[NSAlert alloc] init];
        errorAlert.alertStyle = NSAlertStyleWarning;
        errorAlert.messageText = @"接收会话无效";
        errorAlert.informativeText = @"需要 5 到 128 位的 wxid，或数字@chatroom。文件传输助手不能作为目标。";
        [errorAlert runModal];
        return;
    }
    CQConfigStoreBumpRevision();
    [self refreshState];
    os_log_info(CQLog(), "recall notify target entered manually");
}

- (void)toggleRecallNotifySession:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    CQRecallNotifySetSessionEnabled(enable);
    [self applyRecallNotifyChange:enable && CQRecallNotifyMasterEnabled()
                     failureTitle:@"无法开启撤回消息通知"
                           revert:^{
        CQRecallNotifySetSessionEnabled(!enable);
    }];
}

- (void)toggleNotifyContacts:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    CQContactNameSetNotifyEnabled(enable);
    CQConfigStoreBumpRevision();
    [self applyRecallNotifyChange:enable && CQRecallNotifyMasterEnabled()
                     failureTitle:@"无法开启撤回消息通知"
                           revert:^{
        CQContactNameSetNotifyEnabled(!enable);
        CQConfigStoreBumpRevision();
    }];
    os_log_info(CQLog(), "recall notify contacts changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)presentNotifyContacts:(id)sender {
    (void)sender;
    CQContactPickerPresentForNotify();
}

- (void)exportConfig:(id)sender {
    (void)sender;
    CQConfigStorePresentExport(kCQPluginVersion);
}

- (void)importConfig:(id)sender {
    (void)sender;
    CQConfigStorePresentImport();
}

- (void)toggleRecallNotifyForward:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    CQRecallNotifySetForwardSelfEnabled(enable);
    [self applyRecallNotifyChange:enable && CQRecallNotifyMasterEnabled()
                     failureTitle:@"无法开启撤回消息通知"
                           revert:^{
        CQRecallNotifySetForwardSelfEnabled(!enable);
    }];
}

- (void)chooseRecallForwardTypes:(id)sender {
    (void)sender;
    static NSArray<NSArray *> *const kTypes = @[
        @[@3, @"图片"], @[@34, @"语音"], @[@43, @"视频"], @[@47, @"表情"],
        @[@42, @"名片"], @[@48, @"位置"], @[@49, @"文件、链接、小程序等"],
    ];
    NSAlert *alert = [[NSAlert alloc] init];
    alert.messageText = @"撤回后原样转发哪些类型";
    alert.informativeText =
        @"勾选的类型会调用微信转发，把原消息发到接收会话；没勾选的只发文字通知。文字消息始终发文字通知。\n"
        @"实验功能：图片、视频、文件要在撤回前已经收下来，否则可能转发失败，失败时会改发文字通知。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"取消"];
    NSSet<NSNumber *> *chosen = [NSSet setWithArray:CQRecallNotifyForwardTypes()];
    NSStackView *stack = [[NSStackView alloc] initWithFrame:NSMakeRect(0, 0, 300, 24 * kTypes.count)];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 6;
    NSMutableArray<NSButton *> *boxes = [NSMutableArray array];
    for (NSArray *entry in kTypes) {
        NSButton *box = [NSButton checkboxWithTitle:entry[1] target:nil action:nil];
        box.tag = [entry[0] integerValue];
        box.state = [chosen containsObject:entry[0]] ? NSControlStateValueOn : NSControlStateValueOff;
        [stack addArrangedSubview:box];
        [boxes addObject:box];
    }
    alert.accessoryView = stack;
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    NSMutableArray<NSNumber *> *types = [NSMutableArray array];
    for (NSButton *box in boxes) {
        if (box.state == NSControlStateValueOn) [types addObject:@(box.tag)];
    }
    CQRecallNotifySetForwardTypes(types);
    [self refreshState];
}

- (void)editRecallNotifyTemplate:(id)sender {
    (void)sender;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"自定义通知格式";
    alert.informativeText =
        @"这条通知和灰色撤回提示是两套文案。\n"
        @"可用变量：{name} 撤回人　{time} 撤回时间　{content} 完整内容\n"
        @"{wxid} 对方 wxid　{session} 会话 ID　{group} 群名\n"
        @"内容为空时，含 {content} 的整行会被去掉。读不到群名时，含 {group} 的整行也会去掉。内容不会截成 20 字。\n"
        @"需要同时打开「显示撤回提示」。文字通知要等开关打开后，有一条文字消息经过收口，才能发出。\n"
        @"“通知给自己”收到文字撤回时直接发这条文字；图片、语音等支持类型改为微信官方转发。";
    [alert addButtonWithTitle:@"保存"];
    [alert addButtonWithTitle:@"恢复默认"];
    [alert addButtonWithTitle:@"取消"];

    NSTextView *editor = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    editor.string = CQRecallNotifyStoredTemplate();
    editor.font = [NSFont userFixedPitchFontOfSize:12];
    editor.autoresizingMask = NSViewWidthSizable;
    NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 360, 110)];
    scroll.hasVerticalScroller = YES;
    scroll.borderType = NSBezelBorder;
    scroll.documentView = editor;
    alert.accessoryView = scroll;

    NSModalResponse response = [alert runModal];
    if (response == NSAlertFirstButtonReturn) {
        CQRecallNotifySetStoredTemplate(editor.string);
        os_log_info(CQLog(), "recall notice template updated (%{public}lu chars)",
                    (unsigned long)editor.string.length);
    } else if (response == NSAlertSecondButtonReturn) {
        CQRecallNotifySetStoredTemplate(nil);
    }
}

- (void)openLinkRules:(id)sender {
    (void)sender;
    CQRuleWindowPresentLinks();
}

- (void)toggleAccountProfiles:(NSMenuItem *)sender {
    [NSUserDefaults.standardUserDefaults setBool:!CQMenuItemChecked(sender)
                                          forKey:kCQAccountProfilesEnabledKey];
    [self refreshState];
}

- (void)toggleInterfaceOption:(NSMenuItem *)sender {
    const BOOL enable = !CQInterfaceOptionEnabled(sender.tag);
    CQInterfaceSetOption(sender.tag, enable);
    NSError *error = nil;
    if (![self syncInterface:&error] && ![error.localizedDescription containsString:@"尚未加载"]) {
        CQInterfaceSetOption(sender.tag, !enable);
        [self showFailureTitle:@"无法更改界面设置" error:error];
    }
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)toggleFavoriteVoice:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setFavoriteVoiceEnabled:enable];
    NSError *error = nil;
    if (![self syncFavoriteVoice:&error]) {
        BOOL pending = [error.localizedDescription containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setFavoriteVoiceEnabled:NO];
            [self showFailureTitle:@"无法开启收藏语音转发" error:error];
        } else if (!enable) {
            [self setFavoriteVoiceEnabled:YES];
            [self showFailureTitle:@"无法关闭收藏语音转发" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "favorite voice changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleVoiceForward:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setVoiceForwardEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncVoiceForward:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setVoiceForwardEnabled:NO];
            [self syncVoiceForward:nil];
            [self showFailureTitle:@"无法开启语音转发" error:error];
        } else if (!enable) {
            [self setVoiceForwardEnabled:YES];
            [self showFailureTitle:@"无法关闭语音转发" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "voice forward changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)setVoiceAutoTextEnabled:(BOOL)enabled forKey:(NSString *)key {
    [[NSUserDefaults standardUserDefaults] setBool:enabled forKey:key];
}

- (void)toggleVoiceAutoTextKey:(NSString *)key
                        sender:(NSMenuItem *)sender
                     onFailure:(NSString *)onFailure
                    offFailure:(NSString *)offFailure {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setVoiceAutoTextEnabled:enable forKey:key];
    NSError *error = nil;
    BOOL ok = [self syncVoiceAutoText:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setVoiceAutoTextEnabled:NO forKey:key];
            [self syncVoiceAutoText:nil];
            [self showFailureTitle:onFailure error:error];
        } else if (!enable) {
            [self setVoiceAutoTextEnabled:YES forKey:key];
            [self showFailureTitle:offFailure error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "voice auto text %{public}@ enabled=%{public}d ok=%{public}d",
                key, enable ? 1 : 0, ok ? 1 : 0);
}

- (void)toggleVoiceAutoTextPrivate:(NSMenuItem *)sender {
    [self toggleVoiceAutoTextKey:kCQVoiceAutoTextPrivateEnabledKey
                          sender:sender
                       onFailure:@"无法开启私聊语音自动转文字"
                      offFailure:@"无法关闭私聊语音自动转文字"];
}

- (void)toggleVoiceAutoTextGroup:(NSMenuItem *)sender {
    [self toggleVoiceAutoTextKey:kCQVoiceAutoTextGroupEnabledKey
                          sender:sender
                       onFailure:@"无法开启群聊语音自动转文字"
                      offFailure:@"无法关闭群聊语音自动转文字"];
}

- (void)toggleVoiceAutoTextIgnoreSelf:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setVoiceAutoTextEnabled:enable forKey:kCQVoiceAutoTextIgnoreSelfEnabledKey];
    [self refreshState];
    os_log_info(CQLog(), "voice auto text ignore-self enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleMessageRepeat:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setMessageRepeatEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMessageRepeat:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMessageRepeatEnabled:NO];
            [self syncMessageRepeat:nil];
            [self showFailureTitle:@"无法开启消息复读" error:error];
        } else if (!enable) {
            [self setMessageRepeatEnabled:YES];
            [self showFailureTitle:@"无法关闭消息复读" error:error];
        }
    }
    [self syncMessageCapture:nil];
    [self refreshState];
    os_log_info(CQLog(), "message repeat changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)openFavorites:(NSMenuItem *)sender {
    (void)sender;
    CQPresentFavorites();
}

- (void)toggleEmoticonSave:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setEmoticonSaveEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncEmoticonSave:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setEmoticonSaveEnabled:NO];
            [self syncEmoticonSave:nil];
            [self showFailureTitle:@"无法开启表情保存本地" error:error];
        } else if (!enable) {
            [self setEmoticonSaveEnabled:YES];
            [self showFailureTitle:@"无法关闭表情保存本地" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "emoticon save changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleMenuIconFill:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setMenuIconFillEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMenuIconFill:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMenuIconFillEnabled:NO];
            [self syncMenuIconFill:nil];
            [self showFailureTitle:@"无法开启补全菜单图标" error:error];
        } else if (!enable) {
            [self setMenuIconFillEnabled:YES];
            [self showFailureTitle:@"无法关闭补全菜单图标" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "menu icon fill changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleMessageDecrypt:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setMessageDecryptEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMessageDecrypt:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMessageDecryptEnabled:NO];
            [self syncMessageDecrypt:nil];
            [self showFailureTitle:@"无法开启消息解密" error:error];
            [self refreshState];
            return;
        } else if (!enable) {
            [self setMessageDecryptEnabled:YES];
            [self showFailureTitle:@"无法关闭消息解密" error:error];
            [self refreshState];
            return;
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "message decrypt changed enabled=%{public}d", enable ? 1 : 0);

    if (enable) {
        NSMenu *root = sender.menu;
        if (root) {
            while (root.supermenu) root = root.supermenu;
            [root cancelTracking];
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            NSAlert *alert = [[NSAlert alloc] init];
            alert.alertStyle = NSAlertStyleInformational;
            alert.messageText = @"已启用消息解密";
            alert.informativeText =
                @"可以解密 WCRefine 手机版的普通加密文件与消息（文字、图片、视频、文件）。\n\n"
                @"使用方式：\n"
                @"• 聊天中右键点击加密文字或已下载的加密文件，选择「解密」\n"
                @"• 或在「聊天工具 → 解密本地文件」中直接选取本地加密文件\n\n"
                @"注：指定用户加密与密码加密仅支持在手机端解密。";
            [alert addButtonWithTitle:@"好"];
            [alert runModal];
        });
    }
}

- (void)decryptLocalFile:(id)sender {
    (void)sender;
    CQMessageDecryptPresentOpenFilePanel();
}

- (void)decryptClipboardText:(id)sender {
    (void)sender;
    CQMessageDecryptPresentClipboardText();
}

- (void)toggleMultiSelectLimit:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setMultiSelectLimitEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMultiSelectLimit:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMultiSelectLimitEnabled:NO];
            [self syncMultiSelectLimit:nil];
            [self showFailureTitle:@"无法开启多选突破" error:error];
        } else if (!enable) {
            [self setMultiSelectLimitEnabled:YES];
            if (![self syncMultiSelectLimit:nil]) {
                [self setMultiSelectLimitEnabled:NO];
                [self syncMultiSelectLimit:nil];
            }
            [self showFailureTitle:@"无法关闭多选突破" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "multi-select limit changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleForwardLimit:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setForwardLimitEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncForwardLimit:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setForwardLimitEnabled:NO];
            [self syncForwardLimit:nil];
            [self showFailureTitle:@"无法开启转发突破上限" error:error];
        } else if (!enable) {
            [self setForwardLimitEnabled:YES];
            if (![self syncForwardLimit:nil]) {
                [self setForwardLimitEnabled:NO];
                [self syncForwardLimit:nil];
            }
            [self showFailureTitle:@"无法关闭转发突破上限" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "forward limit changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleAutoMerge:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setAutoMergeEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncAutoMerge:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setAutoMergeEnabled:NO];
            [self syncAutoMerge:nil];
            [self showFailureTitle:@"无法开启自动勾选合并" error:error];
        } else if (!enable) {
            [self setAutoMergeEnabled:YES];
            if (![self syncAutoMerge:nil]) {
                [self setAutoMergeEnabled:NO];
                [self syncAutoMerge:nil];
            }
            [self showFailureTitle:@"无法关闭自动勾选合并" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "auto merge changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleIDSearch:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setIDSearchEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncIDSearch:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setIDSearchEnabled:NO];
            [self syncIDSearch:nil];
            [self showFailureTitle:@"无法开启原始 ID 搜索" error:error];
        } else if (!enable) {
            [self setIDSearchEnabled:YES];
            [self showFailureTitle:@"无法关闭原始 ID 搜索" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "id search changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleMessageFold:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setMessageNoFoldEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMessageFold:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMessageNoFoldEnabled:NO];
            [self syncMessageFold:nil];
            [self showFailureTitle:@"无法开启禁用消息折叠" error:error];
        } else if (!enable) {
            [self setMessageNoFoldEnabled:YES];
            if (![self syncMessageFold:nil]) {
                [self setMessageNoFoldEnabled:NO];
                [self syncMessageFold:nil];
            }
            [self showFailureTitle:@"无法关闭禁用消息折叠" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "message fold changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleCommentRepeat:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setCommentRepeatEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncCommentRepeat:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setCommentRepeatEnabled:NO];
            [self syncCommentRepeat:nil];
            [self showFailureTitle:@"无法开启友圈评论复读" error:error];
        } else if (!enable) {
            [self setCommentRepeatEnabled:YES];
            [self showFailureTitle:@"无法关闭友圈评论复读" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "comment repeat changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)toggleMessageBlock:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setMessageBlockEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncMessageBlock:&error];
    if (!ok) {
        NSString *message = error.localizedDescription ?: @"";
        BOOL pending = [message containsString:@"尚未加载"];
        if (enable && !pending) {
            [self setMessageBlockEnabled:NO];
            [self syncMessageBlock:nil];
            [self showFailureTitle:@"无法开启消息屏蔽" error:error];
        } else if (!enable) {
            [self setMessageBlockEnabled:YES];
            [self syncMessageBlock:nil];
            if (!CQMessageBlockIsInstalled()) {
                [self setMessageBlockEnabled:NO];
                [self syncMessageBlock:nil];
            }
            [self showFailureTitle:@"无法关闭消息屏蔽" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "message block changed enabled=%{public}d", enable ? 1 : 0);
}

- (void)presentMessageBlockPicker:(id)sender {
    (void)sender;
    CQMessageBlockPresentPicker();
}

- (void)toggleMessageBlockAllTypes:(NSMenuItem *)sender {
    if (CQMenuItemChecked(sender)) {
        CQMessageBlockSetSelectedTypes(@[kCQMessageBlockTypeText]);
    } else {
        CQMessageBlockSetSelectedTypes(@[]);
    }
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)toggleMessageBlockType:(NSMenuItem *)sender {
    NSString *key = [sender.representedObject isKindOfClass:[NSString class]]
        ? sender.representedObject : @"";
    if (key.length == 0) return;
    BOOL turnOn = !CQMenuItemChecked(sender);
    NSMutableArray<NSString *> *selected = [CQMessageBlockSelectedTypes() mutableCopy];
    if (selected.count == 0) selected = [CQMessageBlockAllTypeKeys() mutableCopy];
    if (turnOn) {
        if (![selected containsObject:key]) [selected addObject:key];
    } else {
        [selected removeObject:key];
    }
    CQMessageBlockSetSelectedTypes(selected);
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)toggleCurrentSessionMessageBlock:(NSMenuItem *)sender {
    (void)sender;
    if (![self messageBlockEnabled]) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleInformational;
        alert.messageText = @"先打开消息屏蔽";
        alert.informativeText = @"先打开「消息屏蔽」，再选择要屏蔽的会话。";
        [alert runModal];
        return;
    }
    NSString *session = CQOriginalIDFrontValue();
    if (session.length == 0) {
        NSAlert *alert = [[NSAlert alloc] init];
        alert.alertStyle = NSAlertStyleInformational;
        alert.messageText = @"当前没有打开的聊天";
        alert.informativeText = @"先打开要屏蔽的联系人或群，再回来点这一项。";
        [alert runModal];
        return;
    }
    BOOL blocked = CQMessageBlockIsSessionBlocked(session);
    if (!CQMessageBlockSetSessionBlocked(session, !blocked)) {
        [self showFailureTitle:@"无法保存消息屏蔽设置"
                         error:[NSError errorWithDomain:@"Chunqing.MessageBlock"
                                                   code:2
                                               userInfo:@{NSLocalizedDescriptionKey:
                                                   @"会话 ID 无效，或屏蔽列表已达到上限。"}]];
        return;
    }
    CQConfigStoreBumpRevision();
    [self refreshState];
    os_log_info(CQLog(), "message block session changed blocked=%{public}d", blocked ? 0 : 1);
}

- (void)applySessionTypeChecksInMenu:(NSMenu *)menu session:(NSString *)session {
    BOOL custom = CQMessageBlockSessionUsesCustomTypes(session);
    NSArray<NSString *> *customTypes = custom ? CQMessageBlockCustomTypesForSession(session) : nil;
    BOOL globalAll = CQMessageBlockSelectedTypes().count == 0;
    NSArray<NSString *> *globalTypes = CQMessageBlockSelectedTypes();
    for (NSMenuItem *item in menu.itemArray) {
        if (item.action == @selector(toggleMessageBlockSessionFollowGlobal:)) {
            item.state = custom ? NSControlStateValueOff : NSControlStateValueOn;
        } else if (item.action == @selector(toggleMessageBlockSessionType:)) {
            NSString *key = [item.representedObject isKindOfClass:[NSDictionary class]]
                ? item.representedObject[@"type"] : @"";
            BOOL on = custom ? [customTypes containsObject:key]
                             : (globalAll || [globalTypes containsObject:key]);
            item.state = on ? NSControlStateValueOn : NSControlStateValueOff;
        } else {
            continue;
        }
    }
}

- (void)unblockMessageBlockSession:(NSMenuItem *)sender {
    NSString *session = [sender.representedObject isKindOfClass:[NSString class]]
        ? sender.representedObject : @"";
    if (session.length == 0) return;
    if (!CQMessageBlockSetSessionBlocked(session, NO)) {
        [self showFailureTitle:@"无法取消屏蔽"
                         error:[NSError errorWithDomain:@"Chunqing.MessageBlock"
                                                   code:2
                                               userInfo:@{NSLocalizedDescriptionKey:
                                                   @"这个会话没有从名单里去掉。"}]];
        return;
    }
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)toggleMessageBlockSessionFollowGlobal:(NSMenuItem *)sender {
    NSString *session = [sender.representedObject isKindOfClass:[NSString class]]
        ? sender.representedObject : @"";
    if (session.length == 0) return;
    if (CQMessageBlockSessionUsesCustomTypes(session)) {
        CQMessageBlockSetCustomTypesForSession(session, nil);
        CQConfigStoreBumpRevision();
    }
    [self applySessionTypeChecksInMenu:sender.menu session:session];
}

- (void)toggleMessageBlockSessionType:(NSMenuItem *)sender {
    NSDictionary *info = [sender.representedObject isKindOfClass:[NSDictionary class]]
        ? sender.representedObject : nil;
    NSString *session = [info[@"session"] isKindOfClass:[NSString class]] ? info[@"session"] : @"";
    NSString *key = [info[@"type"] isKindOfClass:[NSString class]] ? info[@"type"] : @"";
    if (session.length == 0 || key.length == 0) return;
    BOOL turnOn = !CQMenuItemChecked(sender);
    NSMutableArray<NSString *> *selected = nil;
    if (CQMessageBlockSessionUsesCustomTypes(session)) {
        selected = [CQMessageBlockCustomTypesForSession(session) mutableCopy] ?: [NSMutableArray array];
    } else if (CQMessageBlockSelectedTypes().count == 0) {
        selected = [CQMessageBlockAllTypeKeys() mutableCopy];
    } else {
        selected = [CQMessageBlockSelectedTypes() mutableCopy];
    }
    if (turnOn) {
        if (![selected containsObject:key]) [selected addObject:key];
    } else {
        [selected removeObject:key];
    }
    CQMessageBlockSetCustomTypesForSession(session, selected);
    CQConfigStoreBumpRevision();
    [self applySessionTypeChecksInMenu:sender.menu session:session];
}

- (void)toggleMessageBlockShowTip:(NSMenuItem *)sender {
    CQMessageBlockSetShowTip(!CQMenuItemChecked(sender));
    CQConfigStoreBumpRevision();
    [self refreshState];
}

- (void)clearMessageBlockSessions:(id)sender {
    (void)sender;
    if (CQMessageBlockSessions().count == 0) return;
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleWarning;
    alert.messageText = @"清空消息屏蔽列表？";
    alert.informativeText = @"会取消所有联系人和群的屏蔽；已经收到的消息不会恢复。";
    [alert addButtonWithTitle:@"清空"];
    [alert addButtonWithTitle:@"取消"];
    if ([alert runModal] != NSAlertFirstButtonReturn) return;
    CQMessageBlockClearSessions();
    CQConfigStoreBumpRevision();
    [self refreshState];
    os_log_info(CQLog(), "message block sessions cleared");
}

- (void)toggleAvatarRound:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setAvatarRoundEnabled:enable];
    NSError *error = nil;
    BOOL ok = [self syncAvatarRound:&error];
    if (enable && !ok) {
        // 模块还没映射时保留偏好，启动重试会再装。其余失败把勾选退回去。
        BOOL pending = [error.localizedDescription containsString:@"尚未加载"];
        if (!pending) {
            [self setAvatarRoundEnabled:NO];
            [self syncAvatarRound:nil];
            [self showFailureTitle:@"无法开启圆角头像" error:error];
        }
    }
    [self refreshState];
    os_log_info(CQLog(), "avatar round changed enabled=%{public}d", enable ? 1 : 0);
}

/// 写入百分比并刷新钩子缓存。功能已开启但钩子还没装上时补装一次。
- (void)applyAvatarRadiusPercent:(NSInteger)percent {
    if (percent < 0) percent = 0;
    if (percent > 100) percent = 100;
    CQAvatarRoundSetRadiusPercent(percent);
    NSError *error = nil;
    if ([self avatarRoundEnabled] && ![self syncAvatarRound:&error]) {
        NSString *message = error.localizedDescription ?: @"";
        if (![message containsString:@"尚未加载"] &&
            ![message containsString:@"尚未登记"]) {
            [self showFailureTitle:@"圆角大小已保存，形状钩子没装上" error:error];
        }
    } else if (![self avatarRoundEnabled]) {
        CQAvatarRoundRefreshPrefs();
    }
    [self refreshState];
}

- (void)slideAvatarRadius:(NSSlider *)slider {
    [self applyAvatarRadiusPercent:slider.integerValue];
}

- (void)showOriginalIDQueryHelp {
    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"已开启原始账号查询";
    alert.informativeText =
        @"点击右下小宠物即可复制当前会话原始ID\n"
        @"长按可以拖动，双击重置位置";
    [alert addButtonWithTitle:@"好"];
    [alert runModal];
}

- (void)toggleOriginalID:(NSMenuItem *)sender {
    BOOL enable = !CQMenuItemChecked(sender);
    [self setOriginalIDEnabled:enable];
    if (enable) [self setFloatingIDEnabled:YES];
    const CQPatchProfile *idProfile = CQCurrentProcessProfile(nil);
    BOOL syncCapture = [self antiRevokeEnabled];
    if (idProfile && idProfile->patchAddress == 0) syncCapture = YES;
    if (syncCapture) {
        NSError *error = nil;
        BOOL ok = [self syncMessageCapture:&error];
        if (!ok && enable) {
            [self setOriginalIDEnabled:NO];
            [self syncMessageCapture:nil];
            [self showFailureTitle:@"无法开启原始账号查询" error:error];
        } else if (!ok) {
            os_log_error(CQLog(), "capture mode uninstall failed: %{public}@",
                         error.localizedDescription ?: @"unknown");
        }
    }
    // 悬浮按钮是原始 ID 的子功能：关掉原始 ID 时一并收起。
    CQFloatingIDSetEnabled([self originalIDEnabled] && [self floatingIDEnabled] &&
                            [self currentProfileSupportsOriginalID]);
    if (enable && [self originalIDEnabled]) {
        [self showOriginalIDQueryHelp];
    }
    [self refreshState];
}

- (void)toggleFloatingID:(NSMenuItem *)sender {
    BOOL enable = ![self floatingIDEnabled];
    [self setFloatingIDEnabled:enable];
    CQFloatingIDSetEnabled(enable && [self originalIDEnabled] &&
                            [self currentProfileSupportsOriginalID]);
    [self refreshState];
}

- (void)slideFloatingIDSize:(NSSlider *)slider {
    if (![slider isKindOfClass:[NSSlider class]]) return;
    CQFloatingIDSetFontSize(slider.doubleValue);
    NSView *value = [slider.superview viewWithTag:91];
    if ([value isKindOfClass:[NSTextField class]]) {
        ((NSTextField *)value).stringValue =
            [NSString stringWithFormat:@"%.0f", slider.doubleValue];
    }
}

- (void)slideFloatingIDHue:(NSSlider *)slider {
    if (![slider isKindOfClass:[NSSlider class]]) return;
    CQFloatingIDSetHue(slider.doubleValue);
    self.petHueSwatch.fillColor = CQFloatingIDHueColor(slider.doubleValue);
}

/// 多开副本的 bundle id 与 CQInstaller 的 CQMultiInstanceBundleIdentifier 保持一致。
/// 「多开 N 个」= 再拉起 N 个未运行的多开副本；副本不够时引导到管理器创建。
- (void)launchMultiInstances:(NSMenuItem *)sender {
    NSInteger desired = [sender.representedObject integerValue];
    if (desired < 1) desired = 1;

    NSInteger launched = 0;
    NSRunningApplication *firstRunning = nil;
    for (NSUInteger number = 2; number <= 99 && launched < desired; ++number) {
        NSString *bundleID = [NSString stringWithFormat:@"com.tencent.xinWeChat.WCRefineMulti%lu",
                                                        (unsigned long)number];
        NSArray<NSRunningApplication *> *running =
            [NSRunningApplication runningApplicationsWithBundleIdentifier:bundleID];
        if (running.count > 0) {
            if (!firstRunning) firstRunning = running.firstObject;
            continue;
        }
        // URLForApplicationWithBundleIdentifier 走 LaunchServices 查询，不依赖
        // 沙盒内文件读权限；安装器装完会用 lsregister 登记副本。
        NSURL *url = [[NSWorkspace sharedWorkspace] URLForApplicationWithBundleIdentifier:bundleID];
        if (!url) continue;
        NSWorkspaceOpenConfiguration *configuration = [NSWorkspaceOpenConfiguration configuration];
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:url
                                              configuration:configuration
                                          completionHandler:^(NSRunningApplication *app, NSError *error) {
            (void)app;
            if (!error) return;
            os_log_error(CQLog(), "multi-open launch failed: %{public}@",
                         error.localizedDescription ?: @"unknown");
            dispatch_async(dispatch_get_main_queue(), ^{
                NSAlert *alert = [[NSAlert alloc] init];
                alert.alertStyle = NSAlertStyleWarning;
                alert.messageText = @"多开副本启动失败";
                alert.informativeText = error.localizedDescription ?: @"未知错误";
                [alert runModal];
            });
        }];
        launched++;
    }

    if (launched >= desired) {
        os_log_info(CQLog(), "multi-open launching %ld instance(s)", (long)launched);
        return;
    }
    if (firstRunning) {
        [firstRunning activateWithOptions:NSApplicationActivateIgnoringOtherApps];
    }

    NSAlert *alert = [[NSAlert alloc] init];
    alert.alertStyle = NSAlertStyleInformational;
    alert.messageText = @"多开副本不够";
    alert.informativeText = launched > 0
        ? [NSString stringWithFormat:@"已再开 %ld 个，剩下的多开副本都在运行了。每个多开副本对应一个可同时登录的微信；要开更多，请在纯情助手管理器点「创建多开副本」。", launched]
        : @"能开的多开副本都已在运行。每个多开副本对应一个可同时登录的微信；要开更多，请在纯情助手管理器点「创建多开副本」。";
    NSURL *managerURL = [[NSWorkspace sharedWorkspace]
        URLForApplicationWithBundleIdentifier:@"com.chunqing.mac.manager"];
    if (managerURL) [alert addButtonWithTitle:@"打开管理器"];
    [alert addButtonWithTitle:@"好"];
    NSInteger response = [alert runModal];
    if (managerURL && response == NSAlertFirstButtonReturn) {
        [[NSWorkspace sharedWorkspace] openApplicationAtURL:managerURL
                                              configuration:[NSWorkspaceOpenConfiguration configuration]
                                          completionHandler:nil];
    }
}

@end

static IMP gOriginalSetMainMenu = NULL;
// 主菜单 addItem 通知合并/防重入状态（均在主队列串行访问）。
// 见 CQInstallMenuGuard 里 NSMenuDidAddItemNotification 的说明。
static NSUInteger gMenuReorderGeneration = 0;
static BOOL gMenuReordering = NO;

static void CQMainMenuSet(id self, SEL _cmd, NSMenu *menu) {
    // 在交给 AppKit 切换主菜单前同步挂好缓存的纯情助手菜单项，
    // 避免 Qt 频繁重建菜单栏时出现“先消失一帧再异步插回”的闪烁与跳动。
    static BOOL inAttach = NO;
    BOOL attachedSynchronously = NO;
    if (menu && gMenuController && [NSThread isMainThread] && !inAttach) {
        inAttach = YES;
        [gMenuController attachMenuToMainMenu:menu];
        inAttach = NO;
        attachedSynchronously = YES;
    }
    if (gOriginalSetMainMenu) {
        ((void (*)(id, SEL, NSMenu *))gOriginalSetMainMenu)(self, _cmd, menu);
    }
    if (!attachedSynchronously) {
        CQRefreshMenu();
    }
}

static void CQInstallMenuGuard(void) {
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        Method method = class_getInstanceMethod([NSApplication class], @selector(setMainMenu:));
        if (!method) return;
        gOriginalSetMainMenu = method_setImplementation(method, (IMP)CQMainMenuSet);
        // Qt 会在 setMainMenu 之后继续往主菜单里追加自己的菜单项，后加的项会把
        // 纯情助手顶到前面。原来的做法：每收到一次 addItem 通知就 dispatch 一次
        // removeItem/addItem 把纯情助手挪回末尾。但 addItem 自己也会发这个通知，
        // 于是形成「通知 -> 增删 -> 再通知」的连锁；Qt 重建菜单时一次加好几项，
        // 同一菜单项被反复移除/插入，在菜单栏上表现为闪烁和跳动（issue #2）。
        // 现在做两件事收敛抖动（不加延迟，避免位置短暂错位）：
        //   1) 重入保护：挪动过程中由 addItem 触发的通知直接忽略，切断连锁；
        //   2) 代次合并：同一批同步追加产生的多次通知只保留最后一代执行一次，
        //      避免为每个新增项各排一次位。
        [[NSNotificationCenter defaultCenter]
            addObserverForName:NSMenuDidAddItemNotification
                        object:nil
                         queue:[NSOperationQueue mainQueue]
                    usingBlock:^(NSNotification *note) {
            if (gMenuReordering) return;
            NSMenu *mainMenu = [NSApp mainMenu];
            if (!gMenuController || !mainMenu || note.object != mainMenu) return;
            NSUInteger generation = ++gMenuReorderGeneration;
            dispatch_async(dispatch_get_main_queue(), ^{
                // 有更新的代次入队，本代不再排位，交给最后一代统一处理。
                if (generation != gMenuReorderGeneration) return;
                NSMenu *current = [NSApp mainMenu];
                if (!current || !gMenuController) return;
                gMenuReordering = YES;
                BOOL moved = [gMenuController moveTopItemToEndOfMainMenu:current];
                gMenuReordering = NO;
                if (moved) {
                    [gMenuController refreshState];
                }
            });
        }];
    });
}

static void CQRefreshMenu(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        [gMenuController ensureMenu];
    });
}

static BOOL CQApplyStartupMode(NSError **error) {
    // 收口 Hook（撤回原文捕获/原始 ID 记录/退群监控共用）独立于防撤回开关，
    // 启动时先同步一次。
    NSError *guardError = nil;
    if (!CQInstallNullProfileGuard(&guardError)) {
        os_log_error(CQLog(), "null profile guard failed: %{public}@",
                     guardError.localizedDescription ?: @"unknown");
    }
    // 公众号搜索上报遇到非法 UTF-8 会直接 abort。字节对不上就不写。
    // wechat.dylib 还没映射时下一次启动重试再装，不当成失败。
    NSError *searchGuardError = nil;
    if (!CQInstallBrandSearchDumpGuard(&searchGuardError)) {
        NSString *message = searchGuardError.localizedDescription ?: @"";
        if ([message containsString:@"尚未加载"]) {
            os_log_debug(CQLog(), "brand search dump guard pending: %{public}@", message);
        } else {
            os_log_error(CQLog(), "brand search dump guard failed: %{public}@", message);
        }
    }
    // 搜索聊天记录里的语音条在转写视图还没建好时会空指针闪退。字节对不上就不写。
    // wechat.dylib 还没映射时下一次启动重试再装，不当成失败。
    NSError *voiceGuardError = nil;
    if (!CQInstallVoiceTextViewNullGuard(&voiceGuardError)) {
        NSString *message = voiceGuardError.localizedDescription ?: @"";
        if ([message containsString:@"尚未加载"]) {
            os_log_debug(CQLog(), "voice text view null guard pending: %{public}@", message);
        } else {
            os_log_error(CQLog(), "voice text view null guard failed: %{public}@", message);
        }
    }
    [gMenuController syncMessageCapture:nil];
    // 头像圆角开着就安装绘制钩子。失败不清偏好。
    [gMenuController syncAvatarRound:nil];
    // 语音转发开着就安装菜单入口。失败不清偏好。
    [gMenuController syncVoiceForward:nil];
    // 收藏语音转发默认关闭。失败不清偏好。
    [gMenuController syncFavoriteVoice:nil];
    // 界面屏蔽默认关闭；要赶在主窗口创建前装好。失败不清偏好。
    [gMenuController syncInterface:nil];
    // 私聊或群聊语音自动转文字开着就安装。失败不清偏好。
    [gMenuController syncVoiceAutoText:nil];
    // 消息复读默认关闭；开启后安装长按菜单 Hook。失败不清偏好。
    [gMenuController syncMessageRepeat:nil];
    // 表情保存本地默认开启；在表情消息右键菜单中追加「保存本地」。失败不清偏好。
    [gMenuController syncEmoticonSave:nil];
    // 补全菜单图标默认关闭；开启后为聊天右键菜单缺失图标的条目补齐原生图标。
    [gMenuController syncMenuIconFill:nil];
    // 消息解密默认关闭；开启后复用消息右键菜单 Hook 追加「解密」。失败不清偏好。
    [gMenuController syncMessageDecrypt:nil];
    // 多选突破默认关闭；开启后把 100 条上限和转发校验改掉。失败不清偏好。
    [gMenuController syncMultiSelectLimit:nil];
    // 转发突破上限默认关闭；开启后转发选择会话不再停在 9 个。失败不清偏好。
    [gMenuController syncForwardLimit:nil];
    // 自动勾选合并默认关闭；开启后 2 张及以上图片或视频默认合并发送。失败不清偏好。
    [gMenuController syncAutoMerge:nil];
    // 原始 ID 搜索默认关闭；开启后搜索框支持直接搜 wxid 和群 ID。失败不清偏好。
    [gMenuController syncIDSearch:nil];
    // 禁用消息折叠默认关闭；开启后长消息不再截成「…更多」。失败不清偏好。
    [gMenuController syncMessageFold:nil];
    // 朋友圈评论复读默认关闭；开启后安装评论菜单 Hook。失败不清偏好。
    [gMenuController syncCommentRepeat:nil];
    // 消息屏蔽默认关闭；开启后在新消息入库前过滤命中的会话。
    [gMenuController syncMessageBlock:nil];
    // wechat.dylib 可能晚于插件加载；映射后再补开悬浮按钮。
    if ([gMenuController originalIDEnabled] && [gMenuController floatingIDEnabled] &&
        [gMenuController currentProfileSupportsOriginalID]) {
        CQFloatingIDSetEnabled(YES);
    }
    if (![gMenuController antiRevokeEnabled]) return YES;
    const CQPatchProfile *startupProfile = CQCurrentProcessProfile(nil);
    // 补丁点未登记时重试也不会写上。留着偏好，等用户自己关掉。
    if (startupProfile && startupProfile->patchAddress == 0) return YES;
    return [gMenuController applyConfiguredMode:error];
}

static void CQScheduleStartup(void) {
    dispatch_async(dispatch_get_main_queue(), ^{
        for (NSNumber *delay in @[@0.2, @0.8, @1.5, @3.0, @6.0, @10.0, @20.0]) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         (int64_t)(delay.doubleValue * NSEC_PER_SEC)),
                           dispatch_get_main_queue(), ^{
                [gMenuController ensureMenu];
                NSError *error = nil;
                if (!CQApplyStartupMode(&error)) {
                    os_log_error(CQLog(), "anti-revoke apply failed: %{public}@",
                                 error.localizedDescription ?: @"unknown");
                }
                [gMenuController refreshState];
                CQScreenCaptureApplyVisibleWindows();
                CQAutoUpdateApply();
            });
        }
    });
}

static void CQImageAdded(const struct mach_header *header, intptr_t slide) {
    // wechat.dylib 可能晚于插件加载。映射后再补装依赖它的功能。
    // 语音气泡在启动同一轮就会刷新。若把钩子再丢回主队列，会话先画完，
    // 已经出现的未读语音不会再进 SetState。wechat.dylib 刚映射时同步装上。
    (void)slide;
    Dl_info image;
    if (gMenuController && header && dladdr(header, &image) && image.dli_fname &&
        strstr(image.dli_fname, "/wechat.dylib")) {
        [gMenuController syncVoiceAutoText:nil];
    }
    dispatch_async(dispatch_get_main_queue(), ^{
        NSError *error = nil;
        if (!CQApplyStartupMode(&error)) {
            os_log_debug(CQLog(), "anti-revoke pending: %{public}@",
                         error.localizedDescription ?: @"unknown");
        }
        [gMenuController refreshState];
    });
}

static BOOL CQSelfTestApply(NSError **error) {
    if (!CQApplyAntiRevokePatch(error)) return NO;
    return CQCurrentProcessPatchState(error) == CQPatchStateApplied;
}

static void *CQSelfTestMain(void *) {
    @autoreleasepool {
        NSError *error = nil;
        for (int i = 0; i < 3000; ++i) {
            if (CQSelfTestApply(&error)) {
                fprintf(stderr, "Chunqing self-test: patch applied\n");
                _exit(0);
            }
            NSString *message = error.localizedDescription ?: @"";
            if ([message containsString:@"补丁点字节不匹配"] ||
                [message containsString:@"入口字节不匹配"]) {
                fprintf(stderr, "Chunqing self-test: %s\n", message.UTF8String);
                _exit(3);
            }
            if ([message containsString:@"暂不支持当前微信构建"]) {
                fprintf(stderr, "Chunqing self-test: %s\n", message.UTF8String);
                _exit(2);
            }
            usleep(10 * 1000);
            error = nil;
        }
        NSString *message = error.localizedDescription ?: @"self-test timed out";
        fprintf(stderr, "Chunqing self-test: %s\n", message.UTF8String);
        _exit(2);
    }
}

static BOOL CQIsSelfTest(void) {
    const char *raw = getenv("CQ_MAC_SELFTEST");
    return raw && strcmp(raw, "1") == 0;
}

__attribute__((constructor)) static void ChunqingInitialize(void) {
    @autoreleasepool {
        NSBundle *bundle = [NSBundle mainBundle];
        BOOL selfTest = CQIsSelfTest();
        if (!CQHostBundleIdentifierAllowed(bundle.bundleIdentifier, selfTest)) return;

        if (selfTest) {
            pthread_t thread;
            if (pthread_create(&thread, nullptr, CQSelfTestMain, nullptr) == 0) {
                pthread_detach(thread);
            }
            return;
        }

        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            CQMigrateDefaults(NSUserDefaults.standardUserDefaults);
            CQMigrateSupportDirectory();
            gMenuController = [[CQMenuController alloc] init];
            CQInstallMenuGuard();
            // 防截图钩子要早于 wechat.dylib 建窗。默认开：普通窗口的
            // NSWindowSharingNone 改成 ReadOnly，截图遮罩（状态栏层级）不动。
            CQScreenCaptureInstall();
            CQScreenCaptureSetBypassEnabled([gMenuController screenCaptureBypassEnabled]);
            // 更新钩子要早于 Sparkle 的 startUpdater。默认开：
            // 后台检查、自动下载和菜单里的「检查更新」都不执行。
            // 不拦安全模式，也不拦 crashpad 的崩溃日志。
            CQAutoUpdateInstall();
            CQAutoUpdateSetEnabled([gMenuController autoUpdateDisabled]);
            NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
            NSOperationQueue *mainQueue = [NSOperationQueue mainQueue];
            [center addObserverForName:CQNotifyContactsDidChangeNotification
                                object:nil
                                 queue:mainQueue
                            usingBlock:^(NSNotification *note) {
                (void)note;
                BOOL enabling = CQRecallNotifyMasterEnabled() && CQContactNameNotifyEnabled();
                [gMenuController applyRecallNotifyChange:enabling
                                           failureTitle:@"无法开启撤回消息通知"
                                                 revert:nil];
            }];
            [center addObserverForName:CQRulesDidChangeNotification
                                object:nil
                                 queue:mainQueue
                            usingBlock:^(NSNotification *note) {
                (void)note;
                [gMenuController refreshState];
            }];
            [center addObserverForName:CQConfigDidImportNotification
                                object:nil
                                 queue:mainQueue
                            usingBlock:^(NSNotification *note) {
                (void)note;
                CQContactNameReloadStyle();
                CQAutoUpdateSetEnabled([gMenuController autoUpdateDisabled]);
                CQScreenCaptureSetBypassEnabled([gMenuController screenCaptureBypassEnabled]);
                NSError *error = nil;
                if (!CQApplyStartupMode(&error)) {
                    os_log_error(CQLog(), "config import reapply failed: %{public}@",
                                 error.localizedDescription ?: @"unknown");
                }
                if ([gMenuController originalIDEnabled] && [gMenuController floatingIDEnabled] &&
                    [gMenuController currentProfileSupportsOriginalID]) {
                    CQFloatingIDSetEnabled(YES);
                } else {
                    CQFloatingIDSetEnabled(NO);
                }
                [gMenuController refreshState];
            }];
            // 原始 ID 记录与退群监控都挂在消息捕获点上（分发器转发）；
            // hook 未安装时观察者不会被调用。
            CQMessageCaptureSetObjectObserver(CQMessageCaptureDispatch);
            if ([gMenuController originalIDEnabled] && [gMenuController floatingIDEnabled] &&
                [gMenuController currentProfileSupportsOriginalID]) {
                CQFloatingIDSetEnabled(YES);
            }
            // wechat.dylib 可能晚于插件。映射后再补装依赖它的功能。
            _dyld_register_func_for_add_image(CQImageAdded);
            CQLinkOpenInstall();
            CQAccountProfileStart();
            CQScheduleStartup();
            os_log_info(CQLog(), "Chunqing loaded for WeChat %{public}@",
                        [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"?");
        });
    }
}
