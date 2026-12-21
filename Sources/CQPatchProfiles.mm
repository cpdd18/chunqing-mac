#import "CQPatchProfiles.h"
#import "CQProcess.h"
#import "CQCodePatch.h"

#import <Foundation/Foundation.h>
#import <CommonCrypto/CommonDigest.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <mach-o/dyld.h>
#import <arpa/inet.h>
#import <mach-o/fat.h>
#import <mach-o/loader.h>
#import <libkern/OSCacheControl.h>
#import <sys/mman.h>
#import <unistd.h>

#include <algorithm>
#include <array>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <string>
#include <vector>

namespace {

constexpr const char *kBundleIdentifier = "com.tencent.xinWeChat";

constexpr uint32_t kArm64CpuType = CPU_TYPE_ARM64;

constexpr size_t kPatchLength = 4;  // 一条 arm64 指令

constexpr const char *kHash270627 = "b570a5e8036ee03720cea62708edaec292ebf981b7a4ccd4aad840199c2d54d3";
constexpr const char *kHash270692 = "1e9224f77921873f96ccc8559972a76bd31974a7f94831b23c0cf473eecb4f36";

constexpr CQInterfaceSites kInterface270689 = {
    .flagValue = {0x3da4b00,
        {0xD10183FF, 0xA9044FF4, 0xA9057BFD, 0x910143FD,
         0xAA0103F3, 0x4F05E540, 0xAD0083E0, 0xFD001BE0,
         0x910043F4, 0x910043E8, 0xAA0203E1, 0x97FFFD52}},
    .discoverVisible = {0x1abb7bc,
        {0xD10203FF, 0xA90557F6, 0xA9064FF4, 0xA9077BFD,
         0x9101C3FD, 0xAA0103F3, 0xAA0003F4, 0x94893E8C,
         0xF9400008, 0xF9403509, 0x910003E8, 0xD63F0120}},
    .sidebarVisible = {0x1abbad4,
        {0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
         0xAA0003F3, 0x94893DC8, 0xF9400008, 0xF9403509,
         0x910003E8, 0xD63F0120, 0xF94003E0, 0xF9400008}},
    .shopVisible = {0x3dd4fa8,
        {0xA9BB6FFC, 0xA9015FF8, 0xA90257F6, 0xA9034FF4,
         0xA9047BFD, 0x910103FD, 0xD10943FF, 0x9102C3E8,
         0x90023E89, 0xF9417929, 0xF9400129, 0xF81B83A9}},
    .shopEntrance = {0x3dd52ac,
        {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD,
         0x52800700, 0x94A82AE4, 0xF90007E0, 0xF001B9E8,
         0x3DC00100, 0x3C8103E0, 0x52800F28, 0x79006008}},
    // 由 preview_video_mute_setting 的读取处（0x1cd4d28、0x1280274）确认。
    .boolSetting = {0x3bfda24,
        {0xD105C3FF, 0xA9146FFC, 0xA9154FF4, 0xA9167BFD,
         0x910583FD, 0xAA0203F3, 0xF0024D28, 0xF9417908,
         0xF9400108, 0xF81D83A8, 0xF9401800, 0xB4000280}},
    // 0x2c5dd28 读 gAutoDownloadFileSize 时调用它；位于 boolSetting 前 0x180，22 处调用方。
    .intSetting = {0x3bfd8a4,
        {0xD105C3FF, 0xA9146FFC, 0xA9154FF4, 0xA9167BFD,
         0x910583FD, 0xAA0203F3, 0xF0024D28, 0xF9417908,
         0xF9400108, 0xF81D83A8, 0xF9401800, 0xB4000280}},
    // mars cmd_processor：Enter uploadcrash / UploadLOG Choice 之后调用，返回后直接跳到结尾。
    .crashUpload = {0x5349f64,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD10C43FF,
         0xAA0203F3, 0xAA0103F5, 0xAA0003F4, 0xF00192C8}},
    .logUpload = {0x5348f98,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD112C3FF,
         0xA90083E2, 0xAA0103FA, 0x9109C3F9, 0x900192E8}},
    // 资料卡数据：ldrb 好友标记 0x90/0x91，都不是就问「是不是陌生人」，是就直接返回。
    .strangerDetails = {0xcd4788,
        {0x39424348, 0x370000C8, 0x39424748, 0x37000088,
         0xAA1403E0, 0x97FFCA7E, 0x37004560, 0x39424F48,
         0x52000108, 0xB9408B49, 0x7200013F, 0x1A8813E8}},
    // 置顶折叠：可见行数 < 置顶行高合计才折叠，改成总是允许。
    .stickyFold = {0x968598,
        {0x0B180338, 0x39474268, 0x34000068, 0x94001E09,
         0x14000002, 0x52800000, 0x0B000308, 0x6B0802FF,
         0x1A9F27E1, 0xAA1303E0, 0x94000060, 0x6B1502DF}},
    // 媒体下载：收到消息时的预载请求优先级 400，改成和点开时一样的 0 即真正下载。
    .mediaDownload = {0x2a05780,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD11583FF,
         0xAA0803F3, 0x910283F9, 0xF002DCE8, 0xF9417908}},
    .messageTime = {
        {0x8a34ac,
            {0x6B0002FF, 0x9A888148, 0xF104B11F, 0x1A9F97FA,
             0x14000002, 0x5280003A, 0x4F05E540, 0xAD0183E0,
             0x3D8017E0, 0xFD0033E0, 0x3900D3FF, 0xF9001FFF}},
        {0x8a3af4,
            {0x6B0002FF, 0x9A888148, 0xF104B11F, 0x1A9F97FC,
             0x14000002, 0x5280003C, 0x4F05E540, 0xAD0103E0,
             0x3D8013E0, 0xFD002BE0, 0x390093FF, 0xF90017FF}},
        {0x8a40e8,
            {0x6B0002FF, 0x9A888148, 0xF104B11F, 0x1A9F97FC,
             0x4F05E540, 0xAD0103E0, 0x3D8013E0, 0xFD002BE0,
             0x390093FF, 0xF90017FF, 0xB90033FF, 0xF9001FFF}},
        // 单条消息按顺序插入列表，自己刚发出的消息走这里。
        {0x8af860,
            {0x6B00013F, 0x9A888148, 0xF104B51F, 0x54000503,
             0xF94023F3, 0xF9021BF5, 0xD103C3A8, 0x910F83E0,
             0x9110C3E1, 0x910173E2, 0x910E72A3, 0x94007E87}},
        {0x8b07d8,
            {0x6B00013F, 0x9A888148, 0xF104B51F, 0x54000543,
             0xF94023F9, 0xF903B3F3, 0xD103C3A8, 0x911C43E0,
             0x911D83E1, 0x910173E2, 0x910E7263, 0x94007AA9}},
    },
    .snsItem = {0x428058c,
        {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD,
         0x9100C3FD, 0xAA0003F3, 0xAA0003F4, 0xF8040E9F,
         0xAA0003F5, 0xF8060EBF, 0x6F00E400, 0xAA0003F6}},
};

// 270689（4.2.1.97）arm64。每处 12 条指令在文件里只出现一次。
constexpr CQFavoriteVoiceSites kFavoriteVoice270689 = {
    // bl 基类标志函数，再 and w0, w0, #0xfffffffe 清掉「转发」位。
    .menuFlags = {0x109510c,
        {0xA9BF7BFD, 0x910003FD, 0x97FEFF7B, 0x121F7800,
         0xA8C17BFD, 0xD65F03C0, 0xA9BC6FFC, 0xA90157F6,
         0xA9024FF4, 0xA9037BFD, 0x9100C3FD, 0xD11C43FF}},
    // 类型 3（语音）在跳转表里直接返回错误码 5。
    .convertItem = {0x3de2918,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD10743FF,
         0xAA0103F3, 0xAA0003F4, 0xD103C3B6, 0xD0023E08}},
    .convertDataItem = {0x3de52ac,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD10A43FF,
         0xAA0103F3, 0xAA0003F4, 0xF0023DE8, 0xF9417908}},
    .firstDataItem = {0x41b981c,
        {0xA9BE4FF4, 0xA9017BFD, 0x910043FD, 0xAA0003F3,
         0x97FFF645, 0xF9410268, 0xF9410669, 0xEB09011F,
         0x9A8803E0, 0xA9417BFD, 0xA8C24FF4, 0xD65F03C0}},
    .localPath = {0x3e005a4,
        {0xD10743FF, 0xA91867FA, 0xA9195FF8, 0xA91A57F6,
         0xA91B4FF4, 0xA91C7BFD, 0x910703FD, 0xAA0203F4,
         0xAA0103F6, 0xAA0003F7, 0xAA0803F3, 0x90023D28}},
    .alternatePath = {0x3dfe60c,
        {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD,
         0xAA0803F3, 0x4F05E540, 0x3D8003E0, 0xFD000BE0,
         0x910003E8, 0x52800002, 0x94000022, 0xA94023E1}},
    // make_shared<语音消息>，分配 0x610 字节。
    .makeVoice = {0x3b60dac,
        {0xA9BB67FA, 0xA9015FF8, 0xA90257F6, 0xA9034FF4,
         0xA9047BFD, 0x910103FD, 0xAA0403F5, 0xAA0303F6,
         0xAA0203F7, 0xAA0103F8, 0xAA0803F4, 0x5280C200}},
    // 只分配基类大小，语音数据会丢。
    .baseClone = {0x420a3f8,
        {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD,
         0xAA0003E1, 0xAA0803F3, 0x910003E8, 0xD10047A0,
         0x94003F33, 0x3DC003E0, 0x3D800260, 0xA9437BFD}},
    .voiceContext = {0x3d0c07c,
        {0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
         0xAA0803F3, 0xF0028228, 0xF9418100, 0xF9400008,
         0xF9403509, 0x910003E8, 0xD63F0120, 0x3DC003E0}},
    .voiceDatabase = {0x3c24d10,
        {0xF9401809, 0x3CC28000, 0x3D800100, 0xB4000089,
         0x91002128, 0x52800029, 0xF8290108, 0xD65F03C0,
         0xF941A40A, 0xF941A809, 0xA900250A, 0xB4000089}},
    .voiceStore = {0x21b5a84,
        {0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
         0xAA0003F4, 0xAA0803F3, 0x90033408, 0x91172108,
         0xF81E83A8, 0x4F05E540, 0xAD0103E0, 0x910083E8}},
    .voiceBytes = {0x2798540,
        {0xF9440C00, 0x14016D58, 0xA9BB67FA, 0xA9015FF8,
         0xA90257F6, 0xA9034FF4, 0xA9047BFD, 0x910103FD,
         0xD14007FF, 0xD123C3FF, 0xAA0103F4, 0xAA0003F3}},
    .voiceDownload = {0x2792e80,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD13543FF,
         0xAA0403F5, 0xAA0303F8, 0xAA0103F6, 0xAA0003FC}},
    .awaitPromise = {0x5d0ce60,
        {0xD10483FF, 0xA90F6FFC, 0xA9104FF4, 0xA9117BFD,
         0x910443FD, 0xAA0003F3, 0x900144C8, 0xF9417908,
         0xF9400108, 0xF81D83A8, 0x97FFC98E, 0xB7F807C0}},
    .application = {0x3d0b208,
        {0x90028248, 0xF9418100, 0xD65F03C0, 0xD100C3FF,
         0xA9014FF4, 0xA9027BFD, 0x910083FD, 0xF9405400,
         0xF9400428, 0x3DC00020, 0x3D8003E0, 0xB4000088}},
    .workScope = {0x3d0c108,
        {0xF9414C09, 0x3DC0A400, 0x3D800100, 0xB4000089,
         0x91002128, 0x52800029, 0xF8290108, 0xD65F03C0,
         0xF9413000, 0xD65F03C0, 0xD10183FF, 0xA9025FF8}},
    // 这 12 条在文件里不止一处，按准确地址使用。
    .launch = {0x3c00738,
        {0xD106C3FF, 0xA9166FFC, 0xA9175FF8, 0xA91857F6,
         0xA9194FF4, 0xA91A7BFD, 0x910683FD, 0xAA0303F3,
         0xAA0203F7, 0xAA0103F4, 0xAA0003F5, 0xAA0803F6}},
    .copyDataItem = {0x41b4cc4,
        {0x17FFFF9F, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD,
         0xAA0103F4, 0xAA0003F3, 0x97FDE379, 0x91160260,
         0x91160281, 0x9400003A, 0x91164260, 0x91164281}},
    .destroyDataItem = {0xe6a190,
        {0xA9BE4FF4, 0xA9017BFD, 0x910043FD, 0xAA0003F3,
         0x9003D6E8, 0x9112C108, 0x91004108, 0xF9000008,
         0xF942E814, 0xB40000B4, 0x91002288, 0x92800009}},
    .voiceVtable = 0x8912ed8,
};

// 270692 群主管理员标识。消息格子 +0x258 指向消息，消息 +0x120 起是群 ID、自己、发言人三个字符串。
constexpr CQGroupRoleSites kGroupRole270692 = {
    .senderName = {0x519ac0,
        {0xD10143FF, 0xA90257F6, 0xA9034FF4, 0xA9047BFD,
         0x910103FD, 0xAA0103F3, 0xAA0003F4, 0xF9400415,
         0xF941CEA0, 0x528000C1, 0x941C64BA, 0xF941CEA0}},
    .storageCreate = {0x264cd6c,
        {0xD101C3FF, 0xA90267FA, 0xA9035FF8, 0xA90457F6,
         0xA9054FF4, 0xA9067BFD, 0x910183FD, 0xAA0203E3,
         0xAA0003F3, 0x52800082, 0x942ABBEB, 0x91016000}},
    .storageDestroy = {0x2688430,
        {0xA9BD57F6, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
         0xAA0003F3, 0xF0031028, 0x91134108, 0xF9000008,
         0x9100A108, 0xAA0003F4, 0xF8058E88, 0xF9404C15}},
    .roomInfo = {0x265222c,
        {0xA9BC6FFC, 0xA90157F6, 0xA9024FF4, 0xA9037BFD,
         0x9100C3FD, 0xD11083FF, 0xAA0003F4, 0xAA0803F3,
         0xD002FC48, 0xF9417908, 0xF9400108, 0xF81C83A8}},
    .storageVtable = 0x888f4d0,
    .releaseWeak = 0x680ad80,
    .releaseWeakWords = {0xD00116D0, 0xF943C210, 0xD61F0200},
    .rowLayout = {0x511400,
        {0xA9BC6FFC, 0xA90157F6, 0xA9024FF4, 0xA9037BFD,
         0x9100C3FD, 0xD11603FF, 0xAA0103F4, 0xAA0003F3,
         0xF0040648, 0xF9417908, 0xF9400108, 0xF81C83A8}},
    .qtFromLatin1 = {0x65e9f7c,
        {0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
         0xB4000100, 0x3100043F, 0x540000C1, 0xAA0003F3,
         0x940880E8, 0xAA0003E1, 0xAA1303E0, 0x14000002}},
    .qtObjectName = {0x66ca930,
        {0xF9400409, 0xF9401929, 0xB4000149, 0xF9401529,
         0xF9000109, 0xB9400128, 0x51000508, 0x31000D1F,
         0x540000E8, 0x52800028, 0xB8E80128, 0xD65F03C0}},
    .qtSetObjectName = {0x66ca970,
        {0xD10183FF, 0xA90357F6, 0xA9044FF4, 0xA9057BFD,
         0x910143FD, 0xAA0103F4, 0xAA0003F3, 0xD000F888,
         0xF9417908, 0xF9400108, 0xF90017E8, 0xF9400415}},
    .qtSetStyleSheet = {0x60dbfbc,
        {0xA9BD57F6, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
         0xF9401408, 0x39404908, 0x37100508, 0xAA0103F5,
         0xAA0003F4, 0xF9400413, 0xAA1303E0, 0x97FFE362}},
    .qtSetAttribute = {0x60d5724,
        {0xD10183FF, 0xA9025FF8, 0xA90357F6, 0xA9044FF4,
         0xA9057BFD, 0x910143FD, 0x71007C3F, 0x540000AC,
         0xF9401408, 0x91002108, 0xAA0103E9, 0x14000007}},
    .qtDeallocate = {0x659307c,
        {0xF0013CA8, 0x91070108, 0xEB08001F, 0x54000040,
         0x1409DCC4, 0xD65F03C0, 0xB9400029, 0x6B09000A,
         0x5400006A, 0x52800000, 0xD65F03C0, 0xB9400048}},
};

constexpr CQInterfaceSites kInterface270692 = {
    .flagValue = {0x3dced80,
        {0xD10183FF, 0xA9044FF4, 0xA9057BFD, 0x910143FD,
         0xAA0103F3, 0x4F05E540, 0xAD0083E0, 0xFD001BE0,
         0x910043F4, 0x910043E8, 0xAA0203E1, 0x97FFFD4B}},
    .discoverVisible = {0x1ad04fc,
        {0xD10203FF, 0xA90557F6, 0xA9064FF4, 0xA9077BFD,
         0x9101C3FD, 0xAA0103F3, 0xAA0003F4, 0x94899253,
         0xF9400008, 0xF9403509, 0x910003E8, 0xD63F0120}},
    .sidebarVisible = {0x1ad0814,
        {0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
         0xAA0003F3, 0x9489918F, 0xF9400008, 0xF9403509,
         0x910003E8, 0xD63F0120, 0xF94003E0, 0xF9400008}},
    .shopVisible = {0x3dff2a8,
        {0xA9BB6FFC, 0xA9015FF8, 0xA90257F6, 0xA9034FF4,
         0xA9047BFD, 0x910103FD, 0xD10943FF, 0x9102C3E8,
         0xB0023EE9, 0xF9417929, 0xF9400129, 0xF81B83A9}},
    .shopEntrance = {0x3dff5ac,
        {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD,
         0x52800700, 0x94A82B32, 0xF90007E0, 0xD001BA28,
         0x3DC1C900, 0x3C8103E0, 0x52800F28, 0x79006008}},
    // 由 preview_video_mute_setting 的读取处确认。
    .boolSetting = {0x3c27a24,
        {0xD105C3FF, 0xA9146FFC, 0xA9154FF4, 0xA9167BFD,
         0x910583FD, 0xAA0203F3, 0xB0024DA8, 0xF9417908,
         0xF9400108, 0xF81D83A8, 0xF9401800, 0xB4000280}},
    // 0x2c87a28 读 gAutoDownloadFileSize（默认 20，随后 lsl #20 得到字节数）时调用它。
    .intSetting = {0x3c278a4,
        {0xD105C3FF, 0xA9146FFC, 0xA9154FF4, 0xA9167BFD,
         0x910583FD, 0xAA0203F3, 0xB0024DA8, 0xF9417908,
         0xF9400108, 0xF81D83A8, 0xF9401800, 0xB4000280}},
    // mars cmd_processor：Enter uploadcrash / UploadLOG Choice 之后调用，返回后直接跳到结尾。
    .crashUpload = {0x5375478,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD10C43FF,
         0xAA0203F3, 0xAA0103F5, 0xAA0003F4, 0xF0019328}},
    .logUpload = {0x53744ac,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD112C3FF,
         0xA90083E2, 0xAA0103FA, 0x9109C3F9, 0x90019348}},
    // 资料卡数据：ldrb 好友标记 0x90/0x91，都不是就问「是不是陌生人」，是就直接返回。
    .strangerDetails = {0xce1148,
        {0x39424348, 0x370000C8, 0x39424748, 0x37000088,
         0xAA1403E0, 0x97FFCA7E, 0x37004560, 0x39424F48,
         0x52000108, 0xB9408B49, 0x7200013F, 0x1A8813E8}},
    // 置顶折叠：可见行数 < 置顶行高合计才折叠，改成总是允许。
    .stickyFold = {0x96bb98,
        {0x0B180338, 0x39474268, 0x34000068, 0x94001E09,
         0x14000002, 0x52800000, 0x0B000308, 0x6B0802FF,
         0x1A9F27E1, 0xAA1303E0, 0x94000060, 0x6B1502DF}},
    // 媒体下载：收到消息时的预载请求优先级 400，改成和点开时一样的 0 即真正下载。
    .mediaDownload = {0x2a2f480,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD11583FF,
         0xAA0803F3, 0x910283F9, 0xB002DD68, 0xF9417908}},
    .messageTime = {
        {0x8a6b2c,
            {0x6B0002FF, 0x9A888148, 0xF104B11F, 0x1A9F97FA,
             0x14000002, 0x5280003A, 0x4F05E540, 0xAD0183E0,
             0x3D8017E0, 0xFD0033E0, 0x3900D3FF, 0xF9001FFF}},
        {0x8a7174,
            {0x6B0002FF, 0x9A888148, 0xF104B11F, 0x1A9F97FC,
             0x14000002, 0x5280003C, 0x4F05E540, 0xAD0103E0,
             0x3D8013E0, 0xFD002BE0, 0x390093FF, 0xF90017FF}},
        {0x8a7768,
            {0x6B0002FF, 0x9A888148, 0xF104B11F, 0x1A9F97FC,
             0x4F05E540, 0xAD0103E0, 0x3D8013E0, 0xFD002BE0,
             0x390093FF, 0xF90017FF, 0xB90033FF, 0xF9001FFF}},
        // 单条消息按顺序插入列表，自己刚发出的消息走这里。
        {0x8b2ee0,
            {0x6B00013F, 0x9A888148, 0xF104B51F, 0x54000503,
             0xF94023F3, 0xF9021BF5, 0xD103C3A8, 0x910F83E0,
             0x9110C3E1, 0x910173E2, 0x910E72A3, 0x94007E87}},
        {0x8b3e58,
            {0x6B00013F, 0x9A888148, 0xF104B51F, 0x54000543,
             0xF94023F9, 0xF903B3F3, 0xD103C3A8, 0x911C43E0,
             0x911D83E1, 0x910173E2, 0x910E7263, 0x94007AA9}},
    },
    // 朋友圈动态：由服务器数据建一条，0x42ac180 跳到这里。
    .snsItem = {0x42aab8c,
        {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD,
         0x9100C3FD, 0xAA0003F3, 0xAA0003F4, 0xF8040E9F,
         0xAA0003F5, 0xF8060EBF, 0x6F00E400, 0xAA0003F6}},
    .groupRole = &kGroupRole270692,
};

// 270692（4.2.1.100）。各函数与 270689 逐条一致（只差相对地址），再由调用处核对过目标。
constexpr CQFavoriteVoiceSites kFavoriteVoice270692 = {
    // bl 基类标志函数，再 and w0, w0, #0xfffffffe 清掉「转发」位。
    .menuFlags = {0x10a6c8c,
        {0xA9BF7BFD, 0x910003FD, 0x97FEFF7B, 0x121F7800,
         0xA8C17BFD, 0xD65F03C0, 0xA9BC6FFC, 0xA90157F6,
         0xA9024FF4, 0xA9037BFD, 0x9100C3FD, 0xD11C43FF}},
    // 类型 3（语音）在跳转表里直接返回错误码 5。
    .convertItem = {0x3e0cc18,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD10743FF,
         0xAA0103F3, 0xAA0003F4, 0xD103C3B6, 0x90023E88}},
    .convertDataItem = {0x3e0f5ac,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD10A43FF,
         0xAA0103F3, 0xAA0003F4, 0xB0023E68, 0xF9417908}},
    .firstDataItem = {0x41e3e1c,
        {0xA9BE4FF4, 0xA9017BFD, 0x910043FD, 0xAA0003F3,
         0x97FFF645, 0xF9410268, 0xF9410669, 0xEB09011F,
         0x9A8803E0, 0xA9417BFD, 0xA8C24FF4, 0xD65F03C0}},
    .localPath = {0x3e2a8a4,
        {0xD10743FF, 0xA91867FA, 0xA9195FF8, 0xA91A57F6,
         0xA91B4FF4, 0xA91C7BFD, 0x910703FD, 0xAA0203F4,
         0xAA0103F6, 0xAA0003F7, 0xAA0803F3, 0xD0023D88}},
    .alternatePath = {0x3e2890c,
        {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD,
         0xAA0803F3, 0x4F05E540, 0x3D8003E0, 0xFD000BE0,
         0x910003E8, 0x52800002, 0x94000022, 0xA94023E1}},
    // make_shared<语音消息>，分配 0x610 字节。
    .makeVoice = {0x3b8adac,
        {0xA9BB67FA, 0xA9015FF8, 0xA90257F6, 0xA9034FF4,
         0xA9047BFD, 0x910103FD, 0xAA0403F5, 0xAA0303F6,
         0xAA0203F7, 0xAA0103F8, 0xAA0803F4, 0x5280C200}},
    // 只分配基类大小，语音数据会丢。
    .baseClone = {0x42349f8,
        {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD,
         0xAA0003E1, 0xAA0803F3, 0x910003E8, 0xD10047A0,
         0x94003F33, 0x3DC003E0, 0x3D800260, 0xA9437BFD}},
    .voiceContext = {0x3d35cd8,
        {0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD,
         0xAA0803F3, 0xD00282A8, 0xF9446100, 0xF9400008,
         0xF9403509, 0x910003E8, 0xD63F0120, 0x3DC003E0}},
    .voiceDatabase = {0x3c4e910,
        {0xF9401809, 0x3CC28000, 0x3D800100, 0xB4000089,
         0x91002128, 0x52800029, 0xF8290108, 0xD65F03C0,
         0xF941A40A, 0xF941A809, 0xA900250A, 0xB4000089}},
    .voiceStore = {0x21d9724,
        {0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD,
         0xAA0003F4, 0xAA0803F3, 0xB00334A8, 0x91232108,
         0xF81E83A8, 0x4F05E540, 0xAD0103E0, 0x910083E8}},
    .voiceBytes = {0x27bf7b8,
        {0xF9440C00, 0x140176D2, 0xA9BB67FA, 0xA9015FF8,
         0xA90257F6, 0xA9034FF4, 0xA9047BFD, 0x910103FD,
         0xD14007FF, 0xD123C3FF, 0xAA0103F4, 0xAA0003F3}},
    .voiceDownload = {0x27ba108,
        {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6,
         0xA9044FF4, 0xA9057BFD, 0x910143FD, 0xD13543FF,
         0xAA0403F5, 0xAA0303F8, 0xAA0103F6, 0xAA0003FC}},
    .awaitPromise = {0x5d37e60,
        {0xD10483FF, 0xA90F6FFC, 0xA9104FF4, 0xA9117BFD,
         0x910443FD, 0xAA0003F3, 0xB0014528, 0xF9417908,
         0xF9400108, 0xF81D83A8, 0x97FFC98E, 0xB7F807C0}},
    .application = {0x3d34e64,
        {0xF00282A8, 0xF9446100, 0xD65F03C0, 0xD100C3FF,
         0xA9014FF4, 0xA9027BFD, 0x910083FD, 0xF9405400,
         0xF9400428, 0x3DC00020, 0x3D8003E0, 0xB4000088}},
    .workScope = {0x3d35d64,
        {0xF9414C09, 0x3DC0A400, 0x3D800100, 0xB4000089,
         0x91002128, 0x52800029, 0xF8290108, 0xD65F03C0,
         0xF9413000, 0xD65F03C0, 0xD10183FF, 0xA9025FF8}},
    // 这 12 条在文件里不止一处，按准确地址使用。
    .launch = {0x3c2a738,
        {0xD106C3FF, 0xA9166FFC, 0xA9175FF8, 0xA91857F6,
         0xA9194FF4, 0xA91A7BFD, 0x910683FD, 0xAA0303F3,
         0xAA0203F7, 0xAA0103F4, 0xAA0003F5, 0xAA0803F6}},
    .copyDataItem = {0x41df2c4,
        {0x17FFFF9F, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD,
         0xAA0103F4, 0xAA0003F3, 0x97FDE379, 0x91160260,
         0x91160281, 0x9400003A, 0x91164260, 0x91164281}},
    .destroyDataItem = {0xe7c190,
        {0xA9BE4FF4, 0xA9017BFD, 0x910043FD, 0xAA0003F3,
         0xF003D808, 0x9125A108, 0x91004108, 0xF9000008,
         0xF942E814, 0xB40000B4, 0x91002288, 0x92800009}},
    .voiceVtable = 0x894c388,
};

// Universal wechat.dylib SHA-256 evidence:
//   270135: 5f5a81c4d8b000dec1c7203738fc4dba75ce752b55874fc1b6b5869f9dfb1027
//   270351: 8b08e2f7af764ed4c3c28475d27fb3ebd74dd0de2515a5da677b07f02b88aebc
//   270353: d61eab4f61523936f84e3c98f57395edb15e45d3cd4291adb363e44e63375c98
//   270387: 47c8b5da00df9ec466bec50f04b99907c87fa06356924c6d0fc9003543e4f530
//   270390: 685914bfd55f9e102f3769d2f25e37a0735cd0ce41485b36d5df83de6eecd2b8
//   270604: 99bc904a37bd49f01f09a3086d8eb62185ebaaa8147721239fb00f555c2d0e51
//   270690: fecebaaae486983710a2cad82be4c2dd8505f2f29c992c12b75805ef036b4f44
// 新构建只登记字节窗口唯一、且序言与字段访问都对得上的入口。
// 防撤回 cbz 在 0x4e79a44：两条 ADD 与 270135 相同，CBZ 立即数没变。
// 270351 到 270387 的解析器在补丁点前 0x270。270390 在前 0x278。
// 270604 的解析器在补丁点前 0x1B8。灰字仍写 +0x1D0、+0x218、+0x230。
const CQPatchProfile kProfiles[] = {
    {
        .shortVersion = "4.1.15",
        .buildVersion = "270135",
        .displayVersion = "4.1.15.55",
        .dylibSHA256 = "5f5a81c4d8b000dec1c7203738fc4dba75ce752b55874fc1b6b5869f9dfb1027",
        .patchAddress = 0x4d1fb48,
        .expectedBytes = {0x40, 0x10, 0x00, 0x34},
        .replacementBytes = {0x82, 0x00, 0x00, 0x14},
        .revokeParserAddress = 0x4d1f8d8,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        .messageFinalizerAddress = 0x4CBC3AC,
        .messageFinalizerContinuation = 0x4CBC3B8,
        .messageFinalizerPrologue = {0x39496008, 0x7100051F, 0x7A400820, 0x54000360},
        .messageServerIDOffset = 0xF8,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x130,
        // 构造函数 0x4cbb198 str w,[msg,#0x114]；紧接着 umull #1000 写入 #0x100。
        // 0x278 字节的消息数组按 #0x114 归并（0x3219c38）。只给消息捕获用。
        .messageCreateTimeSecOffset = 0x114,
        .messageCreateTimeMsOffset = 0x100,
        // sub_4D1F8D8 的 revoketime 路径：content → +0x1D0，再 operator= 到这两处。
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        // 气泡「转发」可见性 sub_4D3AE38。类型在 x0+8。类型 34 原样返回 0。
        // 序言是普通建栈，可搬进 16 字节跳板。不是发送函数，voiceSendAddress 仍为 0。
        .voiceMenuGateAddress = 0x4D3AE38,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        // 文本气泡右键菜单收口。复读只登记 270135；其它构建保持置灰。
        .repeatMenuBuilderAddress = 0xCF46AC,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .avatarShapeAddress = 0x1f3c2cc,
        .avatarShapePrologue = {0xD104C3FF, 0x6D0C2BEB, 0x6D0D23E9, 0xA90E67FA},
        // mmui::ChatMasterView::OnSelectedSession。只改前 12 字节（sub/stp/add），
        // 第 4 条 adrp 留在 0x1361c4。序言不匹配就拒绝安装。
        .sessionSelectAddress = 0x1361b8,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        // IsNeedFilterMessage：ReceiveAddMsgList 在写库/刷新会话前调用。
        .messageFilterAddress = 0x31A1204,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        // 转发弹窗主入口 0x186dbac（mov w8,#9; str w8,[sp,#0x1f0]）与子选择页 0x1843474
        // （mov w9,#9; str w9,[sp,#0x220]）。两处 16 字节窗口在 arm64 切片里均唯一。
        .forwardLimitPrimaryAddress = 0x186dbac,
        .forwardLimitPrimaryWindow = {0x52800128, 0xB901F3E8, 0x7940A288, 0x79052FE8},
        .forwardLimitSecondaryAddress = 0x1843474,
        .forwardLimitSecondaryWindow = {0x52800129, 0xB90223E9, 0x390B1BE8, 0x910426A9},
    },
    {
        .shortVersion = "4.2.0",
        .buildVersion = "270351",
        .displayVersion = "4.2.0.15",
        .dylibSHA256 = "8b08e2f7af764ed4c3c28475d27fb3ebd74dd0de2515a5da677b07f02b88aebc",
        // 唯一的 ADD X0,X19,#0x10 / ADD X1,SP,#0xD8。前一条仍是 CBZ X0,+0x208。
        // 下一条 BL 立即数变了，整条 16 字节对不上；补丁只改这 4 字节。
        .patchAddress = 0x4e79a44,
        .expectedBytes = {0x40, 0x10, 0x00, 0x34},
        .replacementBytes = {0x82, 0x00, 0x00, 0x14},
        // 入口 = 补丁点 - 0x270。前 8 条与 270135 相同，跳板只搬前 16 字节。
        .revokeParserAddress = 0x4e797d4,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        // 终结器 0x4e1638c。相对 270135 0x4cbc3ac 的前 0x64 字节相同，
        // 第一处不同是一条 BL 立即数。入口 b.eq 仍是 54000360，目标 = entry+0x78。
        .messageFinalizerAddress = 0x4e1638c,
        .messageFinalizerContinuation = 0x4e16398,
        .messageFinalizerPrologue = {0x39496008, 0x7100051F, 0x7A400820, 0x54000360},
        .messageServerIDOffset = 0xF8,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x130,
        // 构造函数 0x4e15168：str w,[x19,#0x114]；movz #1000；随后 str x,[x19,#0x100]。
        // 同函数 ldr x,[x19,#0x130]。终结器仍访问 +0x0C / +0xF8 / +0x218 / +0x230。
        .messageCreateTimeSecOffset = 0x114,
        .messageCreateTimeMsOffset = 0x100,
        // 0x4e7a420：ADD X0,X19,#0x218；ADD X1,X19,#0x1D0。下一条同样把 #0x230 赋过去。
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        .voiceMenuGateAddress = 0x4e94da8,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        // 长按菜单收口。前 16 字节与 270135 相同，内部窗口回推入口 0xd31de8。
        .repeatMenuBuilderAddress = 0xd31de8,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .avatarShapeAddress = 0x1fabcd4,
        .avatarShapePrologue = {0xD104C3FF, 0x6D0C2BEB, 0x6D0D23E9, 0xA90E67FA},
        // 48 字节内部窗口在两份切片里都只命中一次，回推入口 0x135920。
        // 前 12 字节与 270135 相同。第 4 条仍是 adrp（b004da28），钩子留在原地。
        .sessionSelectAddress = 0x135920,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        // 270351：同一模板由 0x31A1204 编译位移到 0x32AAF68。
        .messageFilterAddress = 0x32AAF68,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        // 评论行 OnContextMenu 调用的菜单构建函数。前 16 字节是可搬走的 stp。
        // 第 5 条仍留在 0x1bfd68c。序言不匹配就拒绝安装。270135 不登记。
        .commentMenuBuilderAddress = 0x1bfd67c,
        .commentMenuBuilderPrologue = {0x6DB923E9, 0xA9016FFC, 0xA90267FA, 0xA9035FF8},
        // 多选控制器 0x7c9174：mov w8,#100；str w8,[x19,#0x38]。选择时和这个字段比。
        // 提示控件 0x7dc900：mov w8,#100；str w8,[x0,#0x200]。文案「最多选择%d条」。
        // 转发校验 0x49dab1c：向量字节长 >= 0x641（101×16）时错误码 2。
        // 三处窗口在 arm64 切片里都只出现一次。其它构建先不登记。
        .multiSelectControllerAddress = 0x7c9174,
        .multiSelectControllerWindow = {0x52800C88, 0xB9003A68, 0xF9400A60, 0x97EF9C9B},
        .multiSelectTipAddress = 0x7dc900,
        .multiSelectTipWindow = {0x52800C88, 0xB9020008, 0x52800021, 0x9463E2E2},
        .multiSelectForwardGateAddress = 0x49dab1c,
        .multiSelectForwardGateWindow = {
            0xA9402289, 0xCB090108, 0xF119051F, 0x54000063,
            0x52800048, 0x14000006, 0xAA1403E0, 0x52A80001},
        // 提示刷新 0x7dca64：ldr w8,[x19,#0x200] 后把这个数格式化进「最多选择%d条」。
        // 选择拒绝 0x7cc9bc、范围累加 0x7ccee8、溢出判断 0x7cd208 都是
        // ldr w8,[x19,#0x38] 再和已选条数比。对象若在补丁前建好，字段仍是 100。
        .multiSelectTooltipAddress = 0x7dca64,
        .multiSelectTooltipWindow = {0xB9420268, 0xF90003E8, 0x910043E8, 0x97E22C50},
        .multiSelectCountGateAddress = 0x7cc9bc,
        .multiSelectCountGateWindow = {0xB9403A68, 0x6B08001F, 0x54000E2A, 0xF9401260},
        .multiSelectRangeGateAddress = 0x7ccee8,
        .multiSelectRangeGateWindow = {0xB9403A68, 0x0B140014, 0x6B08029F, 0x540018AD},
        .multiSelectOverflowGateAddress = 0x7cd208,
        .multiSelectOverflowGateWindow = {0xB9403A68, 0x6B08029F, 0x1A9FD7E0, 0xF9405FF3},
        // 选择到这里 0x9459cc：虚调用 +0xc0 取出范围条数，cmp w0,#100，
        // b.lt 才继续。窗口在 arm64 切片里只出现一次。
        .multiSelectReachGateAddress = 0x9459cc,
        .multiSelectReachGateWindow = {
            0xF9400008, 0xF9406108, 0xAA0003F3, 0xD63F0100, 0x7101901F, 0x540004AB},
        // 转发弹窗主入口 0x18c4440 与子选择页 0x1899970，窗口在 arm64 切片里均唯一。
        .forwardLimitPrimaryAddress = 0x18c4440,
        .forwardLimitPrimaryWindow = {0x52800128, 0xB901F3E8, 0x7940A288, 0x79052FE8},
        .forwardLimitSecondaryAddress = 0x1899970,
        .forwardLimitSecondaryWindow = {0x52800129, 0xB90223E9, 0x390B1BE8, 0x910426A9},
        // ChatVoiceItemViewModel 构造 0x78e98c。前 16 字节出现多次，44 字节只命中这一处。
        // 第 11 条是 bl，钩子只搬走前 4 条。
        .voiceAutoTextSetStateAddress = 0x78e98c,
        .voiceAutoTextSetStateWindow = {
            0xD10143FF, 0xA90257F6, 0xA9034FF4, 0xA9047BFD, 0x910103FD,
            0xAA0303F4, 0xAA0203F5, 0xAA0103F6, 0xAA0003F3, 0xD2800001,
            0x95A6C881},
        // sub_7954DC。菜单在视图模型 +256 那一位为 0 时用 w1=1 调用。
        // 32 字节只命中这一处。第 8 条是 adrp，只核对，不搬走。
        .voiceAutoTextOnClickAddress = 0x7954dc,
        .voiceAutoTextOnClickWindow = {
            0xD10483FF, 0xA90E6FFC, 0xA90F57F6, 0xA9104FF4, 0xA9117BFD,
            0x910443FD, 0xAA0003F3, 0xB004A728},
        .voiceAutoTextFeatureCheckAddress = 0,
    },
    {
        .shortVersion = "4.2.0",
        .buildVersion = "270353",
        .displayVersion = "4.2.0.17",
        .dylibSHA256 = "d61eab4f61523936f84e3c98f57395edb15e45d3cd4291adb363e44e63375c98",
        // 相对 270351 0x4e79a44 位移 +0x39c0。CBZ 立即数仍是 +0x208，
        // 后面两条仍是 ADD X0,X19,#0x10 和 ADD X1,SP,#0xD8。
        .patchAddress = 0x4e7d404,
        .expectedBytes = {0x40, 0x10, 0x00, 0x34},
        .replacementBytes = {0x82, 0x00, 0x00, 0x14},
        .revokeParserAddress = 0x4e7d194,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        .messageFinalizerAddress = 0x4e19d4c,
        .messageFinalizerContinuation = 0x4e19d58,
        .messageFinalizerPrologue = {0x39496008, 0x7100051F, 0x7A400820, 0x54000360},
        .messageServerIDOffset = 0xF8,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x130,
        .messageCreateTimeSecOffset = 0x114,
        .messageCreateTimeMsOffset = 0x100,
        // 0x4e7dde0：ADD X0,X19,#0x218；ADD X1,X19,#0x1D0；再 ADD X0,X19,#0x230。
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        .voiceMenuGateAddress = 0x4e98768,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        .repeatMenuBuilderAddress = 0xd34fec,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .avatarShapeAddress = 0x1faf0e0,
        .avatarShapePrologue = {0xD104C3FF, 0x6D0C2BEB, 0x6D0D23E9, 0xA90E67FA},
        // 前 12 字节与 270351 相同。第 4 条仍是 adrp，立即数变成 f004da28，钩子留在原地。
        .sessionSelectAddress = 0x137920,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        .messageFilterAddress = 0x32ae6ec,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        // 菜单入口序言与 270351 相同，但表情记录有两份相同函数体，评论复读不登记。
        .commentMenuBuilderAddress = 0x1c00a88,
        .commentMenuBuilderPrologue = {0x6DB923E9, 0xA9016FFC, 0xA90267FA, 0xA9035FF8},
    },
    {
        .shortVersion = "4.2.0",
        .buildVersion = "270387",
        .displayVersion = "4.2.0.51",
        .dylibSHA256 = "47c8b5da00df9ec466bec50f04b99907c87fa06356924c6d0fc9003543e4f530",
        // 解析器 0x464f498 后 0x270 仍是 CBZ W0,+0x208，
        // 接着 ADD X0,X19,#0x10 和 ADD X1,SP,#0xD8。整段只出现一次。
        .patchAddress = 0x464f708,
        .expectedBytes = {0x40, 0x10, 0x00, 0x34},
        .replacementBytes = {0x82, 0x00, 0x00, 0x14},
        .revokeParserAddress = 0x464f498,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        .messageFinalizerAddress = 0x45fc390,
        .messageFinalizerContinuation = 0x45fc39c,
        .messageFinalizerPrologue = {0x39496008, 0x7100051F, 0x7A400820, 0x54000360},
        .messageServerIDOffset = 0xF8,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x130,
        .messageCreateTimeSecOffset = 0x114,
        .messageCreateTimeMsOffset = 0x100,
        // 解析器 +0xC4C：ADD X0,X19,#0x218；ADD X1,X19,#0x1D0；再 ADD X0,X19,#0x230。
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        .voiceMenuGateAddress = 0x46684a4,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        .repeatMenuBuilderAddress = 0xccbe90,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        // 绘制函数在 0x1dd2360，序言相同。XAvatar 虚表前几槽和大量控件共用，对不上，不登记。
        .sessionSelectAddress = 0x13561c,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        .messageFilterAddress = 0x2df0420,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        // 菜单序言对得上。表情记录仍有两份相同函数体，评论复读不登记。
        .commentMenuBuilderAddress = 0x1a6bfdc,
        .commentMenuBuilderPrologue = {0x6DB923E9, 0xA9016FFC, 0xA90267FA, 0xA9035FF8},
    },
    {
        .shortVersion = "4.2.0",
        .buildVersion = "270390",
        .displayVersion = "4.2.0.54",
        .dylibSHA256 = "685914bfd55f9e102f3769d2f25e37a0735cd0ce41485b36d5df83de6eecd2b8",
        // CBZ W0,+0x208 / ADD X0,X19,#0x10 / ADD X1,SP,#0xD8 只出现一次。
        // 解析器 0x4613ec4 后 0x278 就是这里。中间有一次提前返回，入口仍是这段序言。
        .patchAddress = 0x461413c,
        .expectedBytes = {0x40, 0x10, 0x00, 0x34},
        .replacementBytes = {0x82, 0x00, 0x00, 0x14},
        .revokeParserAddress = 0x4613ec4,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        // 前 4 条与以往相同，而且这 4 条在切片里只出现一次。b.eq 仍是 54000360。
        .messageFinalizerAddress = 0x45c0b2c,
        .messageFinalizerContinuation = 0x45c0b38,
        .messageFinalizerPrologue = {0x39496008, 0x7100051F, 0x7A400820, 0x54000360},
        .messageServerIDOffset = 0xF8,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x130,
        .messageCreateTimeSecOffset = 0x114,
        .messageCreateTimeMsOffset = 0x100,
        // 0x4614904 把新消息 id 写到 +0x1C8。+0x1D0 仍是被替换的字符串。
        // 0x4614b50 起仍是 ADD #0x218、#0x1D0、#0x230。
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        // 前 8 条与 270351 的语音菜单门完全相同，8 条只命中这一处。前 16 字节能搬走。
        .voiceMenuGateAddress = 0x462c82c,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        // 长按菜单 0xccca9c。前 16 条与 270351 只差一条 adrp 和一条 ldr，16 条只命中这一处。
        .repeatMenuBuilderAddress = 0xccca9c,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        // 12 条归一化窗口只命中 0x1dcb5d8。前 4 条与 270351 相同。
        // 仍读 widget+0x1d4 的模式，以及 +0x1d8 / +0x1dc 的半径。
        // 三张虚表在 CQAvatarRound 的 270390 行，+0x1c8 都指向这里。
        .avatarShapeAddress = 0x1dcb5d8,
        .avatarShapePrologue = {0xD104C3FF, 0x6D0C2BEB, 0x6D0D23E9, 0xA90E67FA},
        // 调用点 0x9ef46c：sturb wzr,[x29,#-0x38]；sub x1,x29,#0x38；mov x0,x19；bl。
        // 第 4 条是 adrp 9004bd48，钩子只改前 12 字节。
        .sessionSelectAddress = 0x135740,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        // 前 8 条与 270351 相同，调用点 0x2dd3c8c 仍是 add x1,sp,#0x210；mov x0,x27；bl。
        // x1 是消息。前 16 字节没有相对跳转。
        .messageFilterAddress = 0x2dd5228,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        // 解析器序言不是全库唯一，身份由唯一调用链确定。前 16 字节没有相对跳转。
        // 字符串赋值是解析器 0x45bf85c 和撤回灰字 0x4614b58 用的那一个。
        .messagePrepareAddress = 0x45bf724,
        .messagePreparePrologue = {0xD10643FF, 0xA9146FFC, 0xA9155FF8, 0xA91657F6},
        .messageStringAssignAddress = 0x6abcf78,
        // 两个评论长按入口都调用这里。辅助函数和虚表在 CQCommentRepeat 的 270390 行。
        .commentMenuBuilderAddress = 0x1a66640,
        .commentMenuBuilderPrologue = {0x6DB923E9, 0xA9016FFC, 0xA90267FA, 0xA9035FF8},
        // 控制器 0x7a5508、提示 0x7b850c 仍是 mov w8,#100。转发 0x42264d4 的 b.lo 与 270351 相同。
        // 选择到这里 0x8fbf7c：虚调用槽从 +0xc0 挪到 +0xc8，cmp w0,#100 后的 b.lt 位移也变了。
        // 这 6 条只出现一次。安装时按实际 b.lt 改成同样位移的无条件跳转。
        .multiSelectControllerAddress = 0x7a5508,
        .multiSelectControllerWindow = {0x52800C88, 0xB9003A68, 0xF9400A60, 0x97EF9D80},
        .multiSelectTipAddress = 0x7b850c,
        .multiSelectTipWindow = {0x52800C88, 0xB9020008, 0x52800021, 0x945C4ED1},
        .multiSelectForwardGateAddress = 0x42264d4,
        .multiSelectForwardGateWindow = {
            0xA9402289, 0xCB090108, 0xF119051F, 0x54000063,
            0x52800048, 0x14000006, 0xAA1403E0, 0x52A80001},
        .multiSelectTooltipAddress = 0x7b8670,
        .multiSelectTooltipWindow = {0xB9420268, 0xF90003E8, 0x910043E8, 0x97E2C31F},
        .multiSelectCountGateAddress = 0x7a89ec,
        .multiSelectCountGateWindow = {0xB9403A68, 0x6B08001F, 0x54000D2A, 0xF9401260},
        .multiSelectRangeGateAddress = 0x7a8ed0,
        .multiSelectRangeGateWindow = {0xB9403A68, 0x0B140014, 0x6B08029F, 0x5400176D},
        .multiSelectOverflowGateAddress = 0x7a91c8,
        .multiSelectOverflowGateWindow = {0xB9403A68, 0x6B08029F, 0x1A9FD7E0, 0xF9405FF3},
        .multiSelectReachGateAddress = 0x8fbf7c,
        .multiSelectReachGateWindow = {
            0xF9400008, 0xF9406508, 0xAA0003F3, 0xD63F0100, 0x7101901F, 0x540003CB},
        // ChatVoiceItemViewModel 构造。前 10 条还有另一处，加上第 11 条 bl 后只命中这里。
        // 虚表 0x9552880 的槽和 270351 一样写到 +0x10、+0x4c0、+0x4c8、+0x500。
        // 前 16 字节是建栈，能搬走。
        .voiceAutoTextSetStateAddress = 0x77152c,
        .voiceAutoTextSetStateWindow = {
            0xD10143FF, 0xA90257F6, 0xA9034FF4, 0xA9047BFD, 0x910103FD,
            0xAA0303F4, 0xAA0203F5, 0xAA0103F6, 0xAA0003F3, 0xD2800001,
            0x9587624D},
        // 菜单在 +0x100 的最低位为 0 时，动作虚表 0x9553648 的槽尾调用这里，w1=1。
        // 32 字节只命中这一处。只核对，不改。
        .voiceAutoTextOnClickAddress = 0x777f1c,
        .voiceAutoTextOnClickWindow = {
            0xD10443FF, 0xA90E57F6, 0xA90F4FF4, 0xA9107BFD, 0x910403FD,
            0xAA0003F3, 0xD0048B28, 0xF9418108},
        // ChatTextItemView 排版。cmp w12,#8 后的 b.ge 只出现这一次。
        // 满 8 个字就截成前 7 个字，再接「…更多」。关掉时这条跳转改成 nop。
        .messageFoldGateAddress = 0x59b34c,
        .messageFoldGateWindow = {
            0x7100219F, 0x54000B2A, 0x92800015, 0xB40000A0, 0xF90133E0, 0xF94137E8},
        .voiceAutoTextFeatureCheckAddress = 0,
        // 消息复制 0x3781ac 写入的 MessageData 虚表。和 270351 的 0xa002468 同一写法。
        .messageDataVtableAddress = 0x979f158,
    },
    {
        .shortVersion = "4.2.1",
        .buildVersion = "270604",
        .displayVersion = "4.2.1",
        .dylibSHA256 = "99bc904a37bd49f01f09a3086d8eb62185ebaaa8147721239fb00f555c2d0e51",
        // 解析器 0x41390a8 仍是 revokemsg 分支。0x4139260 的 CBZ W0,+0xCC
        // 跳过后面会改写正文的块，改成 B +0xCC；成功后落到 0x413932c。
        .patchAddress = 0x4139260,
        .expectedBytes = {0x60, 0x06, 0x00, 0x34},
        .replacementBytes = {0x33, 0x00, 0x00, 0x14},
        .revokeParserAddress = 0x41390a8,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        // 0x4139638 写新消息 id 到 +0x1C8；0x41397b8/0x41397c4 仍把
        // +0x1D0 的灰字复制到 +0x218、+0x230。
        // 终结器 0x40e5efc：ldrb w8,[x0,#0x240] / orn / tbz #0 → 0x40e5f70 /
        // stp x20,x19,[sp,#-0x20]!。顺序与旧版不同，跳板按实际跳转重编码。
        .messageFinalizerAddress = 0x40e5efc,
        .messageFinalizerContinuation = 0x40e5f0c,
        .messageFinalizerPrologue = {0x39490008, 0x2A280028, 0x36000368, 0xA9BE4FF4},
        // 解析器 0x40e4c9c：源 +0x50 → +0xE0，源 +0x20 → +0x118，
        // 源 +0x48 → +0xFC 秒，秒×1000 → +0xE8。对象比 270390 短 0x18。
        .messageServerIDOffset = 0xE0,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x118,
        .messagePushOffset = 0x148,
        .messageCreateTimeSecOffset = 0xFC,
        .messageCreateTimeMsOffset = 0xE8,
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        .voiceMenuGateAddress = 0x4151110,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        .repeatMenuBuilderAddress = 0xc1df34,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        // 绘制函数 0x1cee440。形状模式在 +0x1e4，半径在 +0x1e8/+0x1ec；
        // 0x1cee600 起的绘制代码直接读这三处。
        .avatarShapeAddress = 0x1cee440,
        .avatarShapePrologue = {0xD104C3FF, 0x6D0C2BEB, 0x6D0D23E9, 0xA90E67FA},
        .avatarModeOffset = 0x1E4,
        .avatarRadiusXOffset = 0x1E8,
        .avatarRadiusYOffset = 0x1EC,
        // ChatMasterView::OnSelectedSession 的发射桩。唯一调用点 0x93eda0：
        // sturb wzr,[x29,#-0x40] / sub x1,x29,#0x40 / mov x0,x19 / bl。
        .sessionSelectAddress = 0x11c2dc,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        .messageFilterAddress = 0x29371f8,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        .messagePrepareAddress = 0x40e4c9c,
        .messagePreparePrologue = {0xD10683FF, 0xA9146FFC, 0xA91567FA, 0xA9165FF8},
        // 0x653b1fc 是 libc++ string::operator=(const string&) 的懒绑定桩，
        // 参数是目标串和源串。解析器把赋值内联了：目标已是长串时调用
        // 0x1afd0(dest, char*, len)，否则调用 0x1b050。签名不同，不能换过来。
        .messageStringAssignAddress = 0x653b1fc,
        .commentMenuBuilderAddress = 0x19affc0,
        .commentMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .multiSelectControllerAddress = 0x75811c,
        .multiSelectControllerWindow = {0x52800C88, 0xB9003A68, 0xF9400A60, 0x94010FBA},
        .multiSelectTipAddress = 0x757b84,
        .multiSelectTipWindow = {0x52800C88, 0xB9021008, 0x52800021, 0x945A2B7E},
        .multiSelectForwardGateAddress = 0x3df300c,
        .multiSelectForwardGateWindow = {
            0xA9402269, 0xCB090108, 0xF119051F, 0x54000063,
            0x52800048, 0x14000006, 0xAA1303E0, 0x52A80001},
        .multiSelectTooltipAddress = 0x757ce8,
        .multiSelectTooltipWindow = {0xB9421268, 0xF90003E8, 0x910043E8, 0x97E3E2A3},
        .multiSelectCountGateAddress = 0x75a32c,
        .multiSelectCountGateWindow = {0xB9403A68, 0x6B08001F, 0x5400070A, 0xF9401260},
        .multiSelectRangeGateAddress = 0x75a4e8,
        .multiSelectRangeGateWindow = {0xB9403A68, 0x0B140014, 0x6B08029F, 0x54000F4D},
        .multiSelectOverflowGateAddress = 0x75a6dc,
        .multiSelectOverflowGateWindow = {0xB9403A68, 0x6B08029F, 0x1A9FD7E0, 0xF9405FF3},
        .multiSelectReachGateAddress = 0x857208,
        .multiSelectReachGateWindow = {
            0xAA0003F3, 0xF9400008, 0xF9406508, 0xD63F0100, 0x7101901F, 0x5400040B},
        // ChatVoiceItemViewModel 构造。对象尾部字段比 270390 短 0x40，
        // 但嵌入的 MessageData 仍是复制函数 0x414dbf4 写出的同一布局。
        .voiceAutoTextSetStateAddress = 0x688900,
        .voiceAutoTextSetStateWindow = {
            0xD10143FF, 0xA90257F6, 0xA9034FF4, 0xA9047BFD, 0x910103FD,
            0xAA0303F4, 0xAA0203F5, 0xAA0103F6, 0xAA0003F3, 0xD2800001,
            0x9575C558},
        // 官方「转文字」。菜单 +0x100 最低位为 0 时槽尾调用 0x68f070(视图模型, 1)。
        // 0x68fa34 的序言更接近 270390 的点击，菜单另一条槽才走到它，不出文字。
        .voiceAutoTextOnClickAddress = 0x68f070,
        .voiceAutoTextOnClickWindow = {
            0xD10483FF, 0xA90F57F6, 0xA9104FF4, 0xA9117BFD, 0x910443FD,
            0xAA0003F3, 0xB003DFC8, 0xF9417908},
        // 8 个字才折叠。270604 改成 csetm + b.lt：关掉时把 csetm 改成
        // mov x21,#-1，再把 b.lt 改成跳同一目标的无条件跳转。
        .messageFoldGateAddress = 0x4cf024,
        .messageFoldGateWindow = {
            0x7100217F, 0xDA9FA3F5, 0x5400060B, 0x5280000B, 0xD2800015, 0xD280000C},
        // 消息复制 0x414dbf4 写入的 MessageData 虚表。字段布局与 270390 相同。
        .messageDataVtableAddress = 0x862aac0,
    },
    {
        .shortVersion = "4.2.1",
        .buildVersion = "270627",
        .displayVersion = "4.2.1.35",
        .dylibSHA256 = kHash270627,
        .patchAddress = 0x4132260,
        .expectedBytes = {0x60, 0x06, 0x00, 0x34},
        .replacementBytes = {0x33, 0x00, 0x00, 0x14},
        .revokeParserAddress = 0x41320a8,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        .messageFinalizerAddress = 0x40deefc,
        .messageFinalizerContinuation = 0x40def0c,
        .messageFinalizerPrologue = {0x39490008, 0x2A280028, 0x36000368, 0xA9BE4FF4},
        .messageServerIDOffset = 0xE0,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x118,
        .messagePushOffset = 0x148,
        .messageCreateTimeSecOffset = 0xFC,
        .messageCreateTimeMsOffset = 0xE8,
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        .voiceMenuGateAddress = 0x414a110,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        .repeatMenuBuilderAddress = 0xc1cbb4,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .avatarShapeAddress = 0x1ce5580,
        .avatarShapePrologue = {0xD104C3FF, 0x6D0C2BEB, 0x6D0D23E9, 0xA90E67FA},
        .avatarModeOffset = 0x1E4,
        .avatarRadiusXOffset = 0x1E8,
        .avatarRadiusYOffset = 0x1EC,
        .sessionSelectAddress = 0x10e79c,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        .messageFilterAddress = 0x292e338,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        .messagePrepareAddress = 0x40ddc9c,
        .messagePreparePrologue = {0xD10683FF, 0xA9146FFC, 0xA91567FA, 0xA9165FF8},
        .messageStringAssignAddress = 0x65331fc,
        .commentMenuBuilderAddress = 0x19acc00,
        .commentMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .multiSelectControllerAddress = 0x756d9c,
        .multiSelectControllerWindow = {0x52800C88, 0xB9003A68, 0xF9400A60, 0x94010FBA},
        .multiSelectTipAddress = 0x756804,
        .multiSelectTipWindow = {0x52800C88, 0xB9021008, 0x52800021, 0x945A0CAE},
        .multiSelectForwardGateAddress = 0x3de8fcc,
        .multiSelectForwardGateWindow = {
            0xA9402269, 0xCB090108, 0xF119051F, 0x54000063,
            0x52800048, 0x14000006, 0xAA1303E0, 0x52A80001},
        .multiSelectTooltipAddress = 0x756968,
        .multiSelectTooltipWindow = {0xB9421268, 0xF90003E8, 0x910043E8, 0x97E3E783},
        .multiSelectCountGateAddress = 0x758fac,
        .multiSelectCountGateWindow = {0xB9403A68, 0x6B08001F, 0x5400070A, 0xF9401260},
        .multiSelectRangeGateAddress = 0x759168,
        .multiSelectRangeGateWindow = {0xB9403A68, 0x0B140014, 0x6B08029F, 0x54000F4D},
        .multiSelectOverflowGateAddress = 0x75935c,
        .multiSelectOverflowGateWindow = {0xB9403A68, 0x6B08029F, 0x1A9FD7E0, 0xF9405FF3},
        .multiSelectReachGateAddress = 0x855e88,
        .multiSelectReachGateWindow = {
            0xAA0003F3, 0xF9400008, 0xF9406508, 0xD63F0100, 0x7101901F, 0x5400040B},
        .forwardLimitPrimaryAddress = 0x1655028,
        .forwardLimitPrimaryWindow = {0x52800128, 0xB901F3E8, 0x7940A288, 0x79052FE8},
        .forwardLimitSecondaryAddress = 0x161f3ec,
        .forwardLimitSecondaryWindow = {0x52800129, 0xB90223E9, 0x390B1BE8, 0x910426A9},
        .autoMergeVisibilityAddress = 0x742a84,
        .autoMergeVisibilityWindow = {0x71000ABF, 0x1A9FD7E1, 0xF9411E60, 0x394CD014},
        .autoMergeDefaultCheckedAddress = 0x742bbc,
        .autoMergeDefaultCheckedWindow = {0x52800008, 0x12000101, 0xAA1303E0, 0xA9437BFD},
        .autoMergeSendGateAddress = 0x7c111c,
        .autoMergeSendGateWindow = {0x71000A9F, 0x1A80D3E8, 0x36001088, 0x94D19593},
        .voiceAutoTextSetStateAddress = 0x687400,
        .voiceAutoTextSetStateWindow = {
            0xD10143FF, 0xA90257F6, 0xA9034FF4, 0xA9047BFD, 0x910103FD,
            0xAA0303F4, 0xAA0203F5, 0xAA0103F6, 0xAA0003F3, 0xD2800001, 0x9575AA98},
        .voiceAutoTextOnClickAddress = 0x68db70,
        .voiceAutoTextOnClickWindow = {
            0xD10483FF, 0xA90F57F6, 0xA9104FF4, 0xA9117BFD, 0x910443FD,
            0xAA0003F3, 0xF003DF68, 0xF9417908},
        .messageFoldGateAddress = 0x4cdb24,
        .messageFoldGateWindow = {
            0x7100217F, 0xDA9FA3F5, 0x5400060B, 0x5280000B, 0xD2800015, 0xD280000C},
        .messageDataVtableAddress = 0x861e120,
        .contactFtsSearchAddress = 0x2503540,
        .contactFtsSearchPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .contactFtsItemCtorAddress = 0x405bca0,
        .contactFtsItemCtorPrologue = {0xA9BD57F6, 0xA9014FF4, 0xA9027BFD, 0x910083FD},
        .wcdbGetHandleAddress = 0x4af4a8c,
        .wcdbGetHandlePrologue = {0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD},
        .wcdbGetInnerHandleAddress = 0x4af75ac,
        .wcdbGetInnerHandlePrologue = {0xD10203FF, 0xA9064FF4, 0xA9077BFD, 0x9101C3FD},
        .wcdbHandleDtorAddress = 0x4af749c,
        .wcdbHandleDtorPrologue = {0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD},
        .sqlitePrepareV2Address = 0x4cc8664,
        .sqlitePrepareV2Prologue = {0xAA0403E6, 0xAA0303E5, 0x52801003, 0xD2800004},
        .sqliteStepAddress = 0x4cf5118,
        .sqliteStepPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .sqliteFinalizeAddress = 0x4cf4940,
        .sqliteFinalizePrologue = {0xA9BE4FF4, 0xA9017BFD, 0x910043FD, 0xB40002C0},
        .sqliteColumnInt64Address = 0x4cf59cc,
        .sqliteColumnInt64Prologue = {0xB4000460, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
        .sqliteColumnTextAddress = 0x4cf5a64,
        .sqliteColumnTextPrologue = {0xB4000480, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
        .sqliteColumnBytesAddress = 0x4cf57e4,
        .sqliteColumnBytesPrologue = {0xB4000480, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
        .avatarVtables = {0x84c48b8, 0x82cf048, 0x8330db0},
    },
    {
        // 4.2.1.97。布局与 270690 相同，每个地址都按 270689 的切片单独核对过，
        // 没有照搬偏移。未找到的入口（转发上限、朋友圈评论、通讯录搜索）保持置灰。
        .shortVersion = "4.2.1",
        .buildVersion = "270689",
        .displayVersion = "4.2.1.97",
        .dylibSHA256 = "f30d573d2d13353227e11b88e741cd575c035568ca6049dd0f5308c36185e741",
        // X1a0He 插件改过的副本：只多了加载命令和签名，arm64 代码段与原版相同。
        .alternateDylibSHA256 = "c14986312212990fbcfc68975258099605b59463f307d6df4e0f22b13cd0bc1e",
        // CBZ W0,+0xCC 改成 B +0xCC，落点 0x4229bdc。
        .patchAddress = 0x4229b10,
        .expectedBytes = {0x60, 0x06, 0x00, 0x34},
        .replacementBytes = {0x33, 0x00, 0x00, 0x14},
        .revokeParserAddress = 0x4229958,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        // 0x4229ee8 写 +0x1C8，0x422a068/0x422a074 把 +0x1D0 复制到 +0x218/+0x230。
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        .messageFinalizerAddress = 0x41d61bc,
        .messageFinalizerContinuation = 0x41d61cc,
        .messageFinalizerPrologue = {0x39490008, 0x2A280028, 0x36000368, 0xA9BE4FF4},
        .messageServerIDOffset = 0xE0,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x118,
        .messagePushOffset = 0x148,
        .messageCreateTimeSecOffset = 0xFC,
        .messageCreateTimeMsOffset = 0xE8,
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        .voiceMenuGateAddress = 0x4241a50,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        .repeatMenuBuilderAddress = 0xc5e324,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        // 三张头像虚表的类名已按 metaObject 核对，见 CQAvatarRound。
        .avatarShapeAddress = 0x1d50580,
        .avatarShapePrologue = {0xD104C3FF, 0x6D0C2BEB, 0x6D0D23E9, 0xA90E67FA},
        .avatarModeOffset = 0x1E4,
        .avatarRadiusXOffset = 0x1E8,
        .avatarRadiusYOffset = 0x1EC,
        // mmui::ChatMasterView 的 2 号信号 OnSelectedSession(username)。
        .sessionSelectAddress = 0x11c470,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        .messageFilterAddress = 0x29dacf8,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        .messagePrepareAddress = 0x41d4f5c,
        .messagePreparePrologue = {0xD10683FF, 0xA9146FFC, 0xA91567FA, 0xA9165FF8},
        // libc++ string::operator=(const string&) 的懒绑定桩。
        .messageStringAssignAddress = 0x67e09fc,
        .multiSelectControllerAddress = 0x76b81c,
        .multiSelectControllerWindow = {0x52800C88, 0xB9003A68, 0xF9400A60, 0x94010F7A},
        .multiSelectTipAddress = 0x76b284,
        .multiSelectTipWindow = {0x52800C88, 0xB9021008, 0x52800021, 0x945B732E},
        .multiSelectForwardGateAddress = 0x3ed1a10,
        .multiSelectForwardGateWindow = {
            0xA9402269, 0xCB090108, 0xF119051F, 0x54000063,
            0x52800048, 0x14000006, 0xAA1303E0, 0x52A80001},
        .multiSelectTooltipAddress = 0x76b3e8,
        .multiSelectTooltipWindow = {0xB9421268, 0xF90003E8, 0x910043E8, 0x97E394E3},
        .multiSelectCountGateAddress = 0x76da2c,
        .multiSelectCountGateWindow = {0xB9403A68, 0x6B08001F, 0x5400070A, 0xF9401260},
        .multiSelectRangeGateAddress = 0x76dbe8,
        .multiSelectRangeGateWindow = {0xB9403A68, 0x0B140014, 0x6B08029F, 0x54000F4D},
        .multiSelectOverflowGateAddress = 0x76dddc,
        .multiSelectOverflowGateWindow = {0xB9403A68, 0x6B08029F, 0x1A9FD7E0, 0xF9405FF3},
        .multiSelectReachGateAddress = 0x86a308,
        .multiSelectReachGateWindow = {
            0xAA0003F3, 0xF9400008, 0xF9406508, 0xD63F0100, 0x7101901F, 0x5400040B},
        .autoMergeVisibilityAddress = 0x757504,
        .autoMergeVisibilityWindow = {0x71000ABF, 0x1A9FD7E1, 0xF9411E60, 0x394CD014},
        .autoMergeDefaultCheckedAddress = 0x75763c,
        .autoMergeDefaultCheckedWindow = {0x52800008, 0x12000101, 0xAA1303E0, 0xA9437BFD},
        .autoMergeSendGateAddress = 0x7d5adc,
        .autoMergeSendGateWindow = {0x71000A9F, 0x1A80D3E8, 0x36001088, 0x94D4D5C8},
        .voiceAutoTextSetStateAddress = 0x6997c0,
        .voiceAutoTextSetStateWindow = {
            0xD10143FF, 0xA90257F6, 0xA9034FF4, 0xA9047BFD, 0x910103FD,
            0xAA0303F4, 0xAA0203F5, 0xAA0103F6, 0xAA0003F3, 0xD2800001,
            0x95801702},
        .voiceAutoTextOnClickAddress = 0x69ff30,
        .voiceAutoTextOnClickWindow = {
            0xD10483FF, 0xA90F57F6, 0xA9104FF4, 0xA9117BFD, 0x910443FD,
            0xAA0003F3, 0xB003F828, 0xF9417908},
        .messageFoldGateAddress = 0x4e1de4,
        .messageFoldGateWindow = {
            0x7100217F, 0xDA9FA3F5, 0x5400060B, 0x5280000B, 0xD2800015, 0xD280000C},
        .favoriteVoice = &kFavoriteVoice270689,
        .interface = &kInterface270689,
    },
    {
        .shortVersion = "4.2.1",
        .buildVersion = "270690",
        .displayVersion = "4.2.1.98",
        .dylibSHA256 = "fecebaaae486983710a2cad82be4c2dd8505f2f29c992c12b75805ef036b4f44",
        // 解析器 0x424e558 仍是 revokemsg 分支。0x424e710 的 CBZ W0,+0xCC
        // 跳过后面会改写正文的块，改成 B +0xCC；成功后落到 0x424e7dc。
        .patchAddress = 0x424e710,
        .expectedBytes = {0x60, 0x06, 0x00, 0x34},
        .replacementBytes = {0x33, 0x00, 0x00, 0x14},
        .revokeParserAddress = 0x424e558,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        // 0x424eae8 写新消息 id 到 +0x1C8；0x424ec68/0x424ec74 仍把
        // +0x1D0 的灰字复制到 +0x218、+0x230。
        // 终结器 0x41fadbc：ldrb w8,[x0,#0x240] / orn / tbz #0 → 0x41fae30 /
        // stp x20,x19,[sp,#-0x20]!。与 270604 序言一致。
        .messageFinalizerAddress = 0x41fadbc,
        .messageFinalizerContinuation = 0x41fadcc,
        .messageFinalizerPrologue = {0x39490008, 0x2A280028, 0x36000368, 0xA9BE4FF4},
        // 解析器 0x41f9b5c：源 +0x50 → +0xE0，源 +0x20 → +0x118，
        // 源 +0x48 → +0xFC 秒，秒×1000 → +0xE8。wrap 布局与 270604 相同。
        .messageServerIDOffset = 0xE0,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x118,
        .messagePushOffset = 0x148,
        .messageCreateTimeSecOffset = 0xFC,
        .messageCreateTimeMsOffset = 0xE8,
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        .voiceMenuGateAddress = 0x4266650,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        .repeatMenuBuilderAddress = 0xc6aba4,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        // 绘制函数 0x1d60c40。形状模式在 +0x1e4，半径在 +0x1e8/+0x1ec；
        // 三张头像虚表在 CQAvatarRound 的 270690 表中，+0x1f0 均指向这里。
        .avatarShapeAddress = 0x1d60c40,
        .avatarShapePrologue = {0xD104C3FF, 0x6D0C2BEB, 0x6D0D23E9, 0xA90E67FA},
        .avatarModeOffset = 0x1E4,
        .avatarRadiusXOffset = 0x1E8,
        .avatarRadiusYOffset = 0x1EC,
        // ChatMasterView::OnSelectedSession 的发射桩。唯一调用点 0x9562d0。
        .sessionSelectAddress = 0x11fff0,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        .messageFilterAddress = 0x29ff9f8,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        .messagePrepareAddress = 0x41f9b5c,
        .messagePreparePrologue = {0xD10683FF, 0xA9146FFC, 0xA91567FA, 0xA9165FF8},
        // 0x6805748 是 libc++ string::operator=(const string&) 的懒绑定桩。
        .messageStringAssignAddress = 0x6805748,
        .commentMenuBuilderAddress = 0x19cf880,
        .commentMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .multiSelectControllerAddress = 0x76ec9c,
        .multiSelectControllerWindow = {0x52800C88, 0xB9003A68, 0xF9400A60, 0x94010F7A},
        .multiSelectTipAddress = 0x76e704,
        .multiSelectTipWindow = {0x52800C88, 0xB9021008, 0x52800021, 0x945BA81E},
        .multiSelectForwardGateAddress = 0x3ef6790,
        .multiSelectForwardGateWindow = {
            0xA9402269, 0xCB090108, 0xF119051F, 0x54000063,
            0x52800048, 0x14000006, 0xAA1303E0, 0x52A80001},
        .multiSelectTooltipAddress = 0x76e868,
        .multiSelectTooltipWindow = {0xB9421268, 0xF90003E8, 0x910043E8, 0x97E388E3},
        .multiSelectCountGateAddress = 0x770eac,
        .multiSelectCountGateWindow = {0xB9403A68, 0x6B08001F, 0x5400070A, 0xF9401260},
        .multiSelectRangeGateAddress = 0x771068,
        .multiSelectRangeGateWindow = {0xB9403A68, 0x0B140014, 0x6B08029F, 0x54000F4D},
        .multiSelectOverflowGateAddress = 0x77125c,
        .multiSelectOverflowGateWindow = {0xB9403A68, 0x6B08029F, 0x1A9FD7E0, 0xF9405FF3},
        .multiSelectReachGateAddress = 0x86d848,
        .multiSelectReachGateWindow = {
            0xAA0003F3, 0xF9400008, 0xF9406508, 0xD63F0100, 0x7101901F, 0x5400040B},
        // 转发弹窗主入口 0x16b6db0 与子选择页 0x16813c4：mov w9,#9 后紧跟 csinc w9,w9,wzr,eq，
        // 改成 mov w9,#0 后多选转发写 0（cbz 跳过上限，不设上限），单选模式仍写 1。两处窗口均唯一。
        .forwardLimitPrimaryAddress = 0x16b6db0,
        .forwardLimitPrimaryWindow = {0x52800129, 0x1A9F0529, 0xB901F3E9, 0x390AA3E8},
        .forwardLimitSecondaryAddress = 0x16813c4,
        .forwardLimitSecondaryWindow = {0x52800129, 0x1A9F0529, 0xB90223E9, 0x390B63F8},
        // 多图合并。显示 0x75a984：cmp w21,#2 改成 cmp #1，2 张即显示勾选框。
        // 默认勾选 0x75aabc：mov w8,#0 改成 mov #1，未手动取消的会话默认勾选。
        // 发送校验 0x7d8f5c：cmp w20,#2 改成 cmp #1，>= 2 且已勾选才合并发送。
        // 三处 16 字节窗口在 arm64 切片里各只出现一次。
        .autoMergeVisibilityAddress = 0x75a984,
        .autoMergeVisibilityWindow = {0x71000ABF, 0x1A9FD7E1, 0xF9411E60, 0x394CD014},
        .autoMergeDefaultCheckedAddress = 0x75aabc,
        .autoMergeDefaultCheckedWindow = {0x52800008, 0x12000101, 0xAA1303E0, 0xA9437BFD},
        .autoMergeSendGateAddress = 0x7d8f5c,
        .autoMergeSendGateWindow = {0x71000A9F, 0x1A80D3E8, 0x36001088, 0x94D5593F},
        // ChatVoiceItemViewModel 构造，嵌入的 MessageData 仍在 +0x130。
        .voiceAutoTextSetStateAddress = 0x69cc40,
        .voiceAutoTextSetStateWindow = {
            0xD10143FF, 0xA90257F6, 0xA9034FF4, 0xA9047BFD, 0x910103FD,
            0xAA0303F4, 0xAA0203F5, 0xAA0103F6, 0xAA0003F3, 0xD2800001,
            0x95809D2D},
        // 官方「转文字」入口 0x6a33b0(视图模型, 1)。
        .voiceAutoTextOnClickAddress = 0x6a33b0,
        .voiceAutoTextOnClickWindow = {
            0xD10483FF, 0xA90F57F6, 0xA9104FF4, 0xA9117BFD, 0x910443FD,
            0xAA0003F3, 0xB003F988, 0xF9417908},
        // 8 个字才折叠，与 270604 同样是 csetm + b.lt。
        .messageFoldGateAddress = 0x4e5264,
        .messageFoldGateWindow = {
            0x7100217F, 0xDA9FA3F5, 0x5400060B, 0x5280000B, 0xD2800015, 0xD280000C},
        // 消息复制 0x42630b0 写入的 MessageData 虚表。
        .messageDataVtableAddress = 0x897ffc8,
        // 本地联系人/群聊 FTS 搜索 0x25c9d40 与 FTSContactItem 构造 0x417aba0，
        // 以及直接复用 [engine + 0x08] 同步查询 contact_fts.db 的 WCDB/SQLite3 入口。
        .contactFtsSearchAddress = 0x25c9d40,
        .contactFtsSearchPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .contactFtsItemCtorAddress = 0x417aba0,
        .contactFtsItemCtorPrologue = {0xA9BD57F6, 0xA9014FF4, 0xA9027BFD, 0x910083FD},
        .wcdbGetHandleAddress = 0x4c31acc,
        .wcdbGetHandlePrologue = {0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD},
        .wcdbGetInnerHandleAddress = 0x4c345ec,
        .wcdbGetInnerHandlePrologue = {0xD10203FF, 0xA9064FF4, 0xA9077BFD, 0x9101C3FD},
        .wcdbHandleDtorAddress = 0x4c344dc,
        .wcdbHandleDtorPrologue = {0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD},
        .sqlitePrepareV2Address = 0x4fd0264,
        .sqlitePrepareV2Prologue = {0xAA0403E6, 0xAA0303E5, 0x52801003, 0xD2800004},
        .sqliteStepAddress = 0x4ffcd18,
        .sqliteStepPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .sqliteFinalizeAddress = 0x4ffc540,
        .sqliteFinalizePrologue = {0xA9BE4FF4, 0xA9017BFD, 0x910043FD, 0xB40002C0},
        .sqliteColumnInt64Address = 0x4ffd5cc,
        .sqliteColumnInt64Prologue = {0xB4000460, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
        .sqliteColumnTextAddress = 0x4ffd664,
        .sqliteColumnTextPrologue = {0xB4000480, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
        .sqliteColumnBytesAddress = 0x4ffd3e4,
        .sqliteColumnBytesPrologue = {0xB4000480, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
    },
    {
        .shortVersion = "4.2.1",
        .buildVersion = "270691",
        .displayVersion = "4.2.1.99",
        .dylibSHA256 = "b999a22672acb4dd8125a19c6e77671474d50acfb261a13a4fe27df38c551988",
        // 解析器 0x4253bd8 仍是 revokemsg 分支。0x4253d90 的 CBZ W0,+0xCC
        // 跳过后面会改写正文的块，改成 B +0xCC。相对 270690 整体 +0x5680。
        .patchAddress = 0x4253d90,
        .expectedBytes = {0x60, 0x06, 0x00, 0x34},
        .replacementBytes = {0x33, 0x00, 0x00, 0x14},
        .revokeParserAddress = 0x4253bd8,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        // 灰字仍从 +0x1D0 复制到 +0x218、+0x230。字段偏移与 270690 相同。
        .messageFinalizerAddress = 0x420043c,
        .messageFinalizerContinuation = 0x420044c,
        .messageFinalizerPrologue = {0x39490008, 0x2A280028, 0x36000368, 0xA9BE4FF4},
        .messageServerIDOffset = 0xE0,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x118,
        .messagePushOffset = 0x148,
        .messageCreateTimeSecOffset = 0xFC,
        .messageCreateTimeMsOffset = 0xE8,
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        .voiceMenuGateAddress = 0x426bcd0,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        .repeatMenuBuilderAddress = 0xc6ace4,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        // 绘制函数 0x1d64e00。形状模式在 +0x1e4，半径在 +0x1e8/+0x1ec。
        // 三张头像虚表在 CQAvatarRound 的 270691 表中，+0x1f0 均指向这里。
        .avatarShapeAddress = 0x1d64e00,
        .avatarShapePrologue = {0xD104C3FF, 0x6D0C2BEB, 0x6D0D23E9, 0xA90E67FA},
        .avatarModeOffset = 0x1E4,
        .avatarRadiusXOffset = 0x1E8,
        .avatarRadiusYOffset = 0x1EC,
        // ChatMasterView::OnSelectedSession 的发射桩。地址与 270690 相同，
        // 唯一调用点 0x956420。第 4 条已换成新的 ADRP，不放进这 3 条。
        .sessionSelectAddress = 0x11fff0,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        .messageFilterAddress = 0x2a04678,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        .messagePrepareAddress = 0x41ff1dc,
        .messagePreparePrologue = {0xD10683FF, 0xA9146FFC, 0xA91567FA, 0xA9165FF8},
        // 0x680b748 是 libc++ string::operator=(const string&) 的懒绑定桩。
        .messageStringAssignAddress = 0x680b748,
        .commentMenuBuilderAddress = 0x19d3a40,
        .commentMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .multiSelectControllerAddress = 0x76eddc,
        .multiSelectControllerWindow = {0x52800C88, 0xB9003A68, 0xF9400A60, 0x94010F7A},
        .multiSelectTipAddress = 0x76e844,
        .multiSelectTipWindow = {0x52800C88, 0xB9021008, 0x52800021, 0x945BB83E},
        .multiSelectForwardGateAddress = 0x3efbe10,
        .multiSelectForwardGateWindow = {
            0xA9402269, 0xCB090108, 0xF119051F, 0x54000063,
            0x52800048, 0x14000006, 0xAA1303E0, 0x52A80001},
        .multiSelectTooltipAddress = 0x76e9a8,
        .multiSelectTooltipWindow = {0xB9421268, 0xF90003E8, 0x910043E8, 0x97E38893},
        .multiSelectCountGateAddress = 0x770fec,
        .multiSelectCountGateWindow = {0xB9403A68, 0x6B08001F, 0x5400070A, 0xF9401260},
        .multiSelectRangeGateAddress = 0x7711a8,
        .multiSelectRangeGateWindow = {0xB9403A68, 0x0B140014, 0x6B08029F, 0x54000F4D},
        .multiSelectOverflowGateAddress = 0x77139c,
        .multiSelectOverflowGateWindow = {0xB9403A68, 0x6B08029F, 0x1A9FD7E0, 0xF9405FF3},
        .multiSelectReachGateAddress = 0x86d988,
        .multiSelectReachGateWindow = {
            0xAA0003F3, 0xF9400008, 0xF9406508, 0xD63F0100, 0x7101901F, 0x5400040B},
        // 转发弹窗主入口与子选择页：mov w9,#9 后仍紧跟 csinc w9,w9,wzr,eq。
        // 改成 mov w9,#0 后多选写 0，单选仍写 1。相对 270690 为 +0x42c0。
        .forwardLimitPrimaryAddress = 0x16bb070,
        .forwardLimitPrimaryWindow = {0x52800129, 0x1A9F0529, 0xB901F3E9, 0x390AA3E8},
        .forwardLimitSecondaryAddress = 0x1685684,
        .forwardLimitSecondaryWindow = {0x52800129, 0x1A9F0529, 0xB90223E9, 0x390B63F8},
        .autoMergeVisibilityAddress = 0x75aac4,
        .autoMergeVisibilityWindow = {0x71000ABF, 0x1A9FD7E1, 0xF9411E60, 0x394CD014},
        .autoMergeDefaultCheckedAddress = 0x75abfc,
        .autoMergeDefaultCheckedWindow = {0x52800008, 0x12000101, 0xAA1303E0, 0xA9437BFD},
        .autoMergeSendGateAddress = 0x7d909c,
        .autoMergeSendGateWindow = {0x71000A9F, 0x1A80D3E8, 0x36001088, 0x94D56E8F},
        .voiceAutoTextSetStateAddress = 0x69cd80,
        .voiceAutoTextSetStateWindow = {
            0xD10143FF, 0xA90257F6, 0xA9034FF4, 0xA9047BFD, 0x910103FD,
            0xAA0303F4, 0xAA0203F5, 0xAA0103F6, 0xAA0003F3, 0xD2800001,
            0x9580B4DD},
        .voiceAutoTextOnClickAddress = 0x6a34f0,
        .voiceAutoTextOnClickWindow = {
            0xD10483FF, 0xA90F57F6, 0xA9104FF4, 0xA9117BFD, 0x910443FD,
            0xAA0003F3, 0xB003F9E8, 0xF9417908},
        .messageFoldGateAddress = 0x4e53a4,
        .messageFoldGateWindow = {
            0x7100217F, 0xDA9FA3F5, 0x5400060B, 0x5280000B, 0xD2800015, 0xD280000C},
        // 消息复制 0x4268730 写入的 MessageData 虚表。
        .messageDataVtableAddress = 0x898c408,
        .contactFtsSearchAddress = 0x25ce9c0,
        .contactFtsSearchPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .contactFtsItemCtorAddress = 0x4180220,
        .contactFtsItemCtorPrologue = {0xA9BD57F6, 0xA9014FF4, 0xA9027BFD, 0x910083FD},
        .wcdbGetHandleAddress = 0x4c37b0c,
        .wcdbGetHandlePrologue = {0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD},
        .wcdbGetInnerHandleAddress = 0x4c3a62c,
        .wcdbGetInnerHandlePrologue = {0xD10203FF, 0xA9064FF4, 0xA9077BFD, 0x9101C3FD},
        .wcdbHandleDtorAddress = 0x4c3a51c,
        .wcdbHandleDtorPrologue = {0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD},
        .sqlitePrepareV2Address = 0x4fd62a4,
        .sqlitePrepareV2Prologue = {0xAA0403E6, 0xAA0303E5, 0x52801003, 0xD2800004},
        .sqliteStepAddress = 0x5002d58,
        .sqliteStepPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .sqliteFinalizeAddress = 0x5002580,
        .sqliteFinalizePrologue = {0xA9BE4FF4, 0xA9017BFD, 0x910043FD, 0xB40002C0},
        .sqliteColumnInt64Address = 0x500360c,
        .sqliteColumnInt64Prologue = {0xB4000460, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
        .sqliteColumnTextAddress = 0x50036a4,
        .sqliteColumnTextPrologue = {0xB4000480, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
        .sqliteColumnBytesAddress = 0x5003424,
        .sqliteColumnBytesPrologue = {0xB4000480, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
    },
    {
        .shortVersion = "4.2.1",
        .buildVersion = "270692",
        .displayVersion = "4.2.1.100",
        .dylibSHA256 = kHash270692,
        // 解析器 0x4253f58 仍是 revokemsg 分支。0x4254110 的 CBZ W0,+0xCC
        // 跳过后面会改写正文的块，改成 B +0xCC。相对 270691 整体 +0x380。
        .patchAddress = 0x4254110,
        .expectedBytes = {0x60, 0x06, 0x00, 0x34},
        .replacementBytes = {0x33, 0x00, 0x00, 0x14},
        .revokeParserAddress = 0x4253f58,
        .revokePrologue = {0xA9BC5FF8, 0xA90157F6, 0xA9024FF4, 0xA9037BFD},
        .revokeNewMsgIdOffset = 0x1C8,
        .revokeReplaceMsgOffset = 0x1D0,
        // 灰字仍从 +0x1D0 复制到 +0x218、+0x230。字段偏移与 270690/270691 相同。
        .messageFinalizerAddress = 0x42007bc,
        .messageFinalizerContinuation = 0x42007cc,
        .messageFinalizerPrologue = {0x39490008, 0x2A280028, 0x36000368, 0xA9BE4FF4},
        .messageServerIDOffset = 0xE0,
        .messageTypeOffset = 0x0C,
        .messageContentOffset = 0x118,
        .messagePushOffset = 0x148,
        .messageCreateTimeSecOffset = 0xFC,
        .messageCreateTimeMsOffset = 0xE8,
        .revokeDisplayCopyOffsetA = 0x218,
        .revokeDisplayCopyOffsetB = 0x230,
        .voiceMenuGateAddress = 0x426c050,
        .voiceMenuGatePrologue = {0xD10103FF, 0xA9024FF4, 0xA9037BFD, 0x9100C3FD},
        .repeatMenuBuilderAddress = 0xc6ace4,
        .repeatMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        // 绘制函数 0x1d65180。形状模式在 +0x1e4，半径在 +0x1e8/+0x1ec。
        // 三张头像虚表在 CQAvatarRound 的 270692 表中，+0x1f0 均指向这里。
        .avatarShapeAddress = 0x1d65180,
        .avatarShapePrologue = {0xD104C3FF, 0x6D0C2BEB, 0x6D0D23E9, 0xA90E67FA},
        .avatarModeOffset = 0x1E4,
        .avatarRadiusXOffset = 0x1E8,
        .avatarRadiusYOffset = 0x1EC,
        // ChatMasterView::OnSelectedSession 的发射桩。第 4 条是新的 ADRP，不放进这 3 条。
        .sessionSelectAddress = 0x11fff0,
        .sessionSelectPrologue = {0xD100C3FF, 0xA9027BFD, 0x910083FD},
        .messageFilterAddress = 0x2a049f8,
        .messageFilterPrologue = {0xD10783FF, 0xA91A6FFC, 0xA91B57F6, 0xA91C4FF4},
        .messagePrepareAddress = 0x41ff55c,
        .messagePreparePrologue = {0xD10683FF, 0xA9146FFC, 0xA91567FA, 0xA9165FF8},
        // 0x680ae40 是 libc++ string::operator=(const string&) 的懒绑定桩。
        .messageStringAssignAddress = 0x680ae40,
        .commentMenuBuilderAddress = 0x19d3dc0,
        .commentMenuBuilderPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .multiSelectControllerAddress = 0x76eddc,
        .multiSelectControllerWindow = {0x52800C88, 0xB9003A68, 0xF9400A60, 0x94010F7A},
        .multiSelectTipAddress = 0x76e844,
        .multiSelectTipWindow = {0x52800C88, 0xB9021008, 0x52800021, 0x945BB91E},
        .multiSelectForwardGateAddress = 0x3efc190,
        .multiSelectForwardGateWindow = {
            0xA9402269, 0xCB090108, 0xF119051F, 0x54000063,
            0x52800048, 0x14000006, 0xAA1303E0, 0x52A80001},
        .multiSelectTooltipAddress = 0x76e9a8,
        .multiSelectTooltipWindow = {0xB9421268, 0xF90003E8, 0x910043E8, 0x97E38893},
        .multiSelectCountGateAddress = 0x770fec,
        .multiSelectCountGateWindow = {0xB9403A68, 0x6B08001F, 0x5400070A, 0xF9401260},
        .multiSelectRangeGateAddress = 0x7711a8,
        .multiSelectRangeGateWindow = {0xB9403A68, 0x0B140014, 0x6B08029F, 0x54000F4D},
        .multiSelectOverflowGateAddress = 0x77139c,
        .multiSelectOverflowGateWindow = {0xB9403A68, 0x6B08029F, 0x1A9FD7E0, 0xF9405FF3},
        .multiSelectReachGateAddress = 0x86d988,
        .multiSelectReachGateWindow = {
            0xAA0003F3, 0xF9400008, 0xF9406508, 0xD63F0100, 0x7101901F, 0x5400040B},
        // 转发弹窗主入口与子选择页：mov w9,#9 后仍紧跟 csinc w9,w9,wzr,eq。
        // 改成 mov w9,#0 后多选写 0，单选仍写 1。
        .forwardLimitPrimaryAddress = 0x16bb3f0,
        .forwardLimitPrimaryWindow = {0x52800129, 0x1A9F0529, 0xB901F3E9, 0x390AA3E8},
        .forwardLimitSecondaryAddress = 0x1685a04,
        .forwardLimitSecondaryWindow = {0x52800129, 0x1A9F0529, 0xB90223E9, 0x390B63F8},
        .autoMergeVisibilityAddress = 0x75aac4,
        .autoMergeVisibilityWindow = {0x71000ABF, 0x1A9FD7E1, 0xF9411E60, 0x394CD014},
        .autoMergeDefaultCheckedAddress = 0x75abfc,
        .autoMergeDefaultCheckedWindow = {0x52800008, 0x12000101, 0xAA1303E0, 0xA9437BFD},
        .autoMergeSendGateAddress = 0x7d909c,
        .autoMergeSendGateWindow = {0x71000A9F, 0x1A80D3E8, 0x36001088, 0x94D56F6F},
        .voiceAutoTextSetStateAddress = 0x69cd80,
        .voiceAutoTextSetStateWindow = {
            0xD10143FF, 0xA90257F6, 0xA9034FF4, 0xA9047BFD, 0x910103FD,
            0xAA0303F4, 0xAA0203F5, 0xAA0103F6, 0xAA0003F3, 0xD2800001,
            0x9580B2B1},
        .voiceAutoTextOnClickAddress = 0x6a34f0,
        .voiceAutoTextOnClickWindow = {
            0xD10483FF, 0xA90F57F6, 0xA9104FF4, 0xA9117BFD, 0x910443FD,
            0xAA0003F3, 0xB003F9C8, 0xF9417908},
        .messageFoldGateAddress = 0x4e53a4,
        .messageFoldGateWindow = {
            0x7100217F, 0xDA9FA3F5, 0x5400060B, 0x5280000B, 0xD2800015, 0xD280000C},
        // 消息复制 0x4268ab0 写入的 MessageData 虚表（数据区 -0x4000）。
        .messageDataVtableAddress = 0x8988408,
        .contactFtsSearchAddress = 0x25ced40,
        .contactFtsSearchPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .contactFtsItemCtorAddress = 0x41805a0,
        .contactFtsItemCtorPrologue = {0xA9BD57F6, 0xA9014FF4, 0xA9027BFD, 0x910083FD},
        .wcdbGetHandleAddress = 0x4c37e8c,
        .wcdbGetHandlePrologue = {0xD101C3FF, 0xA9054FF4, 0xA9067BFD, 0x910183FD},
        .wcdbGetInnerHandleAddress = 0x4c3a9ac,
        .wcdbGetInnerHandlePrologue = {0xD10203FF, 0xA9064FF4, 0xA9077BFD, 0x9101C3FD},
        .wcdbHandleDtorAddress = 0x4c3a89c,
        .wcdbHandleDtorPrologue = {0xD100C3FF, 0xA9014FF4, 0xA9027BFD, 0x910083FD},
        .sqlitePrepareV2Address = 0x4fd6624,
        .sqlitePrepareV2Prologue = {0xAA0403E6, 0xAA0303E5, 0x52801003, 0xD2800004},
        .sqliteStepAddress = 0x50030d8,
        .sqliteStepPrologue = {0xA9BA6FFC, 0xA90167FA, 0xA9025FF8, 0xA90357F6},
        .sqliteFinalizeAddress = 0x5002900,
        .sqliteFinalizePrologue = {0xA9BE4FF4, 0xA9017BFD, 0x910043FD, 0xB40002C0},
        .sqliteColumnInt64Address = 0x500398c,
        .sqliteColumnInt64Prologue = {0xB4000460, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
        .sqliteColumnTextAddress = 0x5003a24,
        .sqliteColumnTextPrologue = {0xB4000480, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
        .sqliteColumnBytesAddress = 0x50037a4,
        .sqliteColumnBytesPrologue = {0xB4000480, 0xA9BE4FF4, 0xA9017BFD, 0x910043FD},
        .favoriteVoice = &kFavoriteVoice270692,
        .interface = &kInterface270692,
    },
};

NSString *CQErrorString(NSString *message) {
    return message ?: @"未知错误";
}

NSError *CQError(NSString *message) {
    return [NSError errorWithDomain:@"Chunqing.Patch"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: CQErrorString(message)}];
}

const CQPatchProfile *CQFindProfile(NSString *shortVersion, NSString *buildVersion) {
    for (const CQPatchProfile &profile : kProfiles) {
        if (![shortVersion isEqualToString:@(profile.shortVersion)] ||
            ![buildVersion isEqualToString:@(profile.buildVersion)]) {
            continue;
        }
        return &profile;
    }
    return nullptr;
}

BOOL CQFindSlice(const uint8_t *fileBytes,
                    size_t fileSize,
                    size_t *sliceOffset,
                    size_t *sliceSize,
                    NSError **error) {
    if (!fileBytes || fileSize < sizeof(uint32_t) || !sliceOffset || !sliceSize) {
        if (error) *error = CQError(@"wechat.dylib 为空或长度不足");
        return NO;
    }
    uint32_t magicBE = 0;
    memcpy(&magicBE, fileBytes, sizeof(magicBE));
    magicBE = ntohl(magicBE);

    if (magicBE == FAT_MAGIC) {
        if (fileSize < 8) {
            if (error) *error = CQError(@"FAT 头不完整");
            return NO;
        }
        uint32_t countBE = 0;
        memcpy(&countBE, fileBytes + 4, sizeof(countBE));
        uint32_t count = ntohl(countBE);
        if (count == 0 || count > 64) {
            if (error) *error = CQError(@"FAT 架构数量非法");
            return NO;
        }
        size_t cursor = 8;
        for (uint32_t i = 0; i < count; ++i) {
            if (cursor > fileSize || fileSize - cursor < sizeof(fat_arch)) {
                if (error) *error = CQError(@"FAT 架构表不完整");
                return NO;
            }
            fat_arch arch{};
            memcpy(&arch, fileBytes + cursor, sizeof(arch));
            cursor += sizeof(arch);
            uint32_t cpuType = ntohl(arch.cputype);
            uint32_t offset = ntohl(arch.offset);
            uint32_t size = ntohl(arch.size);
            if (cpuType != kArm64CpuType) continue;
            if (offset > fileSize || size > fileSize - offset || size < sizeof(mach_header_64)) {
                if (error) *error = CQError(@"FAT 切片越界");
                return NO;
            }
            mach_header_64 header{};
            memcpy(&header, fileBytes + offset, sizeof(header));
            if (header.magic != MH_MAGIC_64 || static_cast<uint32_t>(header.cputype) != kArm64CpuType) {
                if (error) *error = CQError(@"FAT 架构表与 Mach-O 切片不一致");
                return NO;
            }
            *sliceOffset = offset;
            *sliceSize = size;
            return YES;
        }
        if (error) *error = CQError(@"微信不包含 arm64 架构");
        return NO;
    }

    if (fileSize < sizeof(mach_header_64)) {
        if (error) *error = CQError(@"Mach-O 头不完整");
        return NO;
    }
    mach_header_64 header{};
    memcpy(&header, fileBytes, sizeof(header));
    if (header.magic != MH_MAGIC_64 || static_cast<uint32_t>(header.cputype) != kArm64CpuType) {
        if (error) *error = CQError(@"wechat.dylib 不是 arm64 Mach-O");
        return NO;
    }
    *sliceOffset = 0;
    *sliceSize = fileSize;
    return YES;
}

BOOL CQFileOffsetForVA(const uint8_t *slice,
                        size_t sliceSize,
                        uint64_t targetVA,
                        uint64_t *fileOffset,
                        NSError **error) {
    if (!slice || sliceSize < sizeof(mach_header_64) || !fileOffset) {
        if (error) *error = CQError(@"Mach-O 头不完整");
        return NO;
    }
    mach_header_64 header{};
    memcpy(&header, slice, sizeof(header));
    if (header.magic != MH_MAGIC_64 || static_cast<uint32_t>(header.cputype) != kArm64CpuType) {
        if (error) *error = CQError(@"不支持的 Mach-O 架构");
        return NO;
    }

    size_t commandOffset = sizeof(mach_header_64);
    for (uint32_t i = 0; i < header.ncmds; ++i) {
        if (commandOffset > sliceSize || sliceSize - commandOffset < sizeof(load_command)) {
            if (error) *error = CQError(@"Mach-O load command 越界");
            return NO;
        }
        load_command command{};
        memcpy(&command, slice + commandOffset, sizeof(command));
        if (command.cmdsize < sizeof(load_command) ||
            commandOffset > sliceSize || command.cmdsize > sliceSize - commandOffset) {
            if (error) *error = CQError(@"Mach-O load command 长度非法");
            return NO;
        }
        if (command.cmd == LC_SEGMENT_64) {
            if (command.cmdsize < sizeof(segment_command_64)) {
                if (error) *error = CQError(@"LC_SEGMENT_64 长度非法");
                return NO;
            }
            segment_command_64 segment{};
            memcpy(&segment, slice + commandOffset, sizeof(segment));
            if (targetVA >= segment.vmaddr && targetVA - segment.vmaddr < segment.vmsize) {
                uint64_t delta = targetVA - segment.vmaddr;
                if (delta >= segment.filesize) {
                    if (error) *error = CQError(@"补丁地址位于未映射文件区间");
                    return NO;
                }
                uint64_t offset = segment.fileoff + delta;
                if (offset > sliceSize || sliceSize - offset < 4) {
                    if (error) *error = CQError(@"补丁地址映射越界");
                    return NO;
                }
                *fileOffset = offset;
                return YES;
            }
        }
        commandOffset += command.cmdsize;
    }

    if (error) *error = CQError(@"未找到补丁地址所属的 Mach-O segment");
    return NO;
}

BOOL CQVerifyDWordsAtVA(const uint8_t *slice,
                         size_t sliceSize,
                         uint64_t targetVA,
                         const uint32_t *expected,
                         size_t count,
                         NSString *label,
                         NSError **error) {
    if (!expected || count == 0) return YES;
    uint64_t offset = 0;
    if (!CQFileOffsetForVA(slice, sliceSize, targetVA, &offset, error)) return NO;
    if (offset > sliceSize || count > (sliceSize - offset) / sizeof(uint32_t)) {
        if (error) *error = CQError([NSString stringWithFormat:@"%@ 序言越界", label ?: @"入口"]);
        return NO;
    }
    for (size_t index = 0; index < count; ++index) {
        uint32_t actual = 0;
        memcpy(&actual, slice + offset + index * sizeof(uint32_t), sizeof(actual));
        if (actual != expected[index]) {
            if (error) {
                *error = CQError([NSString stringWithFormat:
                    @"%@ 序言不匹配（0x%llX: 0x%08X != 0x%08X）",
                    label ?: @"入口",
                    (unsigned long long)(targetVA + index * 4),
                    actual,
                    expected[index]]);
            }
            return NO;
        }
    }
    return YES;
}

NSString *CQDataSHA256(NSData *data) {
    if (!data) return nil;
    CC_SHA256_CTX context;
    CC_SHA256_Init(&context);
    const uint8_t *bytes = static_cast<const uint8_t *>(data.bytes);
    size_t remaining = data.length;
    while (remaining > 0) {
        CC_LONG chunk = static_cast<CC_LONG>(std::min<size_t>(remaining, 1024 * 1024));
        CC_SHA256_Update(&context, bytes, chunk);
        bytes += chunk;
        remaining -= chunk;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH] = {};
    CC_SHA256_Final(digest, &context);
    char hex[CC_SHA256_DIGEST_LENGTH * 2 + 1] = {};
    for (size_t index = 0; index < CC_SHA256_DIGEST_LENGTH; ++index) {
        snprintf(hex + index * 2, sizeof(hex) - index * 2, "%02x", digest[index]);
    }
    return @(hex);
}

BOOL CQCheckDylibProfile(NSString *path,
                          const CQPatchProfile *profile,
                          BOOL *matches,
                          BOOL *alreadyPatched,
                          NSString * _Nullable * _Nullable failureReason,
                          NSError **error) {
    if (!profile || !matches || !alreadyPatched) {
        if (error) *error = CQError(@"缺少版本配置");
        return NO;
    }
    *matches = NO;
    *alreadyPatched = NO;
    if (failureReason) *failureReason = nil;

    NSError *readError = nil;
    NSData *data = [NSData dataWithContentsOfFile:path
                                         options:NSDataReadingMappedIfSafe
                                           error:&readError];
    if (!data) {
        if (error) *error = readError ?: CQError(@"无法读取 wechat.dylib");
        return NO;
    }
    NSString *actualHash = CQDataSHA256(data);
    NSString *expectedHash = profile->dylibSHA256 ? @(profile->dylibSHA256) : @"";
    if (expectedHash.length != 64) {
        if (error) *error = CQError(@"版本配置缺少完整 wechat.dylib SHA-256");
        return NO;
    }
    const char *alternateHash = profile->alternateDylibSHA256;
    if (![actualHash isEqualToString:expectedHash] &&
        !(alternateHash && [actualHash isEqualToString:@(alternateHash)])) {
        if (failureReason) {
            *failureReason = [NSString stringWithFormat:
                @"wechat.dylib SHA-256 不匹配（当前 %@）", actualHash ?: @"未知"];
        }
        return YES;
    }

    size_t sliceOffset = 0;
    size_t sliceSize = 0;
    if (!CQFindSlice(static_cast<const uint8_t *>(data.bytes), data.length,
                      &sliceOffset, &sliceSize, error)) {
        return NO;
    }
    const uint8_t *slice = static_cast<const uint8_t *>(data.bytes) + sliceOffset;

    // 防撤回 cbz 还没对上时地址是 0。不能去读 VA 0（那是 Mach-O 头）。
    if (profile->patchAddress != 0) {
        constexpr size_t patchLength = kPatchLength;
        uint64_t patchOffset = 0;
        if (!CQFileOffsetForVA(slice, sliceSize, profile->patchAddress, &patchOffset, error)) {
            return NO;
        }
        if (patchLength > sizeof(profile->expectedBytes) ||
            patchOffset > sliceSize || sliceSize - patchOffset < patchLength) {
            if (error) *error = CQError(@"补丁地址映射越界");
            return NO;
        }
        const uint8_t *actual = slice + patchOffset;
        if (memcmp(actual, profile->expectedBytes, patchLength) == 0) {
            *alreadyPatched = NO;
        } else if (memcmp(actual, profile->replacementBytes, patchLength) == 0) {
            *alreadyPatched = YES;
        } else {
            NSMutableString *bytes = [NSMutableString string];
            for (size_t index = 0; index < patchLength; ++index) {
                [bytes appendFormat:@"%02X", actual[index]];
            }
            if (failureReason) {
                *failureReason = [NSString stringWithFormat:@"补丁点字节不匹配（当前 %@）", bytes];
            }
            return YES;
        }
    }

    struct EntryCheck {
        uint64_t address;
        const uint32_t *words;
        size_t count;
        NSString *label;
    };
    EntryCheck checks[] = {
        {profile->revokeParserAddress, profile->revokePrologue, 4, @"撤回解析入口"},
        {profile->messageFinalizerAddress, profile->messageFinalizerPrologue, 4, @"消息终结器"},
        {profile->voiceSendAddress, profile->voiceSendPrologue, 4, @"语音发送入口"},
        {profile->voiceMenuGateAddress, profile->voiceMenuGatePrologue, 4, @"语音菜单入口"},
        {profile->repeatMenuBuilderAddress, profile->repeatMenuBuilderPrologue, 4, @"复读菜单入口"},
        {profile->avatarShapeAddress, profile->avatarShapePrologue, 4, @"头像绘制入口"},
        {profile->sessionSelectAddress, profile->sessionSelectPrologue, 3, @"会话切换入口"},
        {profile->commentMenuBuilderAddress, profile->commentMenuBuilderPrologue, 4, @"朋友圈评论菜单入口"},
        {profile->messageFilterAddress, profile->messageFilterPrologue, 4, @"消息过滤入口"},
        {profile->messagePrepareAddress, profile->messagePreparePrologue, 4, @"消息解析入口"},
        {profile->multiSelectControllerAddress, profile->multiSelectControllerWindow, 4, @"多选上限"},
        {profile->multiSelectTipAddress, profile->multiSelectTipWindow, 4, @"多选提示上限"},
        {profile->multiSelectForwardGateAddress, profile->multiSelectForwardGateWindow, 8, @"多选转发条数"},
        {profile->multiSelectTooltipAddress, profile->multiSelectTooltipWindow, 4, @"多选提示条数"},
        {profile->multiSelectCountGateAddress, profile->multiSelectCountGateWindow, 4, @"多选条数拒绝"},
        {profile->multiSelectRangeGateAddress, profile->multiSelectRangeGateWindow, 4, @"多选范围累加"},
        {profile->multiSelectOverflowGateAddress, profile->multiSelectOverflowGateWindow, 4, @"多选溢出判断"},
        {profile->multiSelectReachGateAddress, profile->multiSelectReachGateWindow, 6, @"多选选择到这里"},
        {profile->forwardLimitPrimaryAddress, profile->forwardLimitPrimaryWindow, 4, @"主转发上限"},
        {profile->forwardLimitSecondaryAddress, profile->forwardLimitSecondaryWindow, 4, @"子转发上限"},
        {profile->voiceAutoTextSetStateAddress, profile->voiceAutoTextSetStateWindow, 11, @"语音视图构造"},
        {profile->voiceAutoTextOnClickAddress, profile->voiceAutoTextOnClickWindow, 8, @"语音转文字"},
        {profile->voiceAutoTextFeatureCheckAddress, profile->voiceAutoTextFeatureCheckWindow, 6, @"语音转文字开关"},
        {profile->messageFoldGateAddress, profile->messageFoldGateWindow, 6, @"消息折叠入口"},
        {profile->autoMergeVisibilityAddress, profile->autoMergeVisibilityWindow, 4, @"合并照片显示阈值"},
        {profile->autoMergeDefaultCheckedAddress, profile->autoMergeDefaultCheckedWindow, 4, @"合并照片默认勾选"},
        {profile->autoMergeSendGateAddress, profile->autoMergeSendGateWindow, 4, @"合并照片发送校验"},
        {profile->contactFtsSearchAddress, profile->contactFtsSearchPrologue, 4, @"联系人搜索"},
        {profile->contactFtsItemCtorAddress, profile->contactFtsItemCtorPrologue, 4, @"搜索结果构造"},
        {profile->wcdbGetHandleAddress, profile->wcdbGetHandlePrologue, 4, @"WCDB Handle"},
        {profile->wcdbGetInnerHandleAddress, profile->wcdbGetInnerHandlePrologue, 4, @"WCDB InnerHandle"},
        {profile->wcdbHandleDtorAddress, profile->wcdbHandleDtorPrologue, 4, @"WCDB Handle 析构"},
        {profile->sqlitePrepareV2Address, profile->sqlitePrepareV2Prologue, 4, @"SQLite prepare"},
        {profile->sqliteStepAddress, profile->sqliteStepPrologue, 4, @"SQLite step"},
        {profile->sqliteFinalizeAddress, profile->sqliteFinalizePrologue, 4, @"SQLite finalize"},
        {profile->sqliteColumnInt64Address, profile->sqliteColumnInt64Prologue, 4, @"SQLite column_int64"},
        {profile->sqliteColumnTextAddress, profile->sqliteColumnTextPrologue, 4, @"SQLite column_text"},
        {profile->sqliteColumnBytesAddress, profile->sqliteColumnBytesPrologue, 4, @"SQLite column_bytes"},
    };
    for (const EntryCheck &check : checks) {
        if (check.address == 0) continue;
        NSError *verifyError = nil;
        if (!CQVerifyDWordsAtVA(slice, sliceSize, check.address, check.words, check.count,
                                 check.label, &verifyError)) {
            if (failureReason) *failureReason = verifyError.localizedDescription;
            return YES;
        }
    }
    if (const CQFavoriteVoiceSites *sites = profile->favoriteVoice) {
        const CQCodeSite *favoriteSites[] = {
            &sites->menuFlags, &sites->convertItem, &sites->convertDataItem, &sites->firstDataItem,
            &sites->localPath, &sites->alternatePath, &sites->makeVoice, &sites->baseClone,
            &sites->voiceContext, &sites->voiceDatabase, &sites->voiceStore,
            &sites->voiceBytes, &sites->voiceDownload, &sites->awaitPromise,
            &sites->application, &sites->workScope, &sites->launch,
            &sites->copyDataItem, &sites->destroyDataItem,
        };
        for (const CQCodeSite *site : favoriteSites) {
            NSError *verifyError = nil;
            if (!CQVerifyDWordsAtVA(slice, sliceSize, site->address, site->words,
                                     std::size(site->words), @"收藏语音转发入口", &verifyError)) {
                if (failureReason) *failureReason = verifyError.localizedDescription;
                return YES;
            }
        }
    }
    if (const CQInterfaceSites *sites = profile->interface) {
        for (const CQCodeSite *site : {&sites->flagValue, &sites->discoverVisible, &sites->sidebarVisible}) {
            NSError *verifyError = nil;
            if (!CQVerifyDWordsAtVA(slice, sliceSize, site->address, site->words,
                                     std::size(site->words), @"界面开关入口", &verifyError)) {
                if (failureReason) *failureReason = verifyError.localizedDescription;
                return YES;
            }
        }
    }

    *matches = YES;
    return YES;
}

BOOL CQEnsureDylibSlice(NSString *path, NSError **error) {
    NSData *data = [NSData dataWithContentsOfFile:path options:NSDataReadingMappedIfSafe error:error];
    if (!data) return NO;
    size_t sliceOffset = 0;
    size_t sliceSize = 0;
    return CQFindSlice(static_cast<const uint8_t *>(data.bytes), data.length,
                        &sliceOffset, &sliceSize, error);
}

NSDictionary *CQInfoPlist(NSString *appPath) {
    NSString *infoPath = [appPath stringByAppendingPathComponent:@"Contents/Info.plist"];
    return [NSDictionary dictionaryWithContentsOfFile:infoPath];
}

NSString *CQDylibPath(NSString *appPath) {
    return [appPath stringByAppendingPathComponent:@"Contents/Resources/wechat.dylib"];
}

BOOL CQWriteProcessBytes(uint8_t *target,
                          const uint8_t *bytes,
                          size_t length,
                          NSError **error) {
    return CQPatchCodeBytes(target, bytes, length, error);
}

const CQPatchProfile *CQProfileForMainBundle(NSError **error) {
    NSBundle *bundle = [NSBundle mainBundle];
    NSString *bundleID = bundle.bundleIdentifier ?: @"";
    NSString *shortVersion = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"";
    NSString *buildVersion = [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"";
    const char *selfTestValue = getenv("CQ_MAC_SELFTEST");
    BOOL selfTest = selfTestValue && strcmp(selfTestValue, "1") == 0;
    if (!CQHostBundleIdentifierAllowed(bundleID, selfTest)) {
        if (error) *error = CQError(@"插件只能加载到微信进程");
        return nullptr;
    }
    const CQPatchProfile *profile = CQFindProfile(shortVersion, buildVersion);
    if (!profile) {
        if (error) {
            *error = CQError([NSString stringWithFormat:@"暂不支持当前微信构建 %@（%@）", buildVersion, shortVersion]);
        }
        return nullptr;
    }
    return profile;
}

BOOL CQCheckCurrentProcessBytes(const CQPatchProfile *profile,
                                 CQPatchState *state,
                                 NSError **error) {
    if (!profile) {
        if (error) *error = CQError(@"缺少版本配置");
        return NO;
    }
    if (profile->patchAddress == 0) {
        // 未登记不是“字节坏了”，也不是已经打上。调用方禁止就此写入。
        if (state) *state = CQPatchStatePristine;
        return YES;
    }
    uintptr_t slide = 0;
    if (!CQFindLoadedWeChatDylib(&slide)) {
        if (error) *error = CQError(@"wechat.dylib 尚未加载");
        return NO;
    }
    constexpr size_t patchLength = kPatchLength;
    uint8_t *address = (uint8_t *)(slide + profile->patchAddress);
    std::array<uint8_t, 8> current{};
    memcpy(current.data(), address, patchLength);
    if (memcmp(current.data(), profile->expectedBytes, patchLength) == 0) {
        if (state) *state = CQPatchStatePristine;
        return YES;
    }
    if (memcmp(current.data(), profile->replacementBytes, patchLength) == 0) {
        if (state) *state = CQPatchStateApplied;
        return YES;
    }
    if (error) {
        NSMutableString *actual = [NSMutableString string];
        for (size_t index = 0; index < patchLength; ++index) {
            [actual appendFormat:@"%02X", current[index]];
        }
        *error = CQError([NSString stringWithFormat:@"补丁点字节不匹配（当前 %@）", actual]);
    }
    if (state) *state = CQPatchStateInvalidBytes;
    return NO;
}

}  // namespace

BOOL CQHostBundleIdentifierAllowed(NSString *bundleIdentifier, BOOL selfTest) {
    if (bundleIdentifier.length == 0) return NO;
    if ([bundleIdentifier isEqualToString:@(kBundleIdentifier)]) return YES;
    if ([bundleIdentifier hasPrefix:@"com.tencent.xinWeChat.WCRefineMulti"]) return YES;
    return selfTest && [bundleIdentifier hasPrefix:@"com.tencent.xinWeChat.ChunqingTest"];
}

const CQPatchProfile *CQCurrentProcessProfile(NSError **error) {
    return CQProfileForMainBundle(error);
}

BOOL CQInspectWeChatApp(NSString *appPath, CQAppInspection *inspection, NSError **error) {
    if (!inspection) {
        if (error) *error = CQError(@"缺少检查结果");
        return NO;
    }
    *inspection = {};
    inspection->shortVersion = @"";
    inspection->buildVersion = @"";
    inspection->wechatDylibPath = @"";
    inspection->failureReason = @"";

    NSDictionary *info = CQInfoPlist(appPath);
    if (!info) {
        if (error) *error = CQError(@"找不到微信 Info.plist");
        return NO;
    }
    NSString *bundleID = info[@"CFBundleIdentifier"] ?: @"";
    NSString *shortVersion = info[@"CFBundleShortVersionString"] ?: @"";
    NSString *buildVersion = info[@"CFBundleVersion"] ?: @"";
    inspection->shortVersion = shortVersion;
    inspection->buildVersion = buildVersion;
    if (![bundleID isEqualToString:@(kBundleIdentifier)]) {
        if (error) *error = CQError(@"目标不是微信（bundle id 不匹配）");
        return NO;
    }

    NSString *dylibPath = CQDylibPath(appPath);
    if (![[NSFileManager defaultManager] fileExistsAtPath:dylibPath]) {
        if (error) *error = CQError(@"找不到 Contents/Resources/wechat.dylib");
        return NO;
    }
    inspection->wechatDylibPath = dylibPath;
    if (!CQEnsureDylibSlice(dylibPath, error)) return NO;

    const CQPatchProfile *profile = CQFindProfile(shortVersion, buildVersion);
    if (!profile) {
        inspection->supported = NO;
        inspection->failureReason = [NSString stringWithFormat:@"暂不支持微信 %@（%@）", buildVersion, shortVersion];
        return YES;
    }

    BOOL matches = NO;
    BOOL alreadyPatched = NO;
    NSString *failureReason = nil;
    if (!CQCheckDylibProfile(dylibPath, profile, &matches, &alreadyPatched,
                              &failureReason, error)) {
        return NO;
    }
    inspection->profile = *profile;
    inspection->supported = matches;
    inspection->alreadyPatched = alreadyPatched;
    inspection->failureReason = failureReason ?: @"";
    return YES;
}

BOOL CQInstallNullProfileGuard(NSError **error) {
    const CQPatchProfile *profile = CQProfileForMainBundle(error);
    if (!profile) return NO;
    if (strcmp(profile->buildVersion, "270390") != 0) return YES;

    uintptr_t slide = 0;
    if (!CQFindLoadedWeChatDylib(&slide)) {
        if (error) *error = CQError(@"wechat.dylib 尚未加载");
        return NO;
    }

    // 文件偏移 0x7311f0，这 16 字节在 270390 切片里只出现一次：
    //   cmp x22, #0
    //   csinc w8, w0, wzr, ne
    //   tbz  w8, #0, +0x58      ; -> 0x731250
    //   ldr  w8, [x21, #0x1c4]
    // x22 == 0 时 csinc 把 w8 置 1，接着读空的 x21。
    // 0x731250 不是普通文本：0x422d1e0 失败就取字符串 0x13ac「你撤回了一条消息」，
    // 成功则是 0x13a4「你撤回了一条群公告」。旧的 csel 正好把空记录送进这里。
    // 资料类型不是 1 的原路径在 0x73127c，按消息自己的文本组句子，x21 为空也不读它。
    static const uint8_t original[16] = {
        0xdf, 0x02, 0x00, 0xf1, 0x08, 0x14, 0x9f, 0x1a,
        0xc8, 0x02, 0x00, 0x36, 0xa8, 0xc6, 0x41, 0xb9,
    };
    static const uint8_t oldCsel[16] = {
        0xdf, 0x02, 0x00, 0xf1, 0x08, 0x10, 0x9f, 0x1a,
        0xc8, 0x02, 0x00, 0x36, 0xa8, 0xc6, 0x41, 0xb9,
    };
    // cbz x22, #0x73127c; tbz w0, #0, #0x731250; nop; ldr w8, [x21, #0x1c4]
    static const uint8_t applied[16] = {
        0x76, 0x04, 0x00, 0xb4, 0xe0, 0x02, 0x00, 0x36,
        0x1f, 0x20, 0x03, 0xd5, 0xa8, 0xc6, 0x41, 0xb9,
    };
    uint8_t *site = reinterpret_cast<uint8_t *>(slide + 0x7311f0);
    uint8_t current[16];
    memcpy(current, site, sizeof(current));
    if (memcmp(current, applied, sizeof(applied)) == 0) return YES;
    if (memcmp(current, original, sizeof(original)) != 0 &&
        memcmp(current, oldCsel, sizeof(oldCsel)) != 0) {
        if (error) *error = CQError(@"资料空记录防护的指令和 270390 不一致，没有写入");
        return NO;
    }
    return CQWriteProcessBytes(site, applied, sizeof(applied), error);
}

static bool CQBuildIsOneOf(const char *build, std::initializer_list<const char *> builds) {
    return build && std::any_of(builds.begin(), builds.end(), [build](const char *candidate) {
        return strcmp(build, candidate) == 0;
    });
}

BOOL CQBuildUses421Entries(const char *build) {
    return CQBuildIsOneOf(build, {"270604", "270627", "270689", "270690", "270691", "270692"});
}

BOOL CQBuildUsesExtendedMessageData(const char *build) {
    return CQBuildIsOneOf(build, {"270689", "270690", "270691", "270692"});
}

BOOL CQInstallBrandSearchDumpGuard(NSError **error) {
    const CQPatchProfile *profile = CQProfileForMainBundle(error);
    if (!profile) return NO;
    const bool is270604 = strcmp(profile->buildVersion, "270604") == 0;
    const bool is270627 = strcmp(profile->buildVersion, "270627") == 0;
    const bool is270689 = strcmp(profile->buildVersion, "270689") == 0;
    const bool is270690 = strcmp(profile->buildVersion, "270690") == 0;
    const bool is270691 = strcmp(profile->buildVersion, "270691") == 0;
    const bool is270692 = strcmp(profile->buildVersion, "270692") == 0;
    if (!is270604 && !is270627 && !is270689 && !is270690 && !is270691 && !is270692) return YES;

    uintptr_t slide = 0;
    if (!CQFindLoadedWeChatDylib(&slide)) {
        if (error) *error = CQError(@"wechat.dylib 尚未加载");
        return NO;
    }

    // 270604 在 0x2ff868（bl 0xae100），270690 在 0x3058e8（bl 0xb1c00），
    // 270691 在 0x305a28（bl 仍由末尾立即数绑死）。
    // 28 字节在各自切片里只出现一次，末尾 bl 的立即数绑死位置。
    //   add x0, sp, #0x48
    //   mov x8, x19
    //   mov w1, #-1          ; indent
    //   mov w2, #0x20        ; indent_char = ' '
    //   mov w3, #0           ; ensure_ascii = false
    //   mov w4, #0           ; error_handler::strict
    //   bl  json::dump
    // 严格模式下非法 UTF-8 会 __cxa_throw 且外层没有落地的 catch；
    // 改为 error_handler::replace（w4=1）写 U+FFFD，不再抛。
    static const uint8_t original270604[28] = {
        0xe0, 0x23, 0x01, 0x91, 0xe8, 0x03, 0x13, 0xaa,
        0x01, 0x00, 0x80, 0x12, 0x02, 0x04, 0x80, 0x52,
        0x03, 0x00, 0x80, 0x52, 0x04, 0x00, 0x80, 0x52,
        0x20, 0xba, 0xf6, 0x97,
    };
    static const uint8_t applied270604[28] = {
        0xe0, 0x23, 0x01, 0x91, 0xe8, 0x03, 0x13, 0xaa,
        0x01, 0x00, 0x80, 0x12, 0x02, 0x04, 0x80, 0x52,
        0x03, 0x00, 0x80, 0x52, 0x24, 0x00, 0x80, 0x52,
        0x20, 0xba, 0xf6, 0x97,
    };
    static const uint8_t original270690[28] = {
        0xe0, 0x23, 0x01, 0x91, 0xe8, 0x03, 0x13, 0xaa,
        0x01, 0x00, 0x80, 0x12, 0x02, 0x04, 0x80, 0x52,
        0x03, 0x00, 0x80, 0x52, 0x04, 0x00, 0x80, 0x52,
        0xc0, 0xb0, 0xf6, 0x97,
    };
    static const uint8_t applied270690[28] = {
        0xe0, 0x23, 0x01, 0x91, 0xe8, 0x03, 0x13, 0xaa,
        0x01, 0x00, 0x80, 0x12, 0x02, 0x04, 0x80, 0x52,
        0x03, 0x00, 0x80, 0x52, 0x24, 0x00, 0x80, 0x52,
        0xc0, 0xb0, 0xf6, 0x97,
    };
    static const uint8_t original270691[28] = {
        0xe0, 0x23, 0x01, 0x91, 0xe8, 0x03, 0x13, 0xaa,
        0x01, 0x00, 0x80, 0x12, 0x02, 0x04, 0x80, 0x52,
        0x03, 0x00, 0x80, 0x52, 0x04, 0x00, 0x80, 0x52,
        0x70, 0xb0, 0xf6, 0x97,
    };
    static const uint8_t applied270691[28] = {
        0xe0, 0x23, 0x01, 0x91, 0xe8, 0x03, 0x13, 0xaa,
        0x01, 0x00, 0x80, 0x12, 0x02, 0x04, 0x80, 0x52,
        0x03, 0x00, 0x80, 0x52, 0x24, 0x00, 0x80, 0x52,
        0x70, 0xb0, 0xf6, 0x97,
    };
    static const uint8_t replacement[4] = {0x24, 0x00, 0x80, 0x52};
    // 270692 的 28 字节窗口与 270691 完全一致，地址仍为 0x305a28。
    const bool is270691Plus = is270691 || is270692;
    const uint64_t siteOffset = is270691Plus ? 0x305a28 : is270690 ? 0x3058e8
        : is270689 ? 0x302468 : is270627 ? 0x2fe368 : 0x2ff868;
    uint8_t original[28], applied[28];
    memcpy(original, is270691Plus ? original270691 : is270690 ? original270690 : original270604, sizeof(original));
    memcpy(applied, is270691Plus ? applied270691 : is270690 ? applied270690 : applied270604, sizeof(applied));
    if (is270627 || is270689) {
        const uint32_t call = is270627 ? 0x97F6BF70 : 0x97F6AF20;
        memcpy(original + 24, &call, sizeof(call));
        memcpy(applied + 24, &call, sizeof(call));
    }
    uint8_t *site = reinterpret_cast<uint8_t *>(slide + siteOffset);
    uint8_t current[28];
    memcpy(current, site, sizeof(current));
    if (memcmp(current, applied, sizeof(current)) == 0) return YES;
    if (memcmp(current, original, sizeof(current)) != 0) {
        if (error) {
            *error = CQError([NSString stringWithFormat:
                @"公众号搜索上报的指令和 %s 不一致，没有写入", profile->buildVersion]);
        }
        return NO;
    }
    return CQWriteProcessBytes(site + 20, replacement, sizeof(replacement), error);
}

BOOL CQInstallVoiceTextViewNullGuard(NSError **error) {
    const CQPatchProfile *profile = CQProfileForMainBundle(error);
    if (!profile) return NO;
    const bool is270689 = strcmp(profile->buildVersion, "270689") == 0;
    const bool is270690 = strcmp(profile->buildVersion, "270690") == 0;
    const bool is270691 = strcmp(profile->buildVersion, "270691") == 0;
    const bool is270692 = strcmp(profile->buildVersion, "270692") == 0;
    if (!is270689 && !is270690 && !is270691 && !is270692) return YES;

    uintptr_t slide = 0;
    if (!CQFindLoadedWeChatDylib(&slide)) {
        if (error) *error = CQError(@"wechat.dylib 尚未加载");
        return NO;
    }

    // 搜索聊天记录时 ChatVoiceItemView 的转写子视图可能还没建，
    // +0x4b8 / +0x4c0 / +0x538 / +0x540 都是空。
    // onVoiceTextUpdated：270690 在 0x4fe5d8，270691 在 0x4fe718。这 24 字节只出现一次：
    //   ldr x0, [x19, #0x4c0]
    //   cbz x0, #0x4fe5e8       ; 空则掉进下面两行
    //   mov w1, #1
    //   bl  ...
    //   ldr x0, [x19, #0x538]
    //   ldr x8, [x0]            ; x0 为空即闪退
    // 把 cbz 改成同一条相对跳转（270690 落到 0x4fe620）。270691 函数内间距没变，编码仍是 B4000220。
    // onVoiceTranscribing：270690 在 0x4fe3bc，270691 在 0x4fe4fc。这 24 字节只出现一次。
    // 开头是 ldr x0, [x0, #0x4c0]; cbz x0, #0x4fe3cc。
    // 空指针仍继续读 +0x4b8 / +0x538 / +0x540。
    // 把 cbz 改成同一条相对跳转（270690 落到 0x4fe418）。270691 间距没变，编码仍是 B40002C0。
    static const uint8_t originalUpdated[24] = {
        0x60, 0x62, 0x42, 0xf9, 0x60, 0x00, 0x00, 0xb4,
        0x21, 0x00, 0x80, 0x52, 0xe1, 0x38, 0x6f, 0x95,
        0x60, 0x9e, 0x42, 0xf9, 0x08, 0x00, 0x40, 0xf9,
    };
    static const uint8_t appliedUpdated[24] = {
        0x60, 0x62, 0x42, 0xf9, 0x20, 0x02, 0x00, 0xb4,
        0x21, 0x00, 0x80, 0x52, 0xe1, 0x38, 0x6f, 0x95,
        0x60, 0x9e, 0x42, 0xf9, 0x08, 0x00, 0x40, 0xf9,
    };
    static const uint8_t originalTranscribing[24] = {
        0x00, 0x60, 0x42, 0xf9, 0x60, 0x00, 0x00, 0xb4,
        0x41, 0x00, 0x80, 0x52, 0x68, 0x39, 0x6f, 0x95,
        0x28, 0x00, 0x80, 0x52, 0x68, 0xc6, 0x14, 0x39,
    };
    static const uint8_t appliedTranscribing[24] = {
        0x00, 0x60, 0x42, 0xf9, 0xc0, 0x02, 0x00, 0xb4,
        0x41, 0x00, 0x80, 0x52, 0x68, 0x39, 0x6f, 0x95,
        0x28, 0x00, 0x80, 0x52, 0x68, 0xc6, 0x14, 0x39,
    };
    static const uint8_t originalUpdated270691[24] = {
        0x60, 0x62, 0x42, 0xf9, 0x60, 0x00, 0x00, 0xb4,
        0x21, 0x00, 0x80, 0x52, 0x91, 0x50, 0x6f, 0x95,
        0x60, 0x9e, 0x42, 0xf9, 0x08, 0x00, 0x40, 0xf9,
    };
    static const uint8_t appliedUpdated270691[24] = {
        0x60, 0x62, 0x42, 0xf9, 0x20, 0x02, 0x00, 0xb4,
        0x21, 0x00, 0x80, 0x52, 0x91, 0x50, 0x6f, 0x95,
        0x60, 0x9e, 0x42, 0xf9, 0x08, 0x00, 0x40, 0xf9,
    };
    static const uint8_t originalTranscribing270691[24] = {
        0x00, 0x60, 0x42, 0xf9, 0x60, 0x00, 0x00, 0xb4,
        0x41, 0x00, 0x80, 0x52, 0x18, 0x51, 0x6f, 0x95,
        0x28, 0x00, 0x80, 0x52, 0x68, 0xc6, 0x14, 0x39,
    };
    static const uint8_t appliedTranscribing270691[24] = {
        0x00, 0x60, 0x42, 0xf9, 0xc0, 0x02, 0x00, 0xb4,
        0x41, 0x00, 0x80, 0x52, 0x18, 0x51, 0x6f, 0x95,
        0x28, 0x00, 0x80, 0x52, 0x68, 0xc6, 0x14, 0x39,
    };
    static const uint8_t replacementUpdated[4] = {0x20, 0x02, 0x00, 0xb4};
    static const uint8_t replacementTranscribing[4] = {0xc0, 0x02, 0x00, 0xb4};
    struct Site {
        uint64_t offset;
        const char *name;
        const uint8_t *original;
        const uint8_t *applied;
        const uint8_t *replacement;
        size_t replacementLength;
    };
    static const uint8_t originalUpdated270689[24] = {0x60, 0x62, 0x42, 0xf9, 0x60, 0x00, 0x00, 0xb4, 0x21, 0x00, 0x80, 0x52, 0x89, 0xb2, 0x6e, 0x95, 0x60, 0x9e, 0x42, 0xf9, 0x08, 0x00, 0x40, 0xf9};
    static const uint8_t appliedUpdated270689[24] = {0x60, 0x62, 0x42, 0xf9, 0x20, 0x02, 0x00, 0xb4, 0x21, 0x00, 0x80, 0x52, 0x89, 0xb2, 0x6e, 0x95, 0x60, 0x9e, 0x42, 0xf9, 0x08, 0x00, 0x40, 0xf9};
    static const uint8_t originalTranscribing270689[24] = {0x00, 0x60, 0x42, 0xf9, 0x60, 0x00, 0x00, 0xb4, 0x41, 0x00, 0x80, 0x52, 0x10, 0xb3, 0x6e, 0x95, 0x28, 0x00, 0x80, 0x52, 0x68, 0xc6, 0x14, 0x39};
    static const uint8_t appliedTranscribing270689[24] = {0x00, 0x60, 0x42, 0xf9, 0xc0, 0x02, 0x00, 0xb4, 0x41, 0x00, 0x80, 0x52, 0x10, 0xb3, 0x6e, 0x95, 0x28, 0x00, 0x80, 0x52, 0x68, 0xc6, 0x14, 0x39};
    const Site sites270689[] = {
        {0x4fb158, "语音转文字更新回调", originalUpdated270689, appliedUpdated270689,
         replacementUpdated, sizeof(replacementUpdated)},
        {0x4faf3c, "语音转写中回调", originalTranscribing270689, appliedTranscribing270689,
         replacementTranscribing, sizeof(replacementTranscribing)},
    };
    const Site sites270690[] = {
        {0x4fe5d8, "语音转文字更新回调", originalUpdated, appliedUpdated,
         replacementUpdated, sizeof(replacementUpdated)},
        {0x4fe3bc, "语音转写中回调", originalTranscribing, appliedTranscribing,
         replacementTranscribing, sizeof(replacementTranscribing)},
    };
    const Site sites270691[] = {
        {0x4fe718, "语音转文字更新回调", originalUpdated270691, appliedUpdated270691,
         replacementUpdated, sizeof(replacementUpdated)},
        {0x4fe4fc, "语音转写中回调", originalTranscribing270691, appliedTranscribing270691,
         replacementTranscribing, sizeof(replacementTranscribing)},
    };
    // 270692 的两个 24 字节窗口与 270691 完全一致，地址仍为 0x4fe718 / 0x4fe4fc。
    const bool use270691 = is270691 || is270692;
    const Site *sites = use270691 ? sites270691 : is270689 ? sites270689 : sites270690;
    const size_t siteCount = use270691
        ? (sizeof(sites270691) / sizeof(sites270691[0]))
        : (sizeof(sites270690) / sizeof(sites270690[0]));
    for (size_t index = 0; index < siteCount; ++index) {
        const Site &site = sites[index];
        uint8_t *address = reinterpret_cast<uint8_t *>(slide + site.offset);
        uint8_t current[24];
        memcpy(current, address, sizeof(current));
        if (memcmp(current, site.applied, sizeof(current)) == 0) continue;
        if (memcmp(current, site.original, sizeof(current)) != 0) {
            if (error) {
                *error = CQError([NSString stringWithFormat:
                    @"%s的指令和 %s 不一致，没有写入", site.name, profile->buildVersion]);
            }
            return NO;
        }
        if (!CQWriteProcessBytes(address + 4, site.replacement,
                                  site.replacementLength, error)) {
            return NO;
        }
    }
    return YES;
}

BOOL CQApplyAntiRevokePatch(NSError **error) {
    const CQPatchProfile *profile = CQProfileForMainBundle(error);
    if (!profile) return NO;
    if (profile->patchAddress == 0) {
        if (error) *error = CQError(@"当前微信构建未登记防撤回补丁点");
        return NO;
    }
    CQPatchState state = CQPatchStateUnavailable;
    if (!CQCheckCurrentProcessBytes(profile, &state, error)) return NO;
    if (state == CQPatchStateApplied) return YES;

    uintptr_t slide = 0;
    if (!CQFindLoadedWeChatDylib(&slide)) {
        if (error) *error = CQError(@"wechat.dylib 尚未加载");
        return NO;
    }
    return CQWriteProcessBytes((uint8_t *)(slide + profile->patchAddress),
                                profile->replacementBytes,
                                kPatchLength,
                                error);
}

BOOL CQRestoreAntiRevokePatch(NSError **error) {
    const CQPatchProfile *profile = CQProfileForMainBundle(error);
    if (!profile) return NO;
    // 没登记补丁点就没有可恢复的 4 字节。关掉开关必须成功，否则勾着就关不掉。
    if (profile->patchAddress == 0) return YES;
    CQPatchState state = CQPatchStateUnavailable;
    if (!CQCheckCurrentProcessBytes(profile, &state, error)) return NO;
    if (state == CQPatchStatePristine) return YES;

    uintptr_t slide = 0;
    if (!CQFindLoadedWeChatDylib(&slide)) {
        if (error) *error = CQError(@"wechat.dylib 尚未加载");
        return NO;
    }
    return CQWriteProcessBytes((uint8_t *)(slide + profile->patchAddress),
                                profile->expectedBytes,
                                kPatchLength,
                                error);
}

CQPatchState CQCurrentProcessPatchState(NSError **error) {
    const CQPatchProfile *profile = CQProfileForMainBundle(error);
    if (!profile) return CQPatchStateUnavailable;
    CQPatchState state = CQPatchStateUnavailable;
    if (!CQCheckCurrentProcessBytes(profile, &state, error)) return state;
    return state;
}

NSArray<NSString *> *CQSupportedBuildDescriptions(void) {
    NSMutableArray<NSString *> *rows = [NSMutableArray array];
    NSMutableSet<NSString *> *seen = [NSMutableSet set];
    for (const CQPatchProfile &profile : kProfiles) {
        NSString *row = [NSString stringWithFormat:@"%@（%@）",
                                                   @(profile.displayVersion),
                                                   @(profile.buildVersion)];
        if ([seen containsObject:row]) continue;
        [seen addObject:row];
        [rows addObject:row];
    }
    return rows;
}
