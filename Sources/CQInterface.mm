#import "CQInterface.h"

#import "CQArm64Hook.h"
#import "CQCodePatch.h"
#import "CQGroupRole.h"
#import "CQLibcppString.h"
#import "CQProcess.h"

#include <atomic>
#include <cstring>
#include <iterator>
#include <string>

namespace {

const CQInterfaceOption kOptions[] = {
    {@"ChunqingHideFinder", @"隐藏视频号", CQInterfaceKindFunction, 6, nullptr},
    {@"ChunqingHideSearch", @"隐藏搜一搜", CQInterfaceKindFunction, 8, nullptr},
    {@"ChunqingHideMiniProgram", @"隐藏小程序", CQInterfaceKindFunction, 5, nullptr},
    {@"ChunqingHideMoments", @"隐藏朋友圈", CQInterfaceKindFunction, 9, nullptr},
    {@"ChunqingHideGames", @"隐藏游戏", CQInterfaceKindFlag, 0, "clicfg_mac_xwechat_support_wxgame_key"},
    {@"ChunqingHideShop", @"隐藏小店", CQInterfaceKindShop, 0, nullptr},
    {@"ChunqingBlockMomentsAds", @"屏蔽朋友圈广告", CQInterfaceKindFlag, 0, "clicfg_unified_pc_sns_ad_supported"},
    {@"ChunqingBlockMouseVoice", @"屏蔽鼠标长按语音输入", CQInterfaceKindFlag, 0, "clicfg_voice_input_mouse_mode"},
    {@"ChunqingBlockInputReport", @"屏蔽输入框统计上报", CQInterfaceKindFlag, 0, "clicfg_xwechat_chatinput_box_report_enable"},
    {@"ChunqingShowMessageTime", @"显示每条消息的时间", CQInterfaceKindMessageTime, 0, nullptr},
    {@"ChunqingMuteVideo", @"视频默认静音", CQInterfaceKindVideoMute, 0, nullptr},
    {@"ChunqingAutoDownloadFiles", @"自动下载收到的文件（不限大小）", CQInterfaceKindAutoDownload, 0, nullptr},
    {@"ChunqingBlockCrashReport", @"屏蔽崩溃与日志上报", CQInterfaceKindCrashReport, 0, nullptr},
    {@"ChunqingStrangerDetails", @"非好友也显示共同群聊", CQInterfaceKindStrangerDetails, 0, nullptr},
    {@"ChunqingStickyFold", @"置顶聊天折叠入口一直显示", CQInterfaceKindStickyFold, 0, nullptr},
    {@"ChunqingAutoMedia", @"自动下载收到的原图和视频", CQInterfaceKindAutoMedia, 0, nullptr},
    {@"ChunqingGroupRole", @"群聊显示群主和管理员标识", CQInterfaceKindGroupRole, 0, nullptr},
    {@"ChunqingHideWeComMoments", @"屏蔽企业联系人朋友圈", CQInterfaceKindHideWeComMoments, 0, nullptr},
    {@"ChunqingRecallMark", @"群聊撤回消息名字后加「已撤回」", CQInterfaceKindRecallMark, 0, nullptr},
    {@"ChunqingRecallTint", @"撤回消息背景着色", CQInterfaceKindRecallTint, 0, nullptr},
};

// 屏蔽崩溃与日志上报时一并当作关闭的统计开关。
constexpr std::string_view kReportFlags[] = {
    "clicfg_unified_pc_ad_kv_report_open",
    "clicfg_xwechat_switch_session_report_enable",
};

// 4095 MB：微信把它左移 20 位放进 32 位寄存器，再零扩展和文件大小比较，约 4 GB。
constexpr int kAutoDownloadMegabytes = 4095;

using FlagFn = int (*)(const std::string *, int, int);
using DiscoverFn = int (*)(int, int);
using SidebarFn = int (*)(int);
using ShopFn = int (*)();
using BoolSettingFn = int (*)(void *, const std::string *, int);
using IntSettingFn = int (*)(void *, const std::string *, int);
using UploadFn = void (*)(void *, void *, void *);
// 下载入口的结果超过 16 字节，经 x8 指向的内存返回；直接 return 原函数调用即把 x8 原样传下去。
struct MediaDownloadResult {
    uint64_t words[6];
};
using MediaDownloadFn = MediaDownloadResult (*)(void *, void *, int, int, void *);
using SnsItemFn = void *(*)(void *, void *, void *, void *, void *, void *, void *, void *);
constexpr size_t kSnsItemAuthor = 0x168;

// x8 是与上一条相隔的秒数。分别换成 #0 和 #1，同一秒的消息仍合并。
constexpr uint32_t kCompareFiveMinutes = 0xF104B11F;      // cmp x8, #300，大于才显示
constexpr uint32_t kCompareBelowFiveMinutes = 0xF104B51F;  // cmp x8, #301，小于就不显示
constexpr uint32_t kCompareZero = 0xF100011F;
constexpr uint32_t kCompareOne = 0xF100051F;

// 钩子会在任意线程读，只放一个原子位图。
std::atomic<uint32_t> gMask{0};
CQArm64Hook gFlagHook, gDiscoverHook, gSidebarHook, gShopHook, gShopEntranceHook, gBoolHook, gIntHook,
    gCrashUploadHook, gLogUploadHook, gMediaHook, gSnsItemHook;
struct TimePatch {
    uintptr_t address;
    uint32_t original;
};
TimePatch gTimePatches[5];
TimePatch gStrangerPatch;
TimePatch gStickyFoldPatch;
constexpr uint32_t kMovW1One = 0x52800021;  // mov w1, #1
constexpr size_t kStickyFoldWord = 8;
constexpr uint32_t kNop = 0xD503201F;
constexpr size_t kStrangerWord = 6;

bool Enabled(CQInterfaceKind kind) {
    const uint32_t mask = gMask.load(std::memory_order_relaxed);
    for (size_t index = 0; mask && index < std::size(kOptions); ++index) {
        if ((mask >> index & 1) && kOptions[index].kind == kind) return true;
    }
    return false;
}

int FlagValue(const std::string *name, int fallback, int early) {
    if (name && gMask.load(std::memory_order_relaxed) && CQInterfaceClearsFlag(*name)) return 0;
    return gFlagHook.original<FlagFn>()(name, fallback, early);
}

int DiscoverVisible(int function, int requireAll) {
    if (CQInterfaceHidesFunction(function)) return 0;
    return gDiscoverHook.original<DiscoverFn>()(function, requireAll);
}

int SidebarVisible(int function) {
    if (CQInterfaceHidesFunction(function)) return 0;
    return gSidebarHook.original<SidebarFn>()(function);
}

int ShopVisible() {
    return Enabled(CQInterfaceKindShop) ? 0 : gShopHook.original<ShopFn>()();
}

int ShopEntrance() {
    return Enabled(CQInterfaceKindShop) ? 0 : gShopEntranceHook.original<ShopFn>()();
}

int BoolSetting(void *store, const std::string *key, int fallback) {
    if (key && CQInterfaceMutesSetting(*key)) return 1;
    int value = 0;
    if (key && CQInterfaceOverridesSetting(*key, &value)) return value;
    return gBoolHook.original<BoolSettingFn>()(store, key, fallback);
}

int IntSetting(void *store, const std::string *key, int fallback) {
    int value = 0;
    if (key && CQInterfaceOverridesSetting(*key, &value)) return value;
    return gIntHook.original<IntSettingFn>()(store, key, fallback);
}

void CrashUpload(void *self, void *command, void *arguments) {
    if (CQInterfaceBlocksUploads()) return;
    gCrashUploadHook.original<UploadFn>()(self, command, arguments);
}

void LogUpload(void *self, void *command, void *arguments) {
    if (CQInterfaceBlocksUploads()) return;
    gLogUploadHook.original<UploadFn>()(self, command, arguments);
}

MediaDownloadResult MediaDownload(void *manager, void *message, int type, int priority, void *options) {
    return gMediaHook.original<MediaDownloadFn>()(manager, message, type,
                                                  CQInterfaceMediaPriority(type, priority), options);
}

/// 建好动态后，发布人是企业微信联系人就把动态 ID 清零，微信的检查随即把它丢掉。
void *SnsItem(void *item, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) {
    void *result = gSnsItemHook.original<SnsItemFn>()(item, a1, a2, a3, a4, a5, a6, a7);
    if (!item || !Enabled(CQInterfaceKindHideWeComMoments)) return result;
    const CQLibcppStringView author =
        CQInspectLibcppString(static_cast<const uint8_t *>(item) + kSnsItemAuthor);
    if (author.valid && CQInterfaceHidesMoment({author.data, author.length})) {
        const uint64_t zero = 0;
        memcpy(item, &zero, sizeof(zero));
    }
    return result;
}

NSError *InterfaceError(NSString *message) {
    return [NSError errorWithDomain:@"Chunqing.Interface" code:1
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

BOOL RestoreMessageTime(NSError **error) {
    for (TimePatch &patch : gTimePatches) {
        if (!patch.address) continue;
        if (!CQPatchCodeBytes(reinterpret_cast<void *>(patch.address), &patch.original,
                               sizeof(patch.original), error)) return NO;
        patch.address = 0;
    }
    return YES;
}

BOOL RestoreWord(TimePatch &patch, NSError **error) {
    if (!patch.address) return YES;
    if (!CQPatchCodeBytes(reinterpret_cast<void *>(patch.address), &patch.original, sizeof(patch.original), error)) {
        return NO;
    }
    patch.address = 0;
    return YES;
}

/// 整段指令核对一致才把 words[index] 换成 replacement。
BOOL PatchWord(const CQCodeSite &site, size_t index, uint32_t replacement, uintptr_t slide, TimePatch &patch,
               NSError **error) {
    if (patch.address) return YES;
    if (memcmp(reinterpret_cast<void *>(slide + site.address), site.words, sizeof(site.words)) != 0) {
        if (error) *error = InterfaceError(@"要改的指令与登记的不一致");
        return NO;
    }
    const uintptr_t address = slide + site.address + index * sizeof(uint32_t);
    if (!CQPatchCodeBytes(reinterpret_cast<void *>(address), &replacement, sizeof(replacement), error)) return NO;
    patch = {address, site.words[index]};
    return YES;
}

/// 几处一起改，任何一处对不上就全部还原。
BOOL PatchMessageTime(const CQCodeSite *sites, uintptr_t slide, NSError **error) {
    if (gTimePatches[0].address) return YES;
    for (size_t index = 0; index < std::size(gTimePatches); ++index) {
        const uint32_t compare = sites[index].words[2];
        if ((compare != kCompareFiveMinutes && compare != kCompareBelowFiveMinutes) ||
            memcmp(reinterpret_cast<void *>(slide + sites[index].address), sites[index].words,
                   sizeof(sites[index].words)) != 0) {
            if (error) *error = InterfaceError(@"消息时间的判断与登记的不一致");
            return NO;
        }
    }
    for (size_t index = 0; index < std::size(gTimePatches); ++index) {
        const uintptr_t address = slide + sites[index].address + 2 * sizeof(uint32_t);
        const uint32_t original = sites[index].words[2];
        const uint32_t replacement = original == kCompareFiveMinutes ? kCompareZero : kCompareOne;
        if (!CQPatchCodeBytes(reinterpret_cast<void *>(address), &replacement, sizeof(replacement), error)) {
            RestoreMessageTime(nil);
            return NO;
        }
        gTimePatches[index] = {address, original};
    }
    return YES;
}

BOOL Uninstall(NSError **error) {
    BOOL ok = RestoreMessageTime(error);
    ok = CQGroupRoleUninstall(error) && ok;
    ok = RestoreWord(gStrangerPatch, error) && ok;
    ok = RestoreWord(gStickyFoldPatch, error) && ok;
    for (CQArm64Hook *hook : {&gSnsItemHook, &gMediaHook, &gLogUploadHook, &gCrashUploadHook, &gIntHook, &gBoolHook, &gShopEntranceHook, &gShopHook, &gSidebarHook, &gDiscoverHook, &gFlagHook}) {
        ok = CQArm64HookUninstall(hook, error) && ok;
    }
    return ok;
}

void Reload() {
    uint32_t mask = 0;
    for (size_t index = 0; index < std::size(kOptions); ++index) {
        if ([NSUserDefaults.standardUserDefaults boolForKey:kOptions[index].key]) mask |= 1u << index;
    }
    gMask.store(mask);
}

}  // namespace

const CQInterfaceOption *CQInterfaceOptions(size_t *count) {
    *count = std::size(kOptions);
    return kOptions;
}

BOOL CQInterfaceOptionEnabled(size_t index) {
    return index < std::size(kOptions) &&
           [NSUserDefaults.standardUserDefaults boolForKey:kOptions[index].key];
}

void CQInterfaceSetOption(size_t index, BOOL enabled) {
    if (index >= std::size(kOptions)) return;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:kOptions[index].key];
    Reload();
}

BOOL CQInterfaceIsChatOption(size_t index) {
    return index < std::size(kOptions) && (kOptions[index].kind == CQInterfaceKindVideoMute ||
                                           kOptions[index].kind == CQInterfaceKindMessageTime ||
                                           kOptions[index].kind == CQInterfaceKindStrangerDetails ||
                                           kOptions[index].kind == CQInterfaceKindStickyFold ||
                                           kOptions[index].kind == CQInterfaceKindGroupRole ||
                                           kOptions[index].kind == CQInterfaceKindRecallMark ||
                                           kOptions[index].kind == CQInterfaceKindRecallTint);
}

bool CQInterfaceIsWeComUser(std::string_view user) {
    constexpr std::string_view kSuffix = "@openim";
    return user.size() > kSuffix.size() &&
           user.compare(user.size() - kSuffix.size(), kSuffix.size(), kSuffix) == 0;
}

bool CQInterfaceHidesMoment(std::string_view author) {
    return Enabled(CQInterfaceKindHideWeComMoments) && CQInterfaceIsWeComUser(author);
}

bool CQInterfaceMutesSetting(std::string_view key) {
    return key == "preview_video_mute_setting" && Enabled(CQInterfaceKindVideoMute);
}

BOOL CQInterfaceIsFileOption(size_t index) {
    return index < std::size(kOptions) && (kOptions[index].kind == CQInterfaceKindAutoDownload ||
                                           kOptions[index].kind == CQInterfaceKindAutoMedia);
}

bool CQInterfaceOverridesSetting(std::string_view key, int *value) {
    if (!Enabled(CQInterfaceKindAutoDownload)) return false;
    if (key == "gAutoDownloadFile") {
        if (value) *value = 1;
        return true;
    }
    if (key == "gAutoDownloadFileSize") {
        if (value) *value = kAutoDownloadMegabytes;
        return true;
    }
    return false;
}

bool CQInterfaceHidesFunction(int function) {
    const uint32_t mask = gMask.load(std::memory_order_relaxed);
    for (size_t index = 0; mask && index < std::size(kOptions); ++index) {
        if ((mask >> index & 1) && kOptions[index].function && kOptions[index].function == function) return true;
    }
    return false;
}

bool CQInterfaceClearsFlag(std::string_view name) {
    const uint32_t mask = gMask.load(std::memory_order_relaxed);
    for (size_t index = 0; mask && index < std::size(kOptions); ++index) {
        if ((mask >> index & 1) && kOptions[index].flag && name == kOptions[index].flag) return true;
    }
    if (CQInterfaceBlocksUploads()) {
        for (std::string_view flag : kReportFlags) {
            if (name == flag) return true;
        }
    }
    return false;
}

bool CQInterfaceBlocksUploads(void) {
    return Enabled(CQInterfaceKindCrashReport);
}

int CQInterfaceMediaPriority(int type, int priority) {
    constexpr int kPreload = 400;
    const bool media = type == 2 || type == 3 || type == 0x20;
    return media && priority == kPreload && Enabled(CQInterfaceKindAutoMedia) ? 0 : priority;
}

BOOL CQInterfaceSupportsProfile(const CQPatchProfile *profile) {
    return profile && profile->interface != nullptr;
}

BOOL CQInterfaceIsInstalled(void) {
    return gFlagHook.installed && gDiscoverHook.installed && gSidebarHook.installed &&
           gShopHook.installed && gShopEntranceHook.installed && gBoolHook.installed &&
           gIntHook.installed && gCrashUploadHook.installed && gLogUploadHook.installed &&
           gMediaHook.installed && gSnsItemHook.installed;
}

BOOL CQInterfaceSync(const CQPatchProfile *profile, NSError **error) {
    Reload();
    if (gMask.load() == 0) return Uninstall(error);
    if (!CQInterfaceSupportsProfile(profile)) {
        if (error) *error = InterfaceError(@"当前微信构建尚未登记界面开关入口");
        return NO;
    }
    uintptr_t slide = 0;
    if (!CQFindWeChatSlide(&slide)) {
        if (error) *error = InterfaceError(@"wechat.dylib 尚未加载");
        return NO;
    }
    const CQInterfaceSites &sites = *profile->interface;
    auto install = [&](CQArm64Hook *hook, const CQCodeSite &site, void *replacement) {
        return CQArm64HookInstall(hook, reinterpret_cast<void *>(slide + site.address), site.words,
                                   std::size(site.words), replacement, error);
    };
    if (install(&gFlagHook, sites.flagValue, reinterpret_cast<void *>(&FlagValue)) &&
        install(&gDiscoverHook, sites.discoverVisible, reinterpret_cast<void *>(&DiscoverVisible)) &&
        install(&gSidebarHook, sites.sidebarVisible, reinterpret_cast<void *>(&SidebarVisible)) &&
        install(&gShopHook, sites.shopVisible, reinterpret_cast<void *>(&ShopVisible)) &&
        install(&gShopEntranceHook, sites.shopEntrance, reinterpret_cast<void *>(&ShopEntrance)) &&
        install(&gBoolHook, sites.boolSetting, reinterpret_cast<void *>(&BoolSetting)) &&
        install(&gIntHook, sites.intSetting, reinterpret_cast<void *>(&IntSetting)) &&
        install(&gCrashUploadHook, sites.crashUpload, reinterpret_cast<void *>(&CrashUpload)) &&
        install(&gLogUploadHook, sites.logUpload, reinterpret_cast<void *>(&LogUpload)) &&
        install(&gMediaHook, sites.mediaDownload, reinterpret_cast<void *>(&MediaDownload)) &&
        install(&gSnsItemHook, sites.snsItem, reinterpret_cast<void *>(&SnsItem)) &&
        (Enabled(CQInterfaceKindMessageTime) ? PatchMessageTime(sites.messageTime, slide, error)
                                              : RestoreMessageTime(error)) &&
        (Enabled(CQInterfaceKindStrangerDetails)
             ? PatchWord(sites.strangerDetails, kStrangerWord, kNop, slide, gStrangerPatch, error)
             : RestoreWord(gStrangerPatch, error)) &&
        (Enabled(CQInterfaceKindStickyFold)
             ? PatchWord(sites.stickyFold, kStickyFoldWord, kMovW1One, slide, gStickyFoldPatch, error)
             : RestoreWord(gStickyFoldPatch, error))) {
        // 名字标识装不上只报告，不影响其他已经生效的开关。
        const bool roles = Enabled(CQInterfaceKindGroupRole);
        const bool recallMark = Enabled(CQInterfaceKindRecallMark);
        const bool recallTint = Enabled(CQInterfaceKindRecallTint);
        CQGroupRoleSetTintColor(static_cast<uint32_t>(
            [[NSUserDefaults.standardUserDefaults objectForKey:kCQRecallTintColorKey] unsignedIntValue]));
        CQGroupRoleSetOptions(roles, recallMark, recallTint);
        return roles || recallMark || recallTint ? CQGroupRoleInstall(sites.groupRole, slide, error)
                                   : CQGroupRoleUninstall(error);
    }
    Uninstall(nil);
    return NO;
}
