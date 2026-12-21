// Offline only: real hooks on fake native functions.
#import "../Sources/CQInterface.mm"
#import "../Sources/CQRevokedStore.h"
#undef NDEBUG
#include <cassert>
#include <sys/mman.h>

static int calls;
__attribute__((noinline)) static int FakeFlag(const std::string *name, int fallback, int early) {
    volatile char frame[256] = {};
    ++calls;
    return static_cast<int>(name->size()) * 100 + fallback * 10 + early + frame[3];
}
__attribute__((noinline)) static int FakeVisible(int function, int requireAll) {
    volatile char frame[256] = {};
    ++calls;
    return 1 + function * 0 + requireAll * 0 + frame[3];
}

int main() {
    @autoreleasepool {
        NSMutableDictionary *values = [NSMutableDictionary dictionary];
        auto set = [&](NSDictionary *on) {
            [values setDictionary:on];
            [NSUserDefaults.standardUserDefaults setVolatileDomain:[values copy] forName:NSArgumentDomain];
            Reload();
        };
        set(@{});
        NSError *error = nil;
        assert(CQInterfaceSync(nullptr, &error) && !CQInterfaceIsInstalled());
        assert(!CQInterfaceHidesFunction(6) && !CQInterfaceClearsFlag("clicfg_unified_pc_sns_ad_supported"));

        set(@{@"ChunqingHideFinder": @YES, @"ChunqingBlockMomentsAds": @YES});
        assert(!CQInterfaceSync(nullptr, &error) && error);
        assert(CQInterfaceHidesFunction(6) && !CQInterfaceHidesFunction(9) && !CQInterfaceHidesFunction(0));
        assert(CQInterfaceClearsFlag("clicfg_unified_pc_sns_ad_supported"));
        assert(!CQInterfaceClearsFlag("clicfg_unified_pc_sns_ad_supported_freshness"));

        uint32_t words[4];
        memcpy(words, reinterpret_cast<void *>(&FakeFlag), sizeof(words));
        assert(CQArm64HookInstall(&gFlagHook, reinterpret_cast<void *>(&FakeFlag), words, 4,
                                   reinterpret_cast<void *>(&FlagValue), &error));
        FlagFn volatile flag = &FakeFlag;
        std::string ad = "clicfg_unified_pc_sns_ad_supported", other = "abc";
        assert(flag(&ad, 1, 1) == 0 && calls == 0);
        assert(flag(&other, 2, 1) == 321 && calls == 1);

        memcpy(words, reinterpret_cast<void *>(&FakeVisible), sizeof(words));
        assert(CQArm64HookInstall(&gDiscoverHook, reinterpret_cast<void *>(&FakeVisible), words, 4,
                                   reinterpret_cast<void *>(&DiscoverVisible), &error));
        DiscoverFn volatile visible = &FakeVisible;
        assert(visible(6, 0) == 0 && visible(9, 0) == 1);
        set(@{});
        assert(visible(6, 0) == 1 && flag(&ad, 1, 1) != 0);
        set(@{@"ChunqingMuteVideo": @YES, @"ChunqingHideShop": @YES});
        assert(CQInterfaceMutesSetting("preview_video_mute_setting") && !CQInterfaceMutesSetting("preview_video"));
        assert(ShopVisible() == 0 && ShopEntrance() == 0);
        std::string mute = "preview_video_mute_setting";
        assert(BoolSetting(nullptr, &mute, 0) == 1);

        // 自动下载文件：只替换两个键，其余设置照常读取。
        int value = 0;
        assert(!CQInterfaceOverridesSetting("gAutoDownloadFile", &value));
        set(@{@"ChunqingAutoDownloadFiles": @YES});
        assert(CQInterfaceOverridesSetting("gAutoDownloadFile", &value) && value == 1);
        assert(CQInterfaceOverridesSetting("gAutoDownloadFileSize", &value) && value == 4095);
        assert(!CQInterfaceOverridesSetting("gAutoDownloadFileSizeX", &value));
        assert(!CQInterfaceMutesSetting("preview_video_mute_setting"));
        std::string autoFile = "gAutoDownloadFile";
        assert(BoolSetting(nullptr, &autoFile, 0) == 1);
        std::string autoSize = "gAutoDownloadFileSize";
        assert(IntSetting(nullptr, &autoSize, 20) == 4095);
        size_t optionCount = 0;
        const CQInterfaceOption *all = CQInterfaceOptions(&optionCount);
        size_t fileOptions = 0;
        for (size_t index = 0; index < optionCount; ++index) {
            if (CQInterfaceIsFileOption(index)) {
                ++fileOptions;
                assert((all[index].kind == CQInterfaceKindAutoDownload ||
                        all[index].kind == CQInterfaceKindAutoMedia) && !CQInterfaceIsChatOption(index));
            }
        }
        assert(fileOptions == 2);

        // 群主管理员标识：在聊天显示一组，按微信群资料对象的布局读群主和管理员。
        size_t roleIndex = optionCount;
        for (size_t index = 0; index < optionCount; ++index) {
            if (all[index].kind == CQInterfaceKindGroupRole) roleIndex = index;
        }
        assert(roleIndex < optionCount && CQInterfaceIsChatOption(roleIndex) && !CQInterfaceIsFileOption(roleIndex));
        {
            alignas(8) uint8_t object[0x80] = {};
            alignas(8) uint8_t block[8 + 3 * 8] = {};
            alignas(8) uint8_t members[3][0x30] = {};
            std::string room = "123@chatroom", owner = "wxid_owner";
            std::string ids[3] = {"wxid_owner", "wxid_admin_with_a_long_identifier", "wxid_member"};
            const uint32_t flags[3] = {0x19, 0x801, 0x2009};
            memcpy(object + 0x8, &room, sizeof(room));
            memcpy(object + 0x20, &owner, sizeof(owner));
            void *blockPointer = block;
            int count = 3;
            memcpy(object + 0x58, &blockPointer, sizeof(blockPointer));
            memcpy(object + 0x60, &count, sizeof(count));
            memcpy(block, &count, sizeof(count));
            for (int index = 0; index < 3; ++index) {
                void *member = members[index];
                memcpy(block + 8 + 8 * index, &member, sizeof(member));
                uintptr_t tagged = reinterpret_cast<uintptr_t>(&ids[index]) | 1;  // 低位是标记
                memcpy(members[index] + 0x8, &tagged, sizeof(tagged));
                memcpy(members[index] + 0x20, &flags[index], sizeof(flags[index]));
            }
            CQGroupRoleRoom parsed;
            assert(!CQGroupRoleParseRoom(object, "456@chatroom", parsed));
            assert(CQGroupRoleParseRoom(object, "123@chatroom", parsed));
            assert(parsed.owner == "wxid_owner" && parsed.admins.size() == 1);
            assert(parsed.admins[0] == "wxid_admin_with_a_long_identifier");
            assert(CQGroupRoleOf("wxid_owner", parsed) == CQGroupRoleKindOwner);
            assert(CQGroupRoleOf("wxid_admin_with_a_long_identifier", parsed) == CQGroupRoleKindAdmin);
            assert(CQGroupRoleOf("wxid_member", parsed) == CQGroupRoleKindNone);
            assert(CQGroupRoleOf("", parsed) == CQGroupRoleKindNone);
            // 个数比列表块里存的多时只读存了的部分。
            count = 9;
            memcpy(object + 0x60, &count, sizeof(count));
            assert(CQGroupRoleParseRoom(object, "123@chatroom", parsed) && parsed.admins.size() == 1);
        }
        assert(CQGroupRoleDecorate("露露", CQGroupRoleKindOwner, false) == "露露 · 群主");
        assert(CQGroupRoleDecorate("猫", CQGroupRoleKindAdmin, false) == "猫 · 管理员");
        assert(CQGroupRoleDecorate("圆", CQGroupRoleKindNone, false) == "圆");
        assert(CQGroupRoleDecorate("圆", CQGroupRoleKindNone, true) == "圆 · 已撤回");
        assert(CQGroupRoleDecorate("露露", CQGroupRoleKindOwner, true) == "露露 · 群主 · 已撤回");
        size_t markIndex = optionCount;
        for (size_t index = 0; index < optionCount; ++index) {
            if (all[index].kind == CQInterfaceKindRecallMark) markIndex = index;
        }
        assert(markIndex < optionCount && CQInterfaceIsChatOption(markIndex));

        // 撤回底色：撤回的上色，同一条不重复上，换成没撤回的消息或关掉开关就清掉。
        size_t tintIndex = optionCount;
        for (size_t index = 0; index < optionCount; ++index) {
            if (all[index].kind == CQInterfaceKindRecallTint) tintIndex = index;
        }
        assert(tintIndex < optionCount && CQInterfaceIsChatOption(tintIndex));
        assert(CQGroupRoleTintActionFor(true, 7, true, 0) == CQGroupRoleTintActionApply);
        assert(CQGroupRoleTintActionFor(true, 7, true, 7) == CQGroupRoleTintActionKeep);
        assert(CQGroupRoleTintActionFor(true, 8, true, 7) == CQGroupRoleTintActionApply);
        assert(CQGroupRoleTintActionFor(true, 8, false, 7) == CQGroupRoleTintActionClear);
        assert(CQGroupRoleTintActionFor(false, 7, true, 7) == CQGroupRoleTintActionClear);
        assert(CQGroupRoleTintActionFor(true, 0, false, 0) == CQGroupRoleTintActionKeep);
        assert(CQGroupRoleTintActionFor(false, 9, false, 0) == CQGroupRoleTintActionKeep);
        assert(CQGroupRoleTintStyle("chat_bubble_item_view") ==
               "QWidget#chat_bubble_item_view { background-color: rgba(250, 81, 81, 0.14); }");
        assert(CQGroupRoleTintStyle(CQGroupRoleTintName).find(CQGroupRoleTintName) != std::string::npos);
        assert(CQGroupRoleTintStyle("").empty() && CQGroupRoleTintStyle("a b").empty());
        assert(CQGroupRoleTintStyle("x{}").empty());
        assert(CQGroupRoleParseTintColor(@"#FA5151") == CQGroupRoleDefaultTintColor);
        assert(CQGroupRoleParseTintColor(@" 1485EE80 ") == 0x1485EE80u);
        assert(CQGroupRoleParseTintColor(@"#12345") == 0 && CQGroupRoleParseTintColor(@"#GGGGGG") == 0);
        CQGroupRoleSetTintColor(0x1485EE80u);
        assert(CQGroupRoleTintStyle("row") == "QWidget#row { background-color: rgba(20, 133, 238, 0.50); }");
        CQGroupRoleSetTintColor(0);
        assert(CQGroupRoleTintColor() == CQGroupRoleDefaultTintColor);

        // 撤回记录：0 不记，重复不记，超过上限丢最旧的，重新读偏好后还在。
        CQRevokedStoreReset();
        assert(!CQRevokedStoreContains(0) && !CQRevokedStoreContains(42));
        CQRevokedStoreRemember(0);
        CQRevokedStoreRemember(5553959294330954288ULL);
        CQRevokedStoreRemember(5553959294330954288ULL);
        assert(CQRevokedStoreContains(5553959294330954288ULL));
        assert([[NSUserDefaults.standardUserDefaults arrayForKey:@"ChunqingRevokedMessageIDs"] count] == 1);
        for (uint64_t id = 1; id <= kCQRevokedStoreLimit; ++id) CQRevokedStoreRemember(id);
        assert(!CQRevokedStoreContains(5553959294330954288ULL) && CQRevokedStoreContains(1) &&
               CQRevokedStoreContains(kCQRevokedStoreLimit));
        CQRevokedStoreReset();
        assert(!CQRevokedStoreContains(1));
        assert(!CQGroupRoleInstall(nullptr, 0, &error) && error && !CQGroupRoleIsInstalled());

        // 企业联系人朋友圈：只认 @openim 结尾的 ID，开关打开才藏。
        assert(CQInterfaceIsWeComUser("1688850000000001@openim"));
        assert(!CQInterfaceIsWeComUser("@openim") && !CQInterfaceIsWeComUser("wxid_abc"));
        assert(!CQInterfaceIsWeComUser("123@chatroom") && !CQInterfaceIsWeComUser("a@openim2"));
        assert(!CQInterfaceHidesMoment("1688850000000001@openim"));
        set(@{@"ChunqingHideWeComMoments": @YES});
        assert(CQInterfaceHidesMoment("1688850000000001@openim") && !CQInterfaceHidesMoment("wxid_abc"));
        set(@{});

        // 自动下载原图和视频：只把图片和视频的预载优先级 400 改成 0。
        assert(CQInterfaceMediaPriority(0x20, 400) == 400);
        set(@{@"ChunqingAutoMedia": @YES});
        assert(CQInterfaceMediaPriority(0x20, 400) == 0);
        assert(CQInterfaceMediaPriority(2, 400) == 0 && CQInterfaceMediaPriority(3, 400) == 0);
        assert(CQInterfaceMediaPriority(1, 400) == 400);
        assert(CQInterfaceMediaPriority(0x1f, 260) == 260);
        assert(CQInterfaceMediaPriority(0x20, 0) == 0);
        set(@{});

        // 屏蔽崩溃与日志上报：两项统计开关一起当作关闭，其他开关不受影响。
        assert(!CQInterfaceBlocksUploads() && !CQInterfaceClearsFlag("clicfg_xwechat_switch_session_report_enable"));
        set(@{@"ChunqingBlockCrashReport": @YES});
        assert(CQInterfaceBlocksUploads());
        assert(CQInterfaceClearsFlag("clicfg_xwechat_switch_session_report_enable"));
        assert(CQInterfaceClearsFlag("clicfg_unified_pc_ad_kv_report_open"));
        assert(!CQInterfaceClearsFlag("clicfg_unified_pc_sns_ad_supported"));
        set(@{@"ChunqingMuteVideo": @YES, @"ChunqingHideShop": @YES});

        // 五处时间判断：改写、还原、有一处对不上就一处都不改。
        auto *code = static_cast<uint32_t *>(mmap(nullptr, 0x4000, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0));
        CQCodeSite sites[5] = {};
        for (int site = 0; site < 5; ++site) {
            sites[site].address = site * 0x100;
            for (int word = 0; word < 12; ++word) sites[site].words[word] = 0xD503201F;
            sites[site].words[2] = site < 3 ? kCompareFiveMinutes : kCompareBelowFiveMinutes;
            memcpy(code + site * 0x40, sites[site].words, sizeof(sites[site].words));
        }
        const uintptr_t base = reinterpret_cast<uintptr_t>(code);
        code[0x80] = 0;
        assert(!PatchMessageTime(sites, base, &error) && code[2] == kCompareFiveMinutes);
        code[0x80] = 0xD503201F;
        assert(PatchMessageTime(sites, base, &error));
        assert(code[2] == kCompareZero && code[0x42] == kCompareZero && code[0x82] == kCompareZero);
        assert(code[0xC2] == kCompareOne && code[0x102] == kCompareOne);
        assert(RestoreMessageTime(&error) && code[2] == kCompareFiveMinutes && code[0x82] == kCompareFiveMinutes);
        assert(code[0xC2] == kCompareBelowFiveMinutes && code[0x102] == kCompareBelowFiveMinutes);
        // 资料卡：整段一致才改一条，还原回原值；对不上就不改。
        CQCodeSite stranger = {0x2000, {}};
        for (int word = 0; word < 12; ++word) stranger.words[word] = 0x11110000 + word;
        assert(mprotect(code, 0x4000, PROT_READ | PROT_WRITE) == 0);
        memcpy(code + 0x800, stranger.words, sizeof(stranger.words));
        TimePatch strangerPatch = {};
        assert(PatchWord(stranger, 6, kNop, base, strangerPatch, &error) && code[0x806] == kNop);
        assert(RestoreWord(strangerPatch, &error) && code[0x806] == 0x11110006 && !strangerPatch.address);
        assert(mprotect(code, 0x4000, PROT_READ | PROT_WRITE) == 0);
        code[0x80B] = 0;
        assert(!PatchWord(stranger, 6, kNop, base, strangerPatch, &error) && code[0x806] == 0x11110006);
        assert(Uninstall(&error) && flag(&other, 2, 1) == 321);
        puts("test-interface: ok");
    }
}
