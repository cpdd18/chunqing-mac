#import "CQFavoriteVoice.h"
#import "CQProcess.h"

#import "CQArm64Hook.h"
#import "CQCodePatch.h"
#import "CQSilkVoice.h"

#import <mach-o/dyld.h>
#import <os/log.h>

#include <atomic>
#include <cstring>
#include <functional>
#include <memory>
#include <string>

namespace {

NSError *FavoriteVoiceError(NSString *message) {
    return [NSError errorWithDomain:@"Chunqing.FavoriteVoice"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}


constexpr int32_t kFavoriteTypeVoice = 3;
constexpr size_t kFavoriteTypeOffset = 0x8;
constexpr size_t kFavoriteDurationOffset = 0x2E0;
constexpr size_t kDataItemIDOffset = 0x10;
constexpr size_t kDataItemSize = 0x5D8;
constexpr size_t kScopeExecutorOffset = 0x10;

// 微信语音消息对象（make_shared 分配 0x610，去掉 0x18 控制块）。
constexpr uint32_t kMessageTypeVoice = 0x22;
constexpr size_t kMessageSessionOffset = 0x90;
constexpr size_t kMessageTypeOffset = 0xE4;  // 后 4 字节是子类型
constexpr size_t kMessageSilkOffset = 0x5A8;
constexpr size_t kMessageDurationOffset = 0x5C0;
constexpr size_t kMessageExtraOffset = 0x5C8;

// 虚表前两个字是 offset-to-top 和 typeinfo，必须一起带上，dynamic_cast 要读。
constexpr size_t kVtableHeaderWords = 2;
constexpr size_t kVtableSlots = 8;
constexpr size_t kVtableCloneSlot = 5;

constexpr size_t kMenuMaskOffset = 0xC;  // and w0, w0, #0xfffffffe
constexpr uint32_t kNop = 0xD503201Fu;

constexpr int kMaxVoiceMs = 60 * 1000;
constexpr int kVoiceSlackMs = 1000;
constexpr unsigned long long kMaxVoiceBytes = 2 * 1024 * 1024;

/// 录音发送时传入的附加参数，数值照抄录音器。
struct VoiceExtra {
    int32_t format = 4;  // silk
    int32_t unknown4 = 3;
    int32_t unknown8 = 0x7530;
    int32_t unknownC = 0;
    int64_t unknown10 = 0;
    std::string text;
};
static_assert(sizeof(VoiceExtra) == 0x30, "voice extra ABI mismatch");
static_assert(sizeof(std::string) == 24, "libc++ string ABI mismatch");
static_assert(sizeof(std::shared_ptr<void>) == 16, "shared_ptr ABI mismatch");

using MessagePtr = std::shared_ptr<void>;
using ConvertFn = intptr_t (*)(void *favorite, MessagePtr *out);
using FirstDataItemFn = void *(*)(void *favorite);
using LocalPathFn = std::string (*)(void *dataItem, int, int);
using AlternatePathFn = std::string (*)(void *dataItem, int);
using MakeVoiceFn = MessagePtr (*)(void *unused, const std::string *session,
                                   const std::string *silk, const int *durationMs,
                                   const void *extra);
using CloneFn = MessagePtr (*)(void *message);
using VoiceContextFn = std::shared_ptr<void> (*)();
using VoiceChildFn = std::shared_ptr<void> (*)(void *parent);
using VoiceBytesFn = std::string (*)(void *store, const std::string *dataID);
using VoiceDownloadFn = std::shared_ptr<void> (*)(void *store, void *dataItem, int, void *,
                                                  void **progress);
using ApplicationFn = void *(*)();
using CopyDataItemFn = void *(*)(void *to, const void *from);
using DestroyDataItemFn = void *(*)(void *dataItem);

/// 微信的异步结果，第三个字是调用方自己的序号。
struct Promise {
    std::shared_ptr<void> state;
    uint64_t unknown10 = 0;
};
static_assert(sizeof(Promise) == 0x18, "promise ABI mismatch");
using AwaitFn = void (*)(Promise *promise);

/// 微信记录协程来源用的结构，只写进日志。
struct CodeLocation {
    const char *function;
    const char *file;
    int line;
    const void *caller;
};
static_assert(sizeof(CodeLocation) == 0x20, "location ABI mismatch");
static_assert(sizeof(std::function<void()>) == 0x20, "function ABI mismatch");
using LaunchFn = std::shared_ptr<void> (*)(void *scope, const CodeLocation *location,
                                           std::function<void()> *body, int);

struct NativeFunctions {
    FirstDataItemFn firstDataItem = nullptr;
    LocalPathFn localPath = nullptr;
    AlternatePathFn alternatePath = nullptr;
    MakeVoiceFn makeVoice = nullptr;
    CloneFn baseClone = nullptr;
    uintptr_t voiceVtable = 0;
    VoiceContextFn voiceContext = nullptr;
    VoiceChildFn voiceDatabase = nullptr;
    VoiceChildFn voiceStore = nullptr;
    VoiceBytesFn voiceBytes = nullptr;
    VoiceDownloadFn voiceDownload = nullptr;
    AwaitFn awaitPromise = nullptr;
    ApplicationFn application = nullptr;
    VoiceChildFn workScope = nullptr;
    LaunchFn launch = nullptr;
    CopyDataItemFn copyDataItem = nullptr;
    DestroyDataItemFn destroyDataItem = nullptr;
};

NativeFunctions gNative;
int64_t gVoiceTimeout = 5 * NSEC_PER_SEC;
CQArm64Hook gItemHook;
CQArm64Hook gDataItemHook;
uint8_t *gMenuMask = nullptr;
uint32_t gSavedMenuMask = 0;
std::atomic_bool gInstalled{false};

// 已经交给微信的消息可能晚于卸载才释放，所以这份虚表一直有效。
uintptr_t gVoiceVtable[kVtableHeaderWords + kVtableSlots];

template <typename T>
T &Field(void *object, size_t offset) {
    return *reinterpret_cast<T *>(static_cast<uint8_t *>(object) + offset);
}

os_log_t Log() {
    static os_log_t log = os_log_create("com.chunqing.mac", "favorite-voice");
    return log;
}

MessagePtr CloneVoiceMessage(void *message);

/// 构造语音消息并换上私有虚表。虚表不是预期的语音类时返回空。
MessagePtr MakeVoiceMessage(const std::string &session, const std::string &silk,
                            int durationMs, const void *extra) {
    MessagePtr message = gNative.makeVoice(nullptr, &session, &silk, &durationMs, extra);
    if (!message || Field<uintptr_t>(message.get(), 0) != gNative.voiceVtable) return nullptr;
    Field<uint32_t>(message.get(), kMessageTypeOffset) = kMessageTypeVoice;
    Field<uintptr_t>(message.get(), 0) =
        reinterpret_cast<uintptr_t>(gVoiceVtable + kVtableHeaderWords);
    return message;
}

/// 替换克隆槽。每个收件人各调一次，构造函数会为每份生成新的客户端 ID。
MessagePtr CloneVoiceMessage(void *message) {
    try {
        MessagePtr copy = MakeVoiceMessage(Field<std::string>(message, kMessageSessionOffset),
                                           Field<std::string>(message, kMessageSilkOffset),
                                           Field<int>(message, kMessageDurationOffset),
                                           &Field<uint8_t>(message, kMessageExtraOffset));
        if (copy) {
            Field<uint64_t>(copy.get(), kMessageTypeOffset) =
                Field<uint64_t>(message, kMessageTypeOffset);
            return copy;
        }
    } catch (...) {
    }
    // 基类克隆不带语音数据，微信的发送处理会拒绝它，不会发出空语音。
    os_log_error(Log(), "clone failed");
    return gNative.baseClone(message);
}

void PrepareVtable() {
    const auto *source = reinterpret_cast<const uintptr_t *>(gNative.voiceVtable);
    memcpy(gVoiceVtable, source - kVtableHeaderWords, sizeof(gVoiceVtable));
    gVoiceVtable[kVtableHeaderWords + kVtableCloneSlot] =
        reinterpret_cast<uintptr_t>(&CloneVoiceMessage);
}

NSData *ReadVoiceFile(const std::string &path) {
    if (path.empty()) return nil;
    NSString *name = [NSFileManager.defaultManager
        stringWithFileSystemRepresentation:path.data() length:path.size()];
    NSDictionary *attributes = [NSFileManager.defaultManager attributesOfItemAtPath:name error:nil];
    if (![attributes.fileType isEqualToString:NSFileTypeRegular] ||
        attributes.fileSize == 0 || attributes.fileSize > kMaxVoiceBytes) {
        return nil;
    }
    return [NSData dataWithContentsOfFile:name];
}

/// 一次读取。界面线程等不到结果会先走，所以协程自己留一份收藏内容。
struct VoiceRequest {
    alignas(16) uint8_t dataItem[kDataItemSize] = {};
    std::string silk;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);

    explicit VoiceRequest(const void *source) { gNative.copyDataItem(dataItem, source); }
    ~VoiceRequest() { gNative.destroyDataItem(dataItem); }
    VoiceRequest(const VoiceRequest &) = delete;
    VoiceRequest &operator=(const VoiceRequest &) = delete;
};

/// 只能在微信的协程里运行。先读收藏数据库，没有就让微信下载，再读一次。
void LoadStoredVoice(VoiceRequest &request) {
    const std::shared_ptr<void> context = gNative.voiceContext();
    const std::shared_ptr<void> database = context ? gNative.voiceDatabase(context.get()) : nullptr;
    const std::shared_ptr<void> store = database ? gNative.voiceStore(database.get()) : nullptr;
    if (!store) return;
    const std::string &dataID = Field<std::string>(request.dataItem, kDataItemIDOffset);
    request.silk = gNative.voiceBytes(store.get(), &dataID);
    if (!request.silk.empty()) return;
    void *progress = nullptr;
    Promise promise{gNative.voiceDownload(store.get(), request.dataItem, 1, nullptr, &progress)};
    if (!promise.state) return;
    gNative.awaitPromise(&promise);
    request.silk = gNative.voiceBytes(store.get(), &dataID);
}

/// 在界面线程调用。超时后下载仍会继续，用户再点一次转发就能读到。
NSData *ReadStoredVoice(void *dataItem) {
    void *application = gNative.application();
    const std::shared_ptr<void> scope = application ? gNative.workScope(application) : nullptr;
    if (!scope || !Field<void *>(scope.get(), kScopeExecutorOffset)) return nil;

    auto request = std::make_shared<VoiceRequest>(dataItem);
    std::function<void()> body = [request] {
        try {
            LoadStoredVoice(*request);
        } catch (...) {
            request->silk.clear();
            os_log_error(Log(), "stored voice failed");
        }
        dispatch_semaphore_signal(request->done);
    };
    const CodeLocation location = {"ReadStoredVoice", "CQFavoriteVoice.mm", __LINE__,
                                   __builtin_return_address(0)};
    gNative.launch(scope.get(), &location, &body, 1);
    if (dispatch_semaphore_wait(request->done, dispatch_time(DISPATCH_TIME_NOW, gVoiceTimeout))) {
        os_log_error(Log(), "stored voice timed out");
        return nil;
    }
    if (request->silk.empty() || request->silk.size() > kMaxVoiceBytes) return nil;
    return [NSData dataWithBytes:request->silk.data() length:request->silk.size()];
}

/// 失败返回空，由调用方回到微信原来的转换函数（提示「语音无法转发」）。
MessagePtr VoiceMessageFromDataItem(void *dataItem) {
    if (!dataItem) return nullptr;
    @autoreleasepool {
        @try {
            NSData *data = ReadVoiceFile(gNative.localPath(dataItem, 1, 0));
            if (!data) data = ReadVoiceFile(gNative.alternatePath(dataItem, 1));
            if (!data) data = ReadStoredVoice(dataItem);
            if (!data) {
                os_log_error(Log(), "convert refused: voice unavailable");
                return nullptr;
            }
            const int counted = CQSilkDurationMs(data.bytes, data.length);
            if (counted <= 0 || counted > kMaxVoiceMs + kVoiceSlackMs) {
                os_log_error(Log(), "convert refused: silk duration=%{public}d stored=%{public}d",
                             counted, Field<int32_t>(dataItem, kFavoriteDurationOffset));
                return nullptr;
            }
            const std::string silk(static_cast<const char *>(data.bytes), data.length);
            const VoiceExtra extra;
            // 会话留空，微信选完收件人后逐个填写。
            MessagePtr message = MakeVoiceMessage(std::string(), silk,
                                                  MIN(counted, kMaxVoiceMs), &extra);
            if (!message) os_log_error(Log(), "convert refused: unexpected message class");
            return message;
        } @catch (...) {
            os_log_error(Log(), "convert refused: exception");
            return nullptr;
        }
    }
}

bool IsVoice(void *favorite) {
    return favorite && Field<int32_t>(favorite, kFavoriteTypeOffset) == kFavoriteTypeVoice;
}

intptr_t ConvertItem(void *item, MessagePtr *out) {
    if (out && IsVoice(item)) {
        if (MessagePtr message = VoiceMessageFromDataItem(gNative.firstDataItem(item))) {
            *out = std::move(message);
            return 0;
        }
    }
    return gItemHook.original<ConvertFn>()(item, out);
}

intptr_t ConvertDataItem(void *dataItem, MessagePtr *out) {
    if (out && IsVoice(dataItem)) {
        if (MessagePtr message = VoiceMessageFromDataItem(dataItem)) {
            *out = std::move(message);
            return 0;
        }
    }
    return gDataItemHook.original<ConvertFn>()(dataItem, out);
}

bool SiteMatches(uintptr_t slide, const CQCodeSite &site) {
    return memcmp(reinterpret_cast<const void *>(slide + site.address),
                  site.words, sizeof(site.words)) == 0;
}

/// 逆序撤回。任何一步失败都保留其余状态，下次还能继续撤。
BOOL Restore(NSError **error) {
    if (gMenuMask) {
        if (!CQPatchCodeBytes(gMenuMask, &gSavedMenuMask, sizeof(gSavedMenuMask), error)) return NO;
        gMenuMask = nullptr;
    }
    return CQArm64HookUninstall(&gDataItemHook, error) &&
           CQArm64HookUninstall(&gItemHook, error);
}


}  // namespace

BOOL CQFavoriteVoiceSupportsProfile(const CQPatchProfile *profile) {
    return profile && profile->favoriteVoice != nullptr;
}

BOOL CQFavoriteVoiceInstall(const CQPatchProfile *profile, NSError **error) {
    if (!CQFavoriteVoiceSupportsProfile(profile)) {
        if (error) *error = FavoriteVoiceError(@"当前微信构建尚未登记收藏语音转发入口");
        return NO;
    }
    if (gInstalled.load()) return YES;
    uintptr_t slide = 0;
    if (!CQFindWeChatSlide(&slide)) {
        if (error) *error = FavoriteVoiceError(@"wechat.dylib 尚未加载");
        return NO;
    }
    // 上次失败可能留下没撤干净的部分，先清掉再核对字节。
    if (!Restore(error)) return NO;

    const CQFavoriteVoiceSites &sites = *profile->favoriteVoice;
    const struct { const CQCodeSite &site; NSString *name; } checks[] = {
        {sites.menuFlags, @"收藏语音菜单"},
        {sites.convertItem, @"收藏转换"},
        {sites.convertDataItem, @"收藏内容转换"},
        {sites.firstDataItem, @"收藏内容读取"},
        {sites.localPath, @"收藏文件路径"},
        {sites.alternatePath, @"收藏备用路径"},
        {sites.makeVoice, @"语音消息构造"},
        {sites.baseClone, @"消息克隆"},
        {sites.voiceContext, @"收藏语音上下文"},
        {sites.voiceDatabase, @"收藏语音数据库"},
        {sites.voiceStore, @"收藏语音存储"},
        {sites.voiceBytes, @"收藏语音内容"},
        {sites.voiceDownload, @"收藏语音下载"},
        {sites.awaitPromise, @"协程等待"},
        {sites.application, @"应用对象"},
        {sites.workScope, @"协程作用域"},
        {sites.launch, @"协程启动"},
        {sites.copyDataItem, @"收藏内容复制"},
        {sites.destroyDataItem, @"收藏内容释放"},
    };
    for (const auto &check : checks) {
        if (!SiteMatches(slide, check.site)) {
            if (error) *error = FavoriteVoiceError([check.name stringByAppendingString:@"入口字节不匹配"]);
            return NO;
        }
    }
    const auto *vtable = reinterpret_cast<const uintptr_t *>(slide + sites.voiceVtable);
    if (vtable[kVtableCloneSlot] != slide + sites.baseClone.address) {
        if (error) *error = FavoriteVoiceError(@"语音消息虚表不匹配");
        return NO;
    }

    gNative.firstDataItem = reinterpret_cast<FirstDataItemFn>(slide + sites.firstDataItem.address);
    gNative.localPath = reinterpret_cast<LocalPathFn>(slide + sites.localPath.address);
    gNative.alternatePath = reinterpret_cast<AlternatePathFn>(slide + sites.alternatePath.address);
    gNative.makeVoice = reinterpret_cast<MakeVoiceFn>(slide + sites.makeVoice.address);
    gNative.baseClone = reinterpret_cast<CloneFn>(slide + sites.baseClone.address);
    gNative.voiceVtable = slide + sites.voiceVtable;
    gNative.voiceContext = reinterpret_cast<VoiceContextFn>(slide + sites.voiceContext.address);
    gNative.voiceDatabase = reinterpret_cast<VoiceChildFn>(slide + sites.voiceDatabase.address);
    gNative.voiceStore = reinterpret_cast<VoiceChildFn>(slide + sites.voiceStore.address);
    gNative.voiceBytes = reinterpret_cast<VoiceBytesFn>(slide + sites.voiceBytes.address);
    gNative.voiceDownload = reinterpret_cast<VoiceDownloadFn>(slide + sites.voiceDownload.address);
    gNative.awaitPromise = reinterpret_cast<AwaitFn>(slide + sites.awaitPromise.address);
    gNative.application = reinterpret_cast<ApplicationFn>(slide + sites.application.address);
    gNative.workScope = reinterpret_cast<VoiceChildFn>(slide + sites.workScope.address);
    gNative.launch = reinterpret_cast<LaunchFn>(slide + sites.launch.address);
    gNative.copyDataItem = reinterpret_cast<CopyDataItemFn>(slide + sites.copyDataItem.address);
    gNative.destroyDataItem = reinterpret_cast<DestroyDataItemFn>(slide + sites.destroyDataItem.address);
    PrepareVtable();

    // 菜单最后放开：转换没接好之前不能让用户看到「转发」。
    constexpr size_t kWords = sizeof(sites.convertItem.words) / sizeof(uint32_t);
    uint8_t *menuMask = reinterpret_cast<uint8_t *>(slide + sites.menuFlags.address) + kMenuMaskOffset;
    BOOL ok = CQArm64HookInstall(&gItemHook,
                                  reinterpret_cast<void *>(slide + sites.convertItem.address),
                                  sites.convertItem.words, kWords,
                                  reinterpret_cast<void *>(&ConvertItem), error) &&
              CQArm64HookInstall(&gDataItemHook,
                                  reinterpret_cast<void *>(slide + sites.convertDataItem.address),
                                  sites.convertDataItem.words, kWords,
                                  reinterpret_cast<void *>(&ConvertDataItem), error);
    if (ok) {
        memcpy(&gSavedMenuMask, menuMask, sizeof(gSavedMenuMask));
        ok = CQPatchCodeBytes(menuMask, &kNop, sizeof(kNop), error);
        if (ok) gMenuMask = menuMask;
    }
    if (!ok) {
        Restore(nil);
        return NO;
    }
    gInstalled.store(true);
    os_log_info(Log(), "installed");
    return YES;
}

BOOL CQFavoriteVoiceUninstall(NSError **error) {
    // 先清标志：撤到一半失败时，下次安装会先撤干净再重装。
    gInstalled.store(false);
    if (!Restore(error)) return NO;
    return YES;
}

BOOL CQFavoriteVoiceIsInstalled(void) {
    return gInstalled.load();
}
