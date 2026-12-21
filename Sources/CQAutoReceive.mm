#import "CQAutoReceive.h"
#import "CQProcess.h"
#import "CQLibcppString.h"
#import "CQMessageBlock.h"
#import "CQMessageCapture.h"
#import "CQRecallNotify.h"

#import "CQRules.h"
#import "CQContactName.h"
#import "CQPayAlert.h"
#import <UserNotifications/UserNotifications.h>
#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/dyld.h>
#import <mach-o/loader.h>
#import <mach/mach.h>

#include <algorithm>
#include <atomic>
#include <cctype>
#include <chrono>
#include <cmath>
#include <cstdarg>
#include <cstddef>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <ctime>
#include <deque>
#include <functional>
#include <memory>
#include <mutex>
#include <new>
#include <string>
#include <sys/time.h>
#include <type_traits>
#include <unordered_set>

NSString *const kCQRedPacketPrivateKey = @"ChunqingAutoRedPacketPrivateAccount";
NSString *const kCQRedPacketGroupKey = @"ChunqingAutoRedPacketGroupAccount";
NSString *const kCQTransferAccountKey = @"ChunqingAutoTransferAccount";
NSString *const kCQTransferPrivateAccountKey = @"ChunqingAutoTransferPrivateAccount";
NSString *const kCQTransferGroupAccountKey = @"ChunqingAutoTransferGroupAccount";
NSString *const kCQAutoReceiveDelayKey = @"ChunqingAutoReceiveDelayMs";
NSString *const kCQAutoReceivePacketReplyKey = @"ChunqingAutoReceiveRedPacketReplyText";
NSString *const kCQAutoReceiveTransferReplyKey = @"ChunqingAutoReceiveTransferReplyText";
NSString *const kCQPayAlertKey = @"ChunqingPayAlert";
/// 旧版共用的自动回复键，仅用于一次性迁移。
static NSString *const kCQAutoReceiveLegacyReplyKey = @"ChunqingAutoReceiveReplyText";
/// 旧版手动绑定账号键，已废弃，启动时清掉。
static NSString *const kCQAutoReceiveLegacyManualAccountKey = @"ChunqingAutoReceiveManualAccount";

namespace {

constexpr int64_t kDefaultDelayMilliseconds = 300;
constexpr int64_t kMaximumDelayMilliseconds = 10000;
constexpr size_t kMaxReplyBytes = 200;

constexpr uint32_t kDisplayBytes = 0x350;
constexpr size_t kMaxXMLBytes = 64 * 1024;
constexpr size_t kMaxSeen = 4096;
constexpr int64_t kSeenRetentionSeconds = 600;
constexpr size_t kMaxPendingPackets = 32;
constexpr size_t kMaxPendingTransfers = 16;
constexpr int64_t kFreshSeconds = 60;
constexpr int64_t kRequestTimeoutSeconds = 20;
constexpr int64_t kFirstRequestDelayMilliseconds = 200;
constexpr uint32_t kMaxServiceRetries = 50;
constexpr int64_t kServiceRetryDelayMilliseconds = 100;

struct ImageInfo {
    uintptr_t slide = 0;
    uintptr_t textStart = 0;
    uintptr_t textEnd = 0;
};

struct NativeCheck {
    uintptr_t address;
    uint32_t words[3];
};

struct NativeProfile {
    const char *build;
    uintptr_t appContext;
    uintptr_t getService;
    uintptr_t serviceDescriptor;
    uintptr_t serviceDescriptorKey;
    uintptr_t receiveService;
    uintptr_t openService;
    uintptr_t subscribe;
    uintptr_t messageToDisplay;
    uintptr_t displayDestroy;
    uintptr_t rttiBase;
    uintptr_t rttiReceive;
    uintptr_t rttiOpen;
    uintptr_t messageVtable;
    uintptr_t displayVtable;
    uintptr_t transferTask;
    uintptr_t transferSubscribe;
    uint32_t transferAttachOffset;
    uint32_t transferInvalidTimeOffset;
    uint32_t transferTransactionIDOffset;
    uint32_t transferTransferIDOffset;
    uint32_t transferResultCgiCodeOffset;
    uint32_t transferResultRetcodeOffset;
    uint32_t transferObjectSize;
    NativeCheck checks[15];
    /// 拆红包回包里本人领到的金额（int32，分）。0 表示该构建没有核实。
    uint32_t openAmountOffset = 0;
};

constexpr NativeProfile kNativeProfiles[] = {
    {
        "270390",
        0x4032264, 0x3f72a2c, 0x9516938, 0x4f732c,
        0x3e456c8, 0x3e456d0, 0x53b61c,
        0x45c46ac, 0x378e0c,
        0x951b7d0, 0x976ca78, 0x976caf8,
        0x9799028, 0x979f158, 0x3e45630, 0x53f430,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x45c46ac, {0xd10203ff, 0xa9045ff8, 0xa90557f6}},
            {0x378e0c, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x4032264, {0xf002e928, 0xf9437500, 0xd65f03c0}},
            {0x3f72a2c, {0xd107c3ff, 0xa91a67fa, 0xa91b5ff8}},
            {0x3e456c8, {0xf9401c00, 0x17ff8dcd, 0xf9401c00}},
            {0x3e456d0, {0xf9401c00, 0x17ff8ec9, 0xf9401c00}},
            {0x53b61c, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3e3ee90, {0xd104c3ff, 0xa90f6ffc, 0xa91057f6}},
            {0x3e3e660, {0xa9bc6ffc, 0xa90157f6, 0xa9024ff4}},
            {0x3e45630, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x53f430, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
    },
    {
        "270604",
        0x3c30574, 0x3b7b748, 0x8371c60, 0x47657c,
        0x3a26460, 0x3a26468, 0x593748,
        0x40e9e5c, 0x414eff4,
        0x8383800, 0x85e9cb8, 0x85e9d38,
        0x8624160, 0x862aac0, 0x3a263c4, 0x590740,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x40e9e5c, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x414eff4, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x3c30574, {0xb0026f68, 0xf9419900, 0xd65f03c0}},
            {0x3b7b748, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x3a26460, {0xf9401c00, 0x17ffaae0, 0xf9401c00}},
            {0x3a26468, {0xf9401c00, 0x17ffaba4, 0xf9401c00}},
            {0x593748, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3a0c068, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x3a0bb4c, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x3a263c4, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x590740, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
    },
    {
        "270627",
        0x3c26774, 0x3b71948, 0x8365680, 0x47507c,
        0x3a1bba0, 0x3a1bba8, 0x592248,
        0x40e2e5c, 0x4147ff4,
        0x8377220, 0x85dd018, 0x85dd098,
        0x86177c0, 0x861e120, 0x3a1bb04, 0x58f240,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x40e2e5c, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x4147ff4, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x3c26774, {0xf0026f48, 0xf9414100, 0xd65f03c0}},
            {0x3b71948, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x3a1bba0, {0xf9401c00, 0x17ffaae0, 0xf9401c00}},
            {0x3a1bba8, {0xf9401c00, 0x17ffaba4, 0xf9401c00}},
            {0x592248, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3a017a8, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x3a0128c, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x3a1bb04, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x58f240, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
    },
    {
        // 270689：服务描述符、收红包、订阅由 0x5a4418..0x5a44d8 的原生调用链确认，
        // 拆红包由 0x122ec44 确认，转账任务与订阅由 0x1224dc0 / 0x1224e14 确认。
        "270689",
        0x3d0b208, 0x3c48358, 0x8690bc0, 0x4892fc,
        0x3aee87c, 0x3aee884, 0x5a4848,
        0x41da11c, 0x423f908,
        0x86a2760, 0x890d700, 0x890d780,
        0x89485f0, 0x894ef50, 0x3aee7e0, 0x5a1840,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x41da11c, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x423f908, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x3d0b208, {0x90028248, 0xf9418100, 0xd65f03c0}},
            {0x3c48358, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x3aee87c, {0xf9401c00, 0x17ffaaa9, 0xf9401c00}},
            {0x3aee884, {0xf9401c00, 0x17ffab6d, 0xf9401c00}},
            {0x5a4848, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3ad43a8, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x3ad3e8c, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x3aee7e0, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x5a1840, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
        // 拆红包回包的解析函数 0x3ad6ad4 把 amount 写到 +0xE8，单位是分。
        0xE8,
    },
    {
        "270690",
        0x3d2f464, 0x3c6c550, 0x86c18b0, 0x48c77c,
        0x3b136fc, 0x3b13704, 0x5a7cc8,
        0x41fed1c, 0x4264508,
        0x86d3450, 0x893e770, 0x893e7f0,
        0x8979668, 0x897ffc8, 0x3b13660, 0x5a4cc0,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x41fed1c, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x4264508, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x3d2f464, {0x900282a8, 0xf9443100, 0xd65f03c0}},
            {0x3c6c550, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x3b136fc, {0xf9401c00, 0x17ffaaa9, 0xf9401c00}},
            {0x3b13704, {0xf9401c00, 0x17ffab6d, 0xf9401c00}},
            {0x5a7cc8, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3af9228, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x3af8d0c, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x3b13660, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x5a4cc0, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
    },
    {
        "270692",
        0x3d34e64, 0x3c71f50, 0x86c98c0, 0x48c8bc,
        0x3b190fc, 0x3b19104, 0x5a7e08,
        0x420471c, 0x4269f08,
        0x86db460, 0x8946bb0, 0x8946c30,
        0x8981aa8, 0x8988408, 0x3b19060, 0x5a4e00,
        0xD8, 0x108, 0x180, 0x198, 0x20, 0x40, 0x1B0,
        {
            {0x420471c, {0xd10243ff, 0xa9055ff8, 0xa90657f6}},
            {0x4269f08, {0xa9be4ff4, 0xa9017bfd, 0x910043fd}},
            {0x3d34e64, {0xf00282a8, 0xf9446100, 0xd65f03c0}},
            {0x3c71f50, {0xa9bb67fa, 0xa9015ff8, 0xa90257f6}},
            {0x3b190fc, {0xf9401c00, 0x17ffaaa9, 0xf9401c00}},
            {0x3b19104, {0xf9401c00, 0x17ffab6d, 0xf9401c00}},
            {0x5a7e08, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
            {0x3afec28, {0xd10543ff, 0xa90f6ffc, 0xa91067fa}},
            {0x3afe70c, {0xa9bd57f6, 0xa9014ff4, 0xa9027bfd}},
            {0x3b19060, {0xd100c3ff, 0xa9014ff4, 0xa9027bfd}},
            {0x5a4e00, {0xd10303ff, 0xa9085ff8, 0xa90957f6}},
        },
        // 解析函数 0x3b01354，与 270689 的 0x3ad6ad4 逐条一致。
        0xE8,
    },
};

struct ReceiptGate {
    std::atomic_bool enabled{false};
    std::atomic<uint64_t> epoch{0};
    int64_t enabledAtMs = 0;

    void set(bool active, int64_t nowMs) {
        if (active == enabled.load(std::memory_order_acquire)) return;
        enabledAtMs = active ? nowMs : 0;
        epoch.fetch_add(1, std::memory_order_acq_rel);
        enabled.store(active, std::memory_order_release);
    }

    bool accepts(uint64_t capturedEpoch, int64_t createdMs) const {
        return enabled.load(std::memory_order_acquire) &&
               epoch.load(std::memory_order_acquire) == capturedEpoch &&
               createdMs > enabledAtMs;
    }
};

struct Attempt;
struct ReceiptQueue {
    size_t capacity;
    std::deque<std::shared_ptr<Attempt>> pending;
    std::deque<std::shared_ptr<Attempt>> waiting;
    std::shared_ptr<Attempt> current;

    explicit ReceiptQueue(size_t limit) : capacity(limit) {}

    bool contains(NSString *key) const;
    void promote();
    void enqueue(const std::shared_ptr<Attempt> &attempt);
};

std::atomic<const CQPatchProfile *> gPatchProfile{nullptr};
std::atomic<const NativeProfile *> gNativeProfile{nullptr};
std::atomic<uintptr_t> gSlide{0};
std::atomic<uint64_t> gGeneration{0};
ReceiptGate gPrivatePackets, gGroupPackets, gPrivateTransfers, gGroupTransfers;
NSData *gBoundAccountToken;
NSString *gPacketStatus;
NSString *gTransferStatus;
NSMutableOrderedSet<NSString *> *gSeen;
NSMutableDictionary<NSString *, NSNumber *> *gSeenTimes;
ReceiptQueue gPackets(kMaxPendingPackets);
ReceiptQueue gPrivateQueue(kMaxPendingTransfers);
ReceiptQueue gGroupQueue(kMaxPendingTransfers);
std::deque<std::shared_ptr<Attempt>> gRetiredAttempts;
std::atomic_bool gRuntimePrepared{false};
dispatch_source_t gAccountTimer = nil;

struct alignas(16) DisplayBytes {
    uint8_t bytes[kDisplayBytes];
};
static_assert(std::is_trivial_v<DisplayBytes>);

struct DisplayStorage {
    alignas(16) uint8_t bytes[kDisplayBytes] = {};
    uintptr_t destroy = 0;
    bool live = false;

    DisplayStorage() = default;
    DisplayStorage(const DisplayStorage &) = delete;
    DisplayStorage &operator=(const DisplayStorage &) = delete;
    ~DisplayStorage();
};

struct NativeTask {
    std::function<void(void *)> callable;
    std::weak_ptr<void> weak;
    uintptr_t extra = 0;
};

struct Subscription {
    uint64_t identifier = 0;
    std::shared_ptr<void> receiver;
    std::shared_ptr<void> auxiliary;
};

struct SourceLocation {
    const char *function;
    const char *file;
    int32_t line;
    uint32_t padding;
    uintptr_t pc;
};

using SuccessCallback = std::function<void(const std::shared_ptr<void> &)>;
using ErrorCallback = std::function<void()>;
using CompleteCallback = std::function<void()>;
using AppContextFn = void *(*)(void);
using AccountFn = const std::string *(*)(void *);
using SharedRetFn = std::shared_ptr<void> (*)(void *);
using GetServiceFn = std::shared_ptr<void> (*)(void *, void *);
using ConvertFn = DisplayBytes (*)(const void *);
using DestroyDisplayFn = void (*)(void *);
using ReceiveFn = NativeTask (*)(void *, const void *);
using OpenFn = NativeTask (*)(void *, const void *, const std::string *);
using SubscribeFn = Subscription (*)(NativeTask *, SuccessCallback *, ErrorCallback *,
                                     CompleteCallback *, SourceLocation *);
using DynamicCastFn = void *(*)(const void *, const void *, const void *, ptrdiff_t);
using TransferTaskFn = NativeTask (*)(void *, const std::shared_ptr<void> *,
                                      const std::string *);

static_assert(sizeof(Subscription) == 0x28);
static_assert(sizeof(SourceLocation) == 0x20);
static_assert(sizeof(std::function<void()>) == 0x20);
static_assert(sizeof(NativeTask) == 0x38);
static_assert(offsetof(NativeTask, weak) == 0x20);
static_assert(offsetof(NativeTask, extra) == 0x30);

struct MessageSnapshot {
    uint64_t generation = 0;
    uint64_t serverID = 0;
    uint32_t wireType = 0;
    uint32_t created = 0;
    int64_t createdMs = 0;
    std::string from;
    std::string to;
    std::string sender;
    std::string session;
    std::string content;
    uint64_t privatePacketEpoch = 0;
    uint64_t groupPacketEpoch = 0;
    uint64_t privateTransferEpoch = 0;
    uint64_t groupTransferEpoch = 0;
};

enum class ReceiptKind {
    Invalid,
    RedPacket,
    Transfer,
};

struct Receipt {
    ReceiptKind kind = ReceiptKind::Invalid;
    std::string account;
    std::string session;
    std::string sender;
    std::string sendID;
    std::string transferID;
    std::string attach;
    uint64_t serverID = 0;
    int64_t amountCents = 0;
    int64_t expiresAt = 0;
    int32_t invalidTime = 0;
    uint32_t beginTime = 0;
    bool group = false;
    /// 自己发到群里的红包。
    bool own = false;
    std::string title;
};

NSDictionary *ReceiveRules() {
    return [NSUserDefaults.standardUserDefaults dictionaryForKey:kCQReceiveRulesKey];
}

enum class PacketStage {
    Idle,
    Receiving,
    Opening,
    Done,
};

enum class TransferStage {
    Idle,
    Running,
    Done,
};

struct Attempt {
    Receipt receipt;
    NSString *key = nil;
    uint64_t generation = 0;
    uint64_t epoch = 0;
    int64_t createdMs = 0;
    uint32_t created = 0;
    std::shared_ptr<DisplayStorage> display;
    std::shared_ptr<void> service;
    Subscription subscription;
    PacketStage stage = PacketStage::Idle;
    TransferStage transferStage = TransferStage::Idle;
    std::shared_ptr<void> transferInfo;
    uint32_t serviceRetries = 0;
};

struct TransferInfoObject {
    alignas(16) uint8_t bytes[0x240] = {};
    uint32_t attachOffset = 0;
    uint32_t transactionIDOffset = 0;
    uint32_t transferIDOffset = 0;

    TransferInfoObject(const NativeProfile &profile, const Receipt &receipt)
        : attachOffset(profile.transferAttachOffset),
          transactionIDOffset(profile.transferTransactionIDOffset),
          transferIDOffset(profile.transferTransferIDOffset) {
        if (profile.transferInvalidTimeOffset + sizeof(int32_t) > sizeof(bytes)) {
            return;
        }
        std::memcpy(bytes + profile.transferInvalidTimeOffset,
                    &receipt.invalidTime, sizeof(receipt.invalidTime));
        if (attachOffset + sizeof(std::string) <= sizeof(bytes)) {
            new (bytes + attachOffset) std::string(receipt.attach);
        }
        if (transactionIDOffset + sizeof(std::string) <= sizeof(bytes)) {
            new (bytes + transactionIDOffset) std::string();
        }
        if (transferIDOffset + sizeof(std::string) <= sizeof(bytes)) {
            new (bytes + transferIDOffset) std::string(receipt.transferID);
        }
    }

    TransferInfoObject(const TransferInfoObject &) = delete;
    TransferInfoObject &operator=(const TransferInfoObject &) = delete;

    ~TransferInfoObject() {
        if (attachOffset + sizeof(std::string) <= sizeof(bytes)) {
            reinterpret_cast<std::string *>(bytes + attachOffset)->~basic_string();
        }
        if (transactionIDOffset + sizeof(std::string) <= sizeof(bytes)) {
            reinterpret_cast<std::string *>(bytes + transactionIDOffset)->~basic_string();
        }
        if (transferIDOffset + sizeof(std::string) <= sizeof(bytes)) {
            reinterpret_cast<std::string *>(bytes + transferIDOffset)->~basic_string();
        }
    }
};

NSError *ReceiveError(NSString *message) {
    return [NSError errorWithDomain:@"Chunqing.AutoReceive"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"自动收款错误"}];
}

/// 诊断日志：写入应用临时目录（沙箱内）的 chunqing-autoreceive.log，方便排查自动收款链路。
void AutoLog(const char *format, ...) {
    static std::mutex mutex;
    static NSString *path = nil;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        path = [NSTemporaryDirectory() stringByAppendingPathComponent:@"chunqing-autoreceive.log"];
    });
    std::lock_guard<std::mutex> lock(mutex);
    FILE *file = fopen(path.UTF8String, "a");
    if (!file) return;
    struct timeval now = {};
    gettimeofday(&now, nullptr);
    fprintf(file, "[%lld.%03d] ", static_cast<long long>(now.tv_sec),
            static_cast<int>(now.tv_usec / 1000));
    va_list args;
    va_start(args, format);
    vfprintf(file, format, args);
    va_end(args);
    fputc('\n', file);
    fclose(file);
}

NSString *StringValue(const std::string &value) {
    return [[NSString alloc] initWithBytes:value.data() length:value.size()
                                   encoding:NSUTF8StringEncoding] ?: @"";
}

template <typename T>
bool ReadValue(const void *address, T &value) {
    return CQSafeRead(address, &value, sizeof(value));
}

bool ReadLibcppString(const uint8_t *slot, size_t limit, std::string &out) {
    uint8_t raw[24] = {};
    if (!CQSafeRead(slot, raw, sizeof(raw))) return false;
    CQLibcppStringView view = CQInspectLibcppString(raw);
    if (!view.valid || view.length > limit || (view.length && !view.data)) return false;
    if (view.length == 0) {
        out.clear();
        return true;
    }
    out.resize(view.length);
    if (!CQSafeRead(view.data, out.data(), view.length)) {
        out.clear();
        return false;
    }
    return true;
}

bool FindWeChatImage(ImageInfo &image) {
    for (uint32_t index = 0; index < _dyld_image_count(); ++index) {
        const char *name = _dyld_get_image_name(index);
        if (!name) continue;
        const char *suffix = "/Contents/Resources/wechat.dylib";
        const size_t length = std::strlen(name);
        const size_t suffixLength = std::strlen(suffix);
        if (length < suffixLength ||
            std::strcmp(name + length - suffixLength, suffix) != 0) continue;
        const auto *header =
            reinterpret_cast<const mach_header_64 *>(_dyld_get_image_header(index));
        if (!header || header->magic != MH_MAGIC_64) continue;
        image.slide = static_cast<uintptr_t>(_dyld_get_image_vmaddr_slide(index));
        const uint8_t *cursor = reinterpret_cast<const uint8_t *>(header + 1);
        for (uint32_t commandIndex = 0; commandIndex < header->ncmds; ++commandIndex) {
            const auto *command = reinterpret_cast<const load_command *>(cursor);
            if (command->cmd == LC_SEGMENT_64) {
                const auto *segment = reinterpret_cast<const segment_command_64 *>(command);
                if (std::strncmp(segment->segname, "__TEXT", 16) == 0) {
                    image.textStart = image.slide + static_cast<uintptr_t>(segment->vmaddr);
                    image.textEnd = image.textStart + static_cast<uintptr_t>(segment->vmsize);
                    return image.textStart < image.textEnd;
                }
            }
            if (command->cmdsize < sizeof(load_command)) break;
            cursor += command->cmdsize;
        }
        return false;
    }
    return false;
}

bool InText(const ImageInfo &image, uintptr_t address) {
    return address >= image.textStart && address < image.textEnd;
}

bool VerifyCheck(const ImageInfo &image, const NativeCheck &check) {
    const uintptr_t address = image.slide + check.address;
    if (!InText(image, address)) return false;
    uint32_t actual[3] = {};
    return CQSafeRead(reinterpret_cast<const void *>(address), actual, sizeof(actual)) &&
        std::memcmp(actual, check.words, sizeof(actual)) == 0;
}

const NativeProfile *ProfileForBuild(const char *build) {
    if (!build) return nullptr;
    for (const auto &profile : kNativeProfiles) {
        if (std::strcmp(build, profile.build) == 0) return &profile;
    }
    return nullptr;
}

bool VerifyRuntime(const NativeProfile &profile, ImageInfo &image) {
    if (!FindWeChatImage(image)) return false;
    for (const auto &check : profile.checks) {
        if (check.address == 0) continue;
        if (!VerifyCheck(image, check)) return false;
    }
    uintptr_t descriptorKey = 0;
    const uintptr_t descriptor = image.slide + profile.serviceDescriptor;
    if (!CQSafeRead(reinterpret_cast<const void *>(descriptor + 0x10),
                   &descriptorKey, sizeof(descriptorKey)) ||
        descriptorKey != image.slide + profile.serviceDescriptorKey ||
        !InText(image, descriptorKey)) {
        return false;
    }
    const uintptr_t rttiAddresses[] = {
        profile.rttiBase, profile.rttiReceive, profile.rttiOpen,
        profile.messageVtable, profile.displayVtable,
    };
    for (uintptr_t offset : rttiAddresses) {
        uintptr_t value = 0;
        if (!offset ||
            !CQSafeRead(reinterpret_cast<const void *>(image.slide + offset),
                       &value, sizeof(value)) || value == 0) {
            return false;
        }
    }
    return true;
}

bool PrepareRuntime(const char *build, const CQPatchProfile *patchProfile,
                    NSError **error) {
    const NativeProfile *profile = ProfileForBuild(build);
    if (!profile || !patchProfile) {
        if (error) *error = ReceiveError(@"当前微信构建尚未登记原生后台收款接口");
        return NO;
    }
    ImageInfo image;
    if (!VerifyRuntime(*profile, image)) {
        if (error) *error = ReceiveError(@"原生后台收款接口指纹不一致，已拒绝调用");
        return NO;
    }
    if (profile->transferTask || profile->transferSubscribe) {
        if (!profile->transferTask || !profile->transferSubscribe) {
            if (error) *error = ReceiveError(@"转账任务入口配置不完整，已拒绝调用");
            return NO;
        }
        const uint32_t stringSize = static_cast<uint32_t>(sizeof(std::string));
        const uint32_t objectSize = profile->transferObjectSize;
        if (!objectSize || objectSize > sizeof(TransferInfoObject::bytes) ||
            profile->transferAttachOffset + stringSize > objectSize ||
            profile->transferInvalidTimeOffset + sizeof(int32_t) > objectSize ||
            profile->transferTransactionIDOffset + stringSize > objectSize ||
            profile->transferTransferIDOffset + stringSize > objectSize) {
            if (error) *error = ReceiveError(@"转账对象 ABI 配置无效，已拒绝调用");
            return NO;
        }
    }
    if (!gRuntimePrepared.load(std::memory_order_acquire)) {
        gSlide.store(image.slide, std::memory_order_release);
        gPatchProfile.store(patchProfile, std::memory_order_release);
        gNativeProfile.store(profile, std::memory_order_release);
        gRuntimePrepared.store(true, std::memory_order_release);
    } else if (gNativeProfile.load(std::memory_order_acquire) != profile ||
               gSlide.load(std::memory_order_acquire) != image.slide) {
        if (error) *error = ReceiveError(@"微信进程的原生后台收款配置发生变化");
        return NO;
    }
    return YES;
}

const NativeProfile *ActiveNativeProfile() {
    if (!gRuntimePrepared.load(std::memory_order_acquire)) return nullptr;
    return gNativeProfile.load(std::memory_order_acquire);
}

uintptr_t ActiveSlide() {
    return gSlide.load(std::memory_order_acquire);
}

uintptr_t MethodAt(const void *object, size_t offset) {
    const NativeProfile *profile = ActiveNativeProfile();
    uintptr_t table = 0;
    uintptr_t function = 0;
    if (!profile || !object ||
        !ReadValue(object, table) || !table ||
        !ReadValue(reinterpret_cast<const void *>(table + offset), function) || !function) {
        return 0;
    }
    ImageInfo currentImage;
    if (!FindWeChatImage(currentImage) || !InText(currentImage, function)) return 0;
    return function;
}

void *AppContext() {
    const NativeProfile *profile = ActiveNativeProfile();
    if (!profile) return nullptr;
    using Fn = void *(*)(void);
    auto function = reinterpret_cast<Fn>(ActiveSlide() + profile->appContext);
    return function ? function() : nullptr;
}

bool LooksLikeAccountID(const std::string &value) {
    if (value.size() < 5 || value.size() > 64) return false;
    for (unsigned char character : value) {
        if (!std::isalnum(character) && character != '_' && character != '-') return false;
    }
    return true;
}

/// 扫描上下文内存时用更严格的规则，避免把 "zh_CN"、"x86_64" 之类的
/// 普通字段误当成账号：只认 wxid_ 前缀，或同时含字母和数字的较长串。
bool LooksLikeScannedAccount(const std::string &value) {
    if (!LooksLikeAccountID(value)) return false;
    if (value.rfind("wxid_", 0) == 0) return true;
    if (value.size() < 8) return false;
    bool hasLetter = false;
    bool hasDigit = false;
    for (unsigned char character : value) {
        if (std::isalpha(character)) hasLetter = true;
        if (std::isdigit(character)) hasDigit = true;
    }
    return hasLetter && hasDigit;
}

/// 270692 上 appContext 虚表 +0x28 的实现发生过变化：它不再稳定返回账号
/// 字符串。除了虚表 getter，再只读扫描一次上下文对象里的 std::string 槽位，
/// 找出 wxid/微信号形态的字段。扫描全程只做 vm_read，不调用未知方法。
std::string AccountFromContextFields() {
    void *context = AppContext();
    if (!context) return {};
    uint8_t bytes[0x400] = {};
    if (!CQSafeRead(context, bytes, sizeof(bytes))) return {};
    for (size_t offset = 0; offset + sizeof(std::string) <= sizeof(bytes); offset += 8) {
        std::string candidate;
        if (!ReadLibcppString(bytes + offset, 64, candidate)) continue;
        if (LooksLikeScannedAccount(candidate)) return candidate;
    }
    return {};
}

/// 270692 起 appContext 不再直接暴露当前账号（ctx+0x68 为空）。退回到微信
/// 数据目录：xwechat_files 下当前登录账号的目录刚被写入，取最近修改的那个
/// `<wxid>_<4位后缀>` 目录，去掉后缀就是账号。
std::string AccountFromDisk() {
    static std::mutex cacheMutex;
    static time_t cachedAt = 0;
    static std::string cachedValue;
    {
        std::lock_guard<std::mutex> lock(cacheMutex);
        if (cachedAt && std::time(nullptr) - cachedAt <= 2) return cachedValue;
    }
    std::string result;
    @autoreleasepool {
        NSString *home = NSHomeDirectory();
        if (home.length) {
            NSString *root = [[home stringByAppendingPathComponent:@"Documents"]
                stringByAppendingPathComponent:@"xwechat_files"];
            NSFileManager *manager = [NSFileManager defaultManager];
            NSArray<NSString *> *entries = [manager contentsOfDirectoryAtPath:root error:nil];
            NSDate *bestDate = nil;
            for (NSString *name in entries) {
                if (![name isKindOfClass:NSString.class] || !name.length) continue;
                NSRange underscore = [name rangeOfString:@"_" options:NSBackwardsSearch];
                if (underscore.location == NSNotFound || underscore.location < 5) continue;
                NSString *candidate = [name substringToIndex:underscore.location];
                const std::string value = candidate.UTF8String ?: "";
                if (!LooksLikeScannedAccount(value)) continue;
                NSDictionary *attributes = [manager attributesOfItemAtPath:
                    [root stringByAppendingPathComponent:name] error:nil];
                NSDate *modified = attributes[NSFileModificationDate];
                if (!modified) continue;
                if (!bestDate || [modified compare:bestDate] == NSOrderedDescending) {
                    bestDate = modified;
                    result = value;
                }
            }
        }
    }
    {
        std::lock_guard<std::mutex> lock(cacheMutex);
        cachedAt = std::time(nullptr);
        cachedValue = result;
    }
    return result;
}

std::string CurrentAccount() {
    void *context = AppContext();
    if (context) {
        uintptr_t function = MethodAt(context, 0x28);
        if (function) {
            @try {
                const std::string *account =
                    reinterpret_cast<const std::string *(*)(void *)>(function)(context);
                std::string result;
                if (account && ReadLibcppString(reinterpret_cast<const uint8_t *>(account),
                                                256, result) &&
                    LooksLikeScannedAccount(result)) {
                    return result;
                }
            } @catch (id) {
            }
        }
    }
    // 270692 起 appContext 不再暴露当前账号，回退到微信数据目录里最近活跃的账号目录。
    std::string fromDisk = AccountFromDisk();
    if (!fromDisk.empty()) return fromDisk;
    return AccountFromContextFields();
}

std::shared_ptr<void> CurrentService() {
    const NativeProfile *profile = ActiveNativeProfile();
    uintptr_t slide = ActiveSlide();
    void *context = AppContext();
    uintptr_t accountMethod = MethodAt(context, 0x68);
    if (!profile || !context || !accountMethod) return {};
    auto accountCall = reinterpret_cast<SharedRetFn>(accountMethod);
    std::shared_ptr<void> accountContext = accountCall(context);
    if (!accountContext) return {};
    uintptr_t centerMethod = MethodAt(accountContext.get(), 0x30);
    if (!centerMethod) return {};
    auto centerCall = reinterpret_cast<SharedRetFn>(centerMethod);
    std::shared_ptr<void> center = centerCall(accountContext.get());
    if (!center) return {};
    uintptr_t descriptor = slide + profile->serviceDescriptor;
    auto getService = reinterpret_cast<GetServiceFn>(slide + profile->getService);
    std::shared_ptr<void> service = getService(center.get(), &descriptor);
    return service;
}

bool ConvertMessage(const void *message, std::shared_ptr<DisplayStorage> &out) {
    const NativeProfile *profile = ActiveNativeProfile();
    const CQPatchProfile *patch = gPatchProfile.load(std::memory_order_acquire);
    uintptr_t slide = ActiveSlide();
    if (!profile || !patch || !message) return false;
    uintptr_t vtable = 0;
    if (!ReadValue(message, vtable) || vtable != slide + profile->messageVtable) return false;
    auto storage = std::make_shared<DisplayStorage>();
    auto convert = reinterpret_cast<ConvertFn>(slide + profile->messageToDisplay);
    DisplayBytes bytes{};
    @try {
        bytes = convert(message);
    } @catch (id) {
        return false;
    }
    uintptr_t outputVtable = 0;
    std::memcpy(&outputVtable, bytes.bytes, sizeof(outputVtable));
    if (outputVtable != slide + profile->displayVtable) return false;
    std::memcpy(storage->bytes, bytes.bytes, sizeof(bytes.bytes));
    storage->destroy = slide + profile->displayDestroy;
    storage->live = true;
    out = std::move(storage);
    return true;
}

DisplayStorage::~DisplayStorage() {
    if (!live || !destroy) return;
    live = false;
    auto function = reinterpret_cast<DestroyDisplayFn>(destroy);
    function(bytes);
}

bool Fresh(uint32_t created) {
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    return created > 0 && created <= now + 2 && now - created <= kFreshSeconds;
}

bool CopySnapshot(const void *object, MessageSnapshot &out,
                  const char **failure = nullptr) {
    const auto fail = [&](const char *reason) {
        if (failure) *failure = reason;
        return false;
    };
    const NativeProfile *profile = ActiveNativeProfile();
    const CQPatchProfile *patch = gPatchProfile.load(std::memory_order_acquire);
    uintptr_t slide = ActiveSlide();
    if (!profile || !patch || !object) return fail("context");
    uintptr_t vtable = 0;
    if (!ReadValue(object, vtable) || vtable != slide + profile->messageVtable) {
        return fail("vtable");
    }
    const auto *base = reinterpret_cast<const uint8_t *>(object);
    out.generation = gGeneration.load(std::memory_order_acquire);
    out.privatePacketEpoch = gPrivatePackets.epoch.load(std::memory_order_acquire);
    out.groupPacketEpoch = gGroupPackets.epoch.load(std::memory_order_acquire);
    out.privateTransferEpoch = gPrivateTransfers.epoch.load(std::memory_order_acquire);
    out.groupTransferEpoch = gGroupTransfers.epoch.load(std::memory_order_acquire);
    if (!ReadValue(base + patch->messageTypeOffset, out.wireType)) return fail("type");
    if (!ReadValue(base + patch->messageServerIDOffset, out.serverID) ||
        !ReadValue(base + patch->messageCreateTimeSecOffset, out.created) ||
        !out.serverID || !out.created) {
        return fail("ids/time");
    }
    if (out.wireType != 49 && out.wireType != 2000 && out.wireType != 2001 &&
        out.wireType != 419430449 && out.wireType != 436207665 &&
        out.wireType != 469762097) {
        return fail("wire");
    }
    if (!Fresh(out.created)) return fail("stale");
    if (!patch->messageCreateTimeMsOffset ||
        !ReadValue(base + patch->messageCreateTimeMsOffset, out.createdMs) ||
        out.createdMs / 1000 != out.created) {
        out.createdMs = static_cast<int64_t>(out.created) * 1000;
    }
    if (!ReadLibcppString(base + 0x18, 256, out.from) ||
        !ReadLibcppString(base + 0x30, 256, out.to) ||
        !ReadLibcppString(base + 0x48, 256, out.sender) ||
        !ReadLibcppString(base + patch->messageContentOffset, kMaxXMLBytes, out.content)) {
        return fail("strings");
    }
    out.session = out.from;
    if (out.session.empty()) return fail("empty-from");
    if (out.to.empty()) return fail("empty-to");
    if (out.content.empty()) return fail("empty-content");
    if (out.content.find('\0') != std::string::npos) return fail("nul-content");
    return true;
}

NSString *Trim(id value) {
    if (![value isKindOfClass:NSString.class]) return @"";
    return [value stringByTrimmingCharactersInSet:
        [NSCharacterSet whitespaceAndNewlineCharacterSet]];
}

BOOL IsGroupSession(NSString *session) {
    return [session hasSuffix:@"@chatroom"] || [session hasSuffix:@"@im.chatroom"];
}

NSXMLElement *SingleChild(NSXMLElement *element, NSString *name) {
    if (!element) return nil;
    NSArray<NSXMLElement *> *items = [element elementsForName:name];
    return items.count == 1 ? items.firstObject : nil;
}

NSString *Field(NSXMLElement *element, NSString *name) {
    NSXMLElement *child = SingleChild(element, name);
    if (!child) return nil;
    for (NSXMLNode *part in child.children) {
        if (part.kind != NSXMLTextKind) return nil;
    }
    return Trim(child.stringValue);
}

BOOL Digits(NSString *text, NSUInteger minimum, NSUInteger maximum) {
    if (text.length < minimum || text.length > maximum) return NO;
    for (NSUInteger index = 0; index < text.length; ++index) {
        unichar digit = [text characterAtIndex:index];
        if (digit < '0' || digit > '9') return NO;
    }
    return YES;
}

int64_t AmountInCents(NSString *text) {
    if (!text.length || text.length > 32) return 0;
    static NSRegularExpression *money;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        money = [NSRegularExpression regularExpressionWithPattern:
            @"\\A(?:([¥￥]|CNY|RMB)\\h*)?(0|[1-9][0-9]{0,8}|[1-9][0-9]{0,2}(?:,[0-9]{3}){1,2})"
             "(?:\\.([0-9]{1,2}))?\\h*(元)?\\z" options:0 error:nil];
    });
    NSTextCheckingResult *match =
        [money firstMatchInString:text options:0 range:NSMakeRange(0, text.length)];
    if (!match) return 0;
    NSString *whole = [[text substringWithRange:[match rangeAtIndex:2]]
        stringByReplacingOccurrencesOfString:@"," withString:@""];
    NSRange fraction = [match rangeAtIndex:3];
    int64_t cents = whole.longLongValue * 100;
    if (fraction.location != NSNotFound) {
        cents += [text substringWithRange:fraction].integerValue *
            (fraction.length == 1 ? 10 : 1);
    }
    return cents;
}

bool ValidateTree(NSXMLNode *node, NSUInteger depth, NSUInteger &count) {
    if (!node || depth > 20 || ++count > 256) return false;
    if (node.kind == NSXMLTextKind) return true;
    if (node.kind != NSXMLElementKind) return false;
    for (NSXMLNode *child in node.children) {
        if (!ValidateTree(child, depth + 1, count)) return false;
    }
    return true;
}

bool ParseRedPacketURL(NSString *urlString, std::string &sendID) {
    NSURLComponents *url = [NSURLComponents componentsWithString:urlString ?: @""];
    if (![url.scheme isEqualToString:@"wxpay"] ||
        ![url.host isEqualToString:@"c2cbizmessagehandler"] ||
        ![url.path isEqualToString:@"/hongbao/receivehongbao"] ||
        url.user || url.password || url.port || url.fragment ||
        url.queryItems.count == 0 || url.queryItems.count > 16) {
        return false;
    }
    NSMutableDictionary<NSString *, NSString *> *query = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in url.queryItems) {
        if (!item.name.length || !item.value || query[item.name]) return false;
        query[item.name] = item.value;
    }
    NSString *send = query[@"sendid"];
    NSString *channel = query[@"channelid"];
    if (!Digits(send, 1, 256) || !Digits(channel, 1, 8) ||
        ![query[@"msgtype"] isEqualToString:@"1"]) {
        return false;
    }
    sendID = [send UTF8String] ?: "";
    return !sendID.empty();
}

BOOL ParseTransfer(NSXMLElement *packet, const MessageSnapshot &snapshot,
                   NSString *account, NSString *session, NSString *payerName,
                   Receipt &receipt) {
    if ([packet elementsForName:@"newaa"].count ||
        ![Field(packet, @"paysubtype") isEqualToString:@"1"]) return NO;
    NSXMLElement *receiver = SingleChild(packet, @"receiver_username");
    NSXMLElement *payer = SingleChild(packet, @"payer_username");
    NSString *receiverName = Field(packet, @"receiver_username");
    NSString *payerField = Field(packet, @"payer_username");
    if (!receiver || !payer || !payerField ||
        ![receiverName isEqualToString:account] ||
        !payerName.length || (receipt.group && !payerField.length) ||
        (payerField.length && ![payerField isEqualToString:payerName])) return NO;
    NSString *identifier = Field(packet, @"transferid");
    if (!Digits(identifier, 10, 64) || [identifier hasPrefix:@"0"]) return NO;
    NSXMLElement *invalid = SingleChild(packet, @"invalidtime");
    NSXMLElement *begin = SingleChild(packet, @"begintransfertime");
    if (!invalid || !begin) return NO;
    NSString *expiry = Field(packet, @"invalidtime");
    NSString *start = Field(packet, @"begintransfertime");
    const int64_t now = static_cast<int64_t>(std::time(nullptr));
    if (!Digits(expiry, 10, 10) || expiry.longLongValue <= now + 2 ||
        expiry.longLongValue > 0x7fffffffLL ||
        !Digits(start, 10, 10) ||
        std::llabs(start.longLongValue - static_cast<int64_t>(snapshot.created)) > 12) {
        return NO;
    }
    int64_t cents = AmountInCents(Field(packet, @"feedesc"));
    if (!cents) return NO;
    NSString *attach = Field(packet, @"attach");
    if (attach.length > 4096) return NO;
    receipt.kind = ReceiptKind::Transfer;
    receipt.account = [account UTF8String] ?: "";
    receipt.session = [session UTF8String] ?: "";
    receipt.sender = [payerName UTF8String] ?: "";
    receipt.transferID = [identifier UTF8String] ?: "";
    receipt.invalidTime = static_cast<int32_t>(expiry.longLongValue);
    receipt.expiresAt = expiry.longLongValue;
    receipt.beginTime = static_cast<uint32_t>(start.longLongValue);
    receipt.amountCents = cents;
    receipt.attach = attach ? ([attach UTF8String] ?: "") : "";
    return !receipt.transferID.empty();
}

/// own 表示自己发到群里的红包，快照已经换成「群 -> 自己」的方向。
BOOL ParseReceipt(const MessageSnapshot &snapshot, NSString *account, bool own,
                  Receipt &receipt) {
    if (!account.length || snapshot.content.empty() || snapshot.content.size() > kMaxXMLBytes ||
        snapshot.content.find("<wcpayinfo") == std::string::npos) return NO;
    NSString *session = StringValue(snapshot.session);
    NSString *from = StringValue(snapshot.from);
    NSString *to = StringValue(snapshot.to);
    NSString *messageSender = StringValue(snapshot.sender);
    if (!session.length || [session isEqualToString:account] ||
        ![to isEqualToString:account]) return NO;
    const BOOL group = IsGroupSession(session);
    if ([from isEqualToString:account] || (!own && [messageSender isEqualToString:account])) return NO;
    if (own && !group) return NO;
    if (!group && [messageSender length] && ![messageSender isEqualToString:session]) return NO;

    NSString *content = StringValue(snapshot.content);
    if (!content.length || [content containsString:@"\0"] ||
        [content containsString:@"<!DOCTYPE"] || [content containsString:@"<!ENTITY"] ||
        [content containsString:@"<refermsg"]) return NO;
    NSRange prefix = [content rangeOfString:@":\n"];
    NSRange firstAngle = [content rangeOfString:@"<"];
    BOOL hasPrefix = prefix.location != NSNotFound && prefix.location < 128 &&
        (firstAngle.location == NSNotFound || prefix.location < firstAngle.location);
    NSString *actualSender = group ? nil : session;
    if (hasPrefix) {
        actualSender = Trim([content substringToIndex:prefix.location]);
        content = [content substringFromIndex:NSMaxRange(prefix)];
        if (!actualSender.length || (!own && [actualSender isEqualToString:account]) ||
            ([messageSender length] && ![actualSender isEqualToString:messageSender]) ||
            (!group && ![actualSender isEqualToString:session])) {
            return NO;
        }
    } else if (group) {
        actualSender = messageSender;
    }
    if (!actualSender.length || [actualSender isEqualToString:account] != own) {
        return NO;
    }
    NSError *error = nil;
    NSXMLDocument *document = [[NSXMLDocument alloc] initWithXMLString:Trim(content)
        options:NSXMLNodeLoadExternalEntitiesNever error:&error];
    if (error || !document || document.DTD) return NO;
    NSXMLElement *root = document.rootElement;
    if (![root.name isEqualToString:@"msg"]) return NO;
    NSArray<NSXMLElement *> *fromElements = [root elementsForName:@"fromusername"];
    NSArray<NSXMLElement *> *toElements = [root elementsForName:@"tousername"];
    if (fromElements.count > 1 || toElements.count > 1) return NO;
    if (toElements.count == 1 && ![Field(root, @"tousername") isEqualToString:own ? session : account]) {
        return NO;
    }
    if (fromElements.count == 1) {
        NSString *xmlSender = Field(root, @"fromusername");
        if (!xmlSender.length) return NO;
        if (!group) {
            if (![xmlSender isEqualToString:session]) return NO;
        } else if (![xmlSender isEqualToString:actualSender] &&
                   ![xmlSender isEqualToString:session]) {
            return NO;
        }
    }
    NSUInteger count = 0;
    if (!ValidateTree(root, 0, count)) return NO;
    NSXMLElement *app = SingleChild(root, @"appmsg");
    NSXMLElement *packet = SingleChild(app, @"wcpayinfo");
    if (!app || !packet ||
        ([packet elementsForName:@"newaa"].count &&
         ![Field(SingleChild(packet, @"newaa"), @"newaatype") isEqualToString:@"0"])) {
        return NO;
    }
    NSString *inner = Field(app, @"type");
    receipt.group = group;
    receipt.account = [account UTF8String] ?: "";
    receipt.session = [session UTF8String] ?: "";
    receipt.serverID = snapshot.serverID;
    receipt.own = own;
    if ([inner isEqualToString:@"2000"]) {
        if (own) return NO;
        if ((snapshot.wireType != 49 && snapshot.wireType != 2000 &&
             snapshot.wireType != 419430449) ||
            !ParseTransfer(packet, snapshot, account, session, actualSender, receipt)) {
            receipt.kind = ReceiptKind::Invalid;
            return NO;
        }
        receipt.sender = [actualSender UTF8String] ?: "";
        return YES;
    }
    if (![inner isEqualToString:@"2001"] ||
        (snapshot.wireType != 49 && snapshot.wireType != 2001 &&
         snapshot.wireType != 436207665 && snapshot.wireType != 469762097) ||
        [packet elementsForName:@"transferid"].count > 1 ||
        [packet elementsForName:@"redenvelopereceiveamount"].count > 1) {
        return NO;
    }
    NSString *link = Field(packet, @"nativeurl");
    std::string sendID;
    if (!ParseRedPacketURL(link, sendID)) return NO;
    receipt.kind = ReceiptKind::RedPacket;
    receipt.sendID = sendID;
    receipt.sender = [actualSender UTF8String] ?: "";
    return !receipt.sendID.empty() && !receipt.sender.empty();
}

NSData *AccountToken(NSString *account) {
    NSData *bytes = [account dataUsingEncoding:NSUTF8StringEncoding];
    if (!bytes.length || bytes.length > 128) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH] = {};
    CC_SHA256(bytes.bytes, static_cast<CC_LONG>(bytes.length), digest);
    return [NSData dataWithBytes:digest length:sizeof(digest)];
}

BOOL ConstantTimeEqual(NSData *first, NSData *second) {
    if (first.length != CC_SHA256_DIGEST_LENGTH ||
        second.length != CC_SHA256_DIGEST_LENGTH) return NO;
    const uint8_t *left = static_cast<const uint8_t *>(first.bytes);
    const uint8_t *right = static_cast<const uint8_t *>(second.bytes);
    uint8_t difference = 0;
    for (NSUInteger index = 0; index < CC_SHA256_DIGEST_LENGTH; ++index) {
        difference |= left[index] ^ right[index];
    }
    return difference == 0;
}

bool Blocked(const Receipt &receipt) {
    NSString *session = StringValue(receipt.session);
    if (!CQReceiveRulesAllow(ReceiveRules(), session, StringValue(receipt.title),
                              CQRuleMinuteNow())) return true;
    return CQMessageBlockEnabled() && CQMessageBlockIsSessionBlocked(session) &&
        CQMessageBlockTypeIsSelectedForSession(session,
            receipt.kind == ReceiptKind::Transfer
                ? kCQMessageBlockTypeTransfer : kCQMessageBlockTypeRedPacket);
}

int64_t MonotonicSeconds() {
    return std::chrono::duration_cast<std::chrono::seconds>(
        std::chrono::steady_clock::now().time_since_epoch()).count();
}

void PruneSeen() {
    if (!gSeen) return;
    const int64_t now = MonotonicSeconds();
    while (gSeen.count > 0) {
        NSString *oldest = gSeen.firstObject;
        NSNumber *added = oldest ? gSeenTimes[oldest] : nil;
        if (added && now - added.longLongValue < kSeenRetentionSeconds) break;
        if (!oldest) break;
        [gSeen removeObjectAtIndex:0];
        [gSeenTimes removeObjectForKey:oldest];
    }
}

bool Remember(NSString *key) {
    if (!gSeen) {
        gSeen = [NSMutableOrderedSet orderedSet];
        gSeenTimes = [NSMutableDictionary dictionary];
    }
    PruneSeen();
    if ([gSeen containsObject:key]) return false;
    if (gSeen.count >= kMaxSeen) return false;
    [gSeen addObject:key];
    gSeenTimes[key] = @(MonotonicSeconds());
    return true;
}

NSString *SeenKey(const Receipt &receipt) {
    NSString *account = StringValue(receipt.account);
    if (receipt.kind == ReceiptKind::Transfer) {
        return [NSString stringWithFormat:@"t:%@:%@", account, StringValue(receipt.transferID)];
    }
    return [NSString stringWithFormat:@"r:%@:%@", account, StringValue(receipt.sendID)];
}

void SetPacketStatus(const char *status) {
    gPacketStatus = status ? StringValue(status) : nil;
}

void SetTransferStatus(const char *status) {
    gTransferStatus = status ? StringValue(status) : nil;
}

int64_t ConfiguredDelayMilliseconds(void) {
    NSNumber *value = [[NSUserDefaults standardUserDefaults]
        objectForKey:kCQAutoReceiveDelayKey];
    int64_t milliseconds = value ? value.longLongValue : kDefaultDelayMilliseconds;
    if (milliseconds < 0) milliseconds = 0;
    if (milliseconds > kMaximumDelayMilliseconds) milliseconds = kMaximumDelayMilliseconds;
    return milliseconds;
}

/// 把旧版共用的回复文本迁移到红包/转账两个独立键，然后删除旧键。
void MigrateReplyPreferences(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    NSString *legacy = [defaults stringForKey:kCQAutoReceiveLegacyReplyKey];
    if (legacy.length) {
        if ([defaults objectForKey:kCQAutoReceivePacketReplyKey] == nil) {
            [defaults setObject:legacy forKey:kCQAutoReceivePacketReplyKey];
        }
        if ([defaults objectForKey:kCQAutoReceiveTransferReplyKey] == nil) {
            [defaults setObject:legacy forKey:kCQAutoReceiveTransferReplyKey];
        }
        [defaults removeObjectForKey:kCQAutoReceiveLegacyReplyKey];
    }
    if ([defaults objectForKey:kCQAutoReceiveLegacyManualAccountKey]) {
        [defaults removeObjectForKey:kCQAutoReceiveLegacyManualAccountKey];
    }
}

NSString *ReplyDefaultsKey(BOOL transfer) {
    return transfer ? kCQAutoReceiveTransferReplyKey : kCQAutoReceivePacketReplyKey;
}

NSString *ConfiguredReplyText(BOOL transfer) {
    NSString *value = [[NSUserDefaults standardUserDefaults] stringForKey:ReplyDefaultsKey(transfer)];
    if (value == nil) {
        // 未显式设置时兼容旧键（迁移前或刚升级）。
        value = [[NSUserDefaults standardUserDefaults] stringForKey:kCQAutoReceiveLegacyReplyKey];
    }
    return value.length > kMaxReplyBytes ? [value substringToIndex:kMaxReplyBytes] : value;
}

/// 领取成功后在来源会话里发一条文字。自动回复文本为空时不做任何事。
void SendAutoReply(const Receipt &receipt) {
    const bool transfer = receipt.kind == ReceiptKind::Transfer;
    NSString *body = ConfiguredReplyText(transfer);
    if (!body.length) {
        AutoLog("reply skipped kind=%s reason=empty", transfer ? "transfer" : "packet");
        return;
    }
    NSString *session = StringValue(receipt.session);
    if (!session.length) {
        AutoLog("reply skipped kind=%s reason=no-session", transfer ? "transfer" : "packet");
        return;
    }
    AutoLog("reply queued kind=%s session=%s len=%lu", transfer ? "transfer" : "packet",
            session.UTF8String, static_cast<unsigned long>(body.length));
    // 微信发送函数必须在主线程，且只发到来源会话，不群发。
    dispatch_async(dispatch_get_main_queue(), ^{
        @autoreleasepool {
            BOOL sent = CQRecallNotifySendTextToSession(session, body);
            AutoLog("reply result kind=%s sent=%d", transfer ? "transfer" : "packet", sent ? 1 : 0);
        }
    });
}

/// 领取成功后的系统通知与转发。红包金额只在登记过回包字段的构建上有。
void ReportReceived(const Receipt &receipt) {
    NSDictionary *rules = ReceiveRules();
    const bool transfer = receipt.kind == ReceiptKind::Transfer;
    const BOOL notify = [rules[@"notify"] boolValue];
    NSArray<NSString *> *targets = CQRuleList(rules[@"forward"]);
    NSString *session = StringValue(receipt.session);
    NSString *label = CQContactNameDisplay(session);
    NSString *amount = receipt.amountCents > 0
        ? [NSString stringWithFormat:@"%.2f 元", receipt.amountCents / 100.0] : @"";
    CQReceiveHistoryAdd([NSString stringWithFormat:@"%@ %@ %@", transfer ? @"转账" : @"红包",
                                                    label.length ? label : session, amount]);
    if (!notify && targets.count == 0) return;
    NSString *custom = rules[@"template"];
    NSString *body = CQRuleRender(custom.length ? custom : @"已领取{kind} {amount} 来自 {session}", @{
        @"kind": transfer ? @"转账" : @"红包",
        @"amount": amount,
        @"session": label.length ? label : session ?: @"",
        @"title": StringValue(receipt.title) ?: @"",
    });
    dispatch_async(dispatch_get_main_queue(), ^{
        if (targets.count) {
            const BOOL sent = CQRecallNotifySendTextToSession(targets.firstObject, body);
            AutoLog("result forward sent=%d", sent ? 1 : 0);
        }
        if (!notify) return;
        UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
        content.title = @"纯情助手";
        content.body = body;
        [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:
            [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString
                                                 content:content trigger:nil]
                                                            withCompletionHandler:nil];
    });
}

void RetireAttempt(const std::shared_ptr<Attempt> &attempt) {
    if (!attempt) return;
    attempt->receipt.amountCents = 0;
    std::shared_ptr<Attempt> held = attempt;
    gRetiredAttempts.push_back(held);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        auto found = std::find(gRetiredAttempts.begin(), gRetiredAttempts.end(), held);
        if (found != gRetiredAttempts.end()) gRetiredAttempts.erase(found);
    });
}

bool AnyTransfersEnabled() {
    return gPrivateTransfers.enabled.load(std::memory_order_acquire) ||
           gGroupTransfers.enabled.load(std::memory_order_acquire);
}

bool AnyPacketsEnabled() {
    return gPrivatePackets.enabled.load(std::memory_order_acquire) ||
           gGroupPackets.enabled.load(std::memory_order_acquire);
}

const ReceiptGate &GateFor(const Receipt &receipt) {
    if (receipt.kind == ReceiptKind::Transfer) {
        return receipt.group ? gGroupTransfers : gPrivateTransfers;
    }
    return receipt.group ? gGroupPackets : gPrivatePackets;
}

ReceiptQueue &Transfers(bool group) {
    return group ? gGroupQueue : gPrivateQueue;
}

bool ReceiptQueue::contains(NSString *key) const {
    auto matches = [key](const auto &item) {
        return item && [item->key isEqualToString:key];
    };
    return matches(current) || std::any_of(pending.begin(), pending.end(), matches) ||
           std::any_of(waiting.begin(), waiting.end(), matches);
}

void ReceiptQueue::promote() {
    const auto discard = [](const auto &attempt) {
        return !Fresh(attempt->created) ||
               !GateFor(attempt->receipt).accepts(attempt->epoch, attempt->createdMs);
    };
    std::erase_if(pending, discard);
    std::erase_if(waiting, discard);
    while (pending.size() < capacity && !waiting.empty()) {
        pending.push_back(std::move(waiting.front()));
        waiting.pop_front();
    }
}

void ReceiptQueue::enqueue(const std::shared_ptr<Attempt> &attempt) {
    promote();
    PruneSeen();
    NSString *key = attempt->key;
    if (!key || [gSeen containsObject:key] || gSeen.count >= kMaxSeen ||
        gPackets.contains(key) || gPrivateQueue.contains(key) || gGroupQueue.contains(key)) return;
    if (pending.size() < capacity) {
        pending.push_back(attempt);
    } else if (waiting.size() < capacity) {
        waiting.push_back(attempt);
    }
}

bool EnforceConfiguredAccount(const std::string &account);

bool Eligible(const std::shared_ptr<Attempt> &attempt) {
    const NativeProfile *profile = ActiveNativeProfile();
    if (!profile || !attempt || attempt->generation != gGeneration.load(std::memory_order_acquire)) {
        return false;
    }
    const Receipt &receipt = attempt->receipt;
    // 以消息里的接收方与绑定账号哈希为准，不依赖 CurrentAccount 的瞬时结果。
    const bool bound = gBoundAccountToken &&
        ConstantTimeEqual(gBoundAccountToken, AccountToken(StringValue(receipt.account)));
    const bool gate = GateFor(receipt).accepts(attempt->epoch, attempt->createdMs);
    const bool fresh = Fresh(attempt->created);
    const bool notExpired = !receipt.expiresAt || std::time(nullptr) < receipt.expiresAt;
    const bool blocked = Blocked(receipt);
    if (!bound || !gate || !fresh || !notExpired || blocked) {
        AutoLog("eligible reject kind=%s bound=%d gate=%d fresh=%d notExpired=%d blocked=%d",
                receipt.kind == ReceiptKind::Transfer ? "transfer" : "packet",
                bound ? 1 : 0, gate ? 1 : 0, fresh ? 1 : 0, notExpired ? 1 : 0, blocked ? 1 : 0);
        return false;
    }
    return true;
}

void CancelCurrentPacket(const char *status);
void CQAutoReceivePump(void);

void FinishPacket(std::shared_ptr<Attempt> attempt, const char *status) {
    if (!attempt || attempt->stage == PacketStage::Done) return;
    AutoLog("packet finish status=%s", status ? status : "(null)");
    attempt->stage = PacketStage::Done;
    attempt->subscription = {};
    RetireAttempt(attempt);
    SetPacketStatus(status);
    if (gPackets.current == attempt) {
        gPackets.current.reset();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            CQAutoReceivePump();
        });
    }
}

void SchedulePacketTimeout(const std::shared_ptr<Attempt> &attempt,
                           PacketStage expectedStage) {
    std::shared_ptr<Attempt> held = attempt;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kRequestTimeoutSeconds * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        if (gPackets.current == held && held->stage == expectedStage) {
            FinishPacket(held, "请求超时，已跳过且不会重试");
        }
    });
}

void HandlePacketReply(const std::shared_ptr<Attempt> &attempt,
                       const std::shared_ptr<void> &response, bool opening);

void RequestPacket(const std::shared_ptr<Attempt> &attempt, bool opening,
                   const std::string &timing) {
    const NativeProfile *profile = ActiveNativeProfile();
    const uintptr_t slide = ActiveSlide();
    if (!profile || !attempt || !attempt->display || !attempt->service) {
        FinishPacket(attempt, "红包服务不可用，已跳过");
        return;
    }
    try {
        NativeTask task{};
        if (opening) {
            auto open = reinterpret_cast<OpenFn>(slide + profile->openService);
            task = open(attempt->service.get(), attempt->display->bytes, &timing);
        } else {
            auto receive = reinterpret_cast<ReceiveFn>(slide + profile->receiveService);
            task = receive(attempt->service.get(), attempt->display->bytes);
        }
        if (!task.callable) {
            FinishPacket(attempt, "无法创建红包任务，已跳过");
            return;
        }
        SuccessCallback success =
            [attempt, opening](const std::shared_ptr<void> &response) {
                std::shared_ptr<void> held = response;
                std::shared_ptr<Attempt> heldAttempt = attempt;
                dispatch_async(dispatch_get_main_queue(), ^{
                    HandlePacketReply(heldAttempt, held, opening);
                });
            };
        ErrorCallback failure = [attempt, opening] {
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_async(dispatch_get_main_queue(), ^{
                const PacketStage expected =
                    opening ? PacketStage::Opening : PacketStage::Receiving;
                if (gPackets.current == heldAttempt && heldAttempt->stage == expected) {
                    FinishPacket(heldAttempt, "微信返回错误，已跳过且不会重试");
                }
            });
        };
        CompleteCallback complete = [] {};
        static const char functionName[] = "ChunqingAutoReceive";
        static const char fileName[] = "CQAutoReceive.mm";
        SourceLocation location{functionName, fileName, 1, 0, 0};
        auto subscribe = reinterpret_cast<SubscribeFn>(slide + profile->subscribe);
        if (gPackets.current != attempt || !Eligible(attempt) ||
            (!opening && !Remember(attempt->key))) {
            FinishPacket(attempt, "红包状态已变化，已跳过");
            return;
        }
        attempt->subscription = subscribe(&task, &success, &failure, &complete, &location);
        AutoLog("packet request subscribed opening=%d", opening ? 1 : 0);
        SchedulePacketTimeout(attempt, opening ? PacketStage::Opening : PacketStage::Receiving);
    } catch (...) {
        FinishPacket(attempt, "原生红包调用失败，已跳过");
    }
}

void AcquirePacketService(std::shared_ptr<Attempt> attempt) {
    if (!attempt || gPackets.current != attempt || attempt->stage != PacketStage::Idle) return;
    if (!Eligible(attempt)) {
        FinishPacket(attempt, "红包状态已变化，已跳过");
        return;
    }
    std::shared_ptr<void> service;
    try {
        service = CurrentService();
    } catch (...) {
        FinishPacket(attempt, "无法连接红包服务，已跳过");
        return;
    }
    if (service) {
        attempt->service = std::move(service);
        attempt->stage = PacketStage::Receiving;
        RequestPacket(attempt, false, "");
        return;
    }
    if (attempt->serviceRetries >= kMaxServiceRetries) {
        FinishPacket(attempt, "红包服务尚未就绪，已跳过");
        return;
    }
    ++attempt->serviceRetries;
    SetPacketStatus("等待红包服务就绪");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kServiceRetryDelayMilliseconds * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        AcquirePacketService(attempt);
    });
}

void CQAutoReceivePump(void) {
    if (gPackets.current || !AnyPacketsEnabled()) return;
    gPackets.promote();
    if (gPackets.pending.empty()) return;
    auto attempt = gPackets.pending.front();
    gPackets.pending.pop_front();
    gPackets.current = attempt;
    AutoLog("packet pump start session=%s sendID=%s", attempt->receipt.session.c_str(),
            attempt->receipt.sendID.c_str());
    SetPacketStatus("正在后台请求新红包");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kFirstRequestDelayMilliseconds * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        AcquirePacketService(attempt);
    });
}

bool ReadResponseString(const void *result, size_t offset, size_t limit,
                        std::string &out) {
    return ReadLibcppString(static_cast<const uint8_t *>(result) + offset, limit, out);
}

void HandlePacketReply(const std::shared_ptr<Attempt> &attempt,
                       const std::shared_ptr<void> &response, bool opening) {
    @autoreleasepool {
        if (!attempt || attempt->stage == PacketStage::Done) return;
        const PacketStage expected =
            opening ? PacketStage::Opening : PacketStage::Receiving;
        if (attempt->stage != expected || gPackets.current != attempt) return;
        if (!response || !Eligible(attempt)) {
            FinishPacket(attempt, "红包状态已变化，已跳过");
            return;
        }
        const NativeProfile *profile = ActiveNativeProfile();
        if (!profile) {
            FinishPacket(attempt, "红包接口不可用，已跳过");
            return;
        }
        static DynamicCastFn dynamicCast =
            reinterpret_cast<DynamicCastFn>(dlsym(RTLD_DEFAULT, "__dynamic_cast"));
        if (!dynamicCast) {
            FinishPacket(attempt, "微信运行时缺少类型校验，已跳过");
            return;
        }
        void *result = dynamicCast(response.get(),
            reinterpret_cast<void *>(ActiveSlide() + profile->rttiBase),
            reinterpret_cast<void *>(ActiveSlide() +
                (opening ? profile->rttiOpen : profile->rttiReceive)), 0);
        const size_t required = opening ? 0xB8 : 0x148;
        uint8_t first = 0;
        uint8_t last = 0;
        if (!result ||
            !CQSafeRead(result, &first, sizeof(first)) ||
            !CQSafeRead(static_cast<const uint8_t *>(result) + required - 1,
                       &last, sizeof(last))) {
            FinishPacket(attempt, "红包回包不可读，已跳过");
            return;
        }
        int32_t retcode = 0;
        uint8_t isSender = 0;
        int32_t receiveStatus = 0;
        int32_t hbStatus = 0;
        int32_t hbType = 0;
        std::string sendID;
        if (!ReadValue(static_cast<const uint8_t *>(result) + 0x08, retcode) ||
            !ReadValue(static_cast<const uint8_t *>(result) + 0x58, isSender) ||
            !ReadValue(static_cast<const uint8_t *>(result) + 0x78, receiveStatus) ||
            !ReadValue(static_cast<const uint8_t *>(result) + 0x7C, hbStatus) ||
            !ReadValue(static_cast<const uint8_t *>(result) + 0x98, hbType) ||
            !ReadResponseString(result, 0x28, 256, sendID) ||
            sendID != attempt->receipt.sendID) {
            FinishPacket(attempt, "红包回包与当前消息不匹配，已跳过");
            return;
        }
        if (opening) {
            const bool received = retcode == 0 && receiveStatus == 2;
            AutoLog("packet open reply retcode=%d receiveStatus=%d received=%d",
                    retcode, receiveStatus, received ? 1 : 0);
            Receipt receipt = attempt->receipt;
            int32_t amount = 0;
            if (received && profile->openAmountOffset &&
                CQSafeRead(static_cast<const uint8_t *>(result) + profile->openAmountOffset,
                            &amount, sizeof(amount)) && amount > 0) {
                receipt.amountCents = amount;
            }
            FinishPacket(attempt, received ? "已领取红包" : "微信未确认领取，已跳过");
            if (received) {
                if (!receipt.own) SendAutoReply(receipt);
                ReportReceived(receipt);
            }
            return;
        }
        std::string timing;
        const bool valid = retcode == 0 && (!isSender || attempt->receipt.own) && receiveStatus == 0 &&
            (hbStatus == 2 || hbStatus == 3) && (hbType == 0 || hbType == 1 || hbType == 3) &&
            ReadResponseString(result, 0x130, 4096, timing) && !timing.empty();
        if (!valid || !Eligible(attempt)) {
            AutoLog("packet receive reply invalid retcode=%d isSender=%u receiveStatus=%d hbStatus=%d hbType=%d timingLen=%zu",
                    retcode, isSender, receiveStatus, hbStatus, hbType, timing.size());
            FinishPacket(attempt, "红包当前不可领取，已跳过");
            return;
        }
        attempt->stage = PacketStage::Opening;
        attempt->subscription = {};
        SetPacketStatus("正在后台拆开红包");
        RequestPacket(attempt, true, timing);
    }
}

void CancelCurrentPacket(const char *status) {
    if (gPackets.current) {
        auto current = gPackets.current;
        gPackets.current.reset();
        if (current->stage != PacketStage::Done) {
            current->stage = PacketStage::Done;
            current->subscription = {};
            RetireAttempt(current);
            if (status) SetPacketStatus(status);
        }
    }
    gPackets.pending.clear();
    gPackets.waiting.clear();
}

void PumpTransfer(bool group);

void FinishTransfer(std::shared_ptr<Attempt> attempt, const char *status) {
    if (!attempt || attempt->transferStage == TransferStage::Done) return;
    AutoLog("transfer finish status=%s", status ? status : "(null)");
    const bool group = attempt->receipt.group;
    auto &queue = Transfers(group);
    const bool currentGeneration =
        attempt->generation == gGeneration.load(std::memory_order_acquire) &&
        GateFor(attempt->receipt).accepts(attempt->epoch, attempt->createdMs);
    attempt->transferStage = TransferStage::Done;
    attempt->subscription = {};
    RetireAttempt(attempt);
    if (currentGeneration && status) SetTransferStatus(status);
    if (queue.current == attempt) {
        queue.current.reset();
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 50 * NSEC_PER_MSEC),
                       dispatch_get_main_queue(), ^{
            PumpTransfer(group);
        });
    }
}

void ScheduleTransferTimeout(const std::shared_ptr<Attempt> &attempt) {
    std::weak_ptr<Attempt> pending = attempt;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kRequestTimeoutSeconds * NSEC_PER_SEC),
                   dispatch_get_main_queue(), ^{
        auto held = pending.lock();
        if (held && Transfers(held->receipt.group).current == held &&
            held->transferStage == TransferStage::Running) {
            FinishTransfer(held, "转账确认超时，请手动查看且不会重试");
        }
    });
}

bool TransferResponseConfirmed(const NativeProfile &profile,
                               const std::shared_ptr<void> &response) {
    if (!profile.transferResultCgiCodeOffset || !profile.transferResultRetcodeOffset ||
        !response || !response.get()) {
        return false;
    }
    const auto *payload = static_cast<const uint8_t *>(response.get());
    int32_t cgiCode = -1;
    std::string retcode;
    return ReadValue(payload + profile.transferResultCgiCodeOffset, cgiCode) &&
        ReadLibcppString(payload + profile.transferResultRetcodeOffset, 16, retcode) &&
        cgiCode == 0 && retcode == "0";
}

void SubmitTransfer(std::shared_ptr<Attempt> attempt) {
    if (!attempt || Transfers(attempt->receipt.group).current != attempt ||
        attempt->transferStage != TransferStage::Idle) return;
    const NativeProfile *profile = ActiveNativeProfile();
    const uintptr_t slide = ActiveSlide();
    if (!profile || !profile->transferTask || !profile->transferSubscribe) {
        FinishTransfer(attempt, "当前构建不支持后台转账");
        return;
    }
    if (!Eligible(attempt)) {
        FinishTransfer(attempt, "转账状态已变化，已跳过");
        return;
    }
    try {
        attempt->service = CurrentService();
        if (!attempt->service) {
            if (attempt->serviceRetries < kMaxServiceRetries) {
                ++attempt->serviceRetries;
                SetTransferStatus("等待转账服务就绪");
                dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                             kServiceRetryDelayMilliseconds * NSEC_PER_MSEC),
                               dispatch_get_main_queue(), ^{
                    SubmitTransfer(attempt);
                });
                return;
            }
            FinishTransfer(attempt, "转账服务尚未就绪，已跳过");
            return;
        }
        auto info = std::make_shared<TransferInfoObject>(*profile, attempt->receipt);
        attempt->transferInfo = info;
        const auto *input = reinterpret_cast<const std::shared_ptr<void> *>(&info);
        auto makeTask = reinterpret_cast<TransferTaskFn>(slide + profile->transferTask);
        NativeTask task = makeTask(attempt->service.get(), input,
                                   &attempt->receipt.session);
        if (!task.callable) {
            FinishTransfer(attempt, "无法创建转账任务，已跳过");
            return;
        }
        SuccessCallback success = [attempt, profile](const std::shared_ptr<void> &response) {
            const bool confirmed = TransferResponseConfirmed(*profile, response);
            AutoLog("transfer reply confirmed=%d", confirmed ? 1 : 0);
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (Transfers(heldAttempt->receipt.group).current == heldAttempt &&
                    heldAttempt->transferStage == TransferStage::Running) {
                    // FinishTransfer 会清掉金额，先留一份给通知用。
                    const Receipt receipt = heldAttempt->receipt;
                    FinishTransfer(heldAttempt, confirmed
                        ? "已确认收款转账，请以微信结果为准"
                        : "微信未确认收款，请手动查看且不会重试");
                    if (confirmed) {
                        SendAutoReply(receipt);
                        ReportReceived(receipt);
                    }
                }
            });
        };
        ErrorCallback failure = [attempt] {
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_async(dispatch_get_main_queue(), ^{
                if (Transfers(heldAttempt->receipt.group).current == heldAttempt &&
                    heldAttempt->transferStage == TransferStage::Running) {
                    FinishTransfer(heldAttempt, "转账确认失败，请手动查看且不会重试");
                }
            });
        };
        CompleteCallback complete = [attempt] {
            std::shared_ptr<Attempt> heldAttempt = attempt;
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{
                if (Transfers(heldAttempt->receipt.group).current == heldAttempt &&
                    heldAttempt->transferStage == TransferStage::Running) {
                    FinishTransfer(heldAttempt, "转账任务已结束，请手动查看");
                }
            });
        };
        static const char functionName[] = "ChunqingAutoTransfer";
        static const char fileName[] = "CQAutoReceive.mm";
        SourceLocation location{functionName, fileName, 1, 0, 0};
        auto subscribe =
            reinterpret_cast<SubscribeFn>(slide + profile->transferSubscribe);
        if (Transfers(attempt->receipt.group).current != attempt ||
            !Eligible(attempt) || !Remember(attempt->key)) {
            FinishTransfer(attempt, "转账状态已变化，已跳过");
            return;
        }
        attempt->transferStage = TransferStage::Running;
        attempt->subscription =
            subscribe(&task, &success, &failure, &complete, &location);
        ScheduleTransferTimeout(attempt);
    } catch (...) {
        FinishTransfer(attempt, "原生转账任务失败，请手动查看");
    }
}

void PumpTransfer(bool group) {
    auto &queue = Transfers(group);
    if (queue.current || !(group ? gGroupTransfers : gPrivateTransfers).enabled.load()) return;
    queue.promote();
    if (queue.pending.empty()) return;
    auto attempt = queue.pending.front();
    queue.pending.pop_front();
    queue.current = attempt;
    AutoLog("transfer pump start group=%d session=%s transferID=%s", group ? 1 : 0,
            attempt->receipt.session.c_str(), attempt->receipt.transferID.c_str());
    SetTransferStatus("正在后台提交转账确认");
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                 kFirstRequestDelayMilliseconds * NSEC_PER_MSEC),
                   dispatch_get_main_queue(), ^{
        SubmitTransfer(attempt);
    });
}

void CancelTransfers(bool group) {
    auto &queue = Transfers(group);
    queue.pending.clear();
    queue.waiting.clear();
    if (queue.current) FinishTransfer(queue.current, nullptr);
}

void ClearAutoReceivePreferences(void) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    [defaults removeObjectForKey:kCQRedPacketPrivateKey];
    [defaults removeObjectForKey:kCQRedPacketGroupKey];
    [defaults removeObjectForKey:kCQTransferAccountKey];
    [defaults removeObjectForKey:kCQTransferPrivateAccountKey];
    [defaults removeObjectForKey:kCQTransferGroupAccountKey];
}

bool EnforceConfiguredAccount(const std::string &account) {
    if (!gBoundAccountToken) return false;
    // 识别不到账号时不能据此清空用户已保存的配置：保留绑定并继续运行，
    // 由消息里的接收方与绑定值做校验。这修复了「无法识别登录账号」后
    // 开关被强制清空、红包和转账永远不生效的问题。
    if (account.empty()) return true;
    if (ConstantTimeEqual(gBoundAccountToken, AccountToken(StringValue(account)))) return true;
    ClearAutoReceivePreferences();
    CQAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
    return false;
}

void CheckAccountBinding(void) {
    if (gBoundAccountToken) {
        const std::string account = CurrentAccount();
        if (!account.empty() &&
            !ConstantTimeEqual(gBoundAccountToken, AccountToken(StringValue(account)))) {
            // 只记录，不清空偏好：账号识别偶发读不到或读到别的字段时，
            // 不能把用户已经打开的开关抹掉。真正处理消息时按消息接收方
            // 与绑定哈希校验，换号后旧绑定自然匹配不上。
            AutoLog("monitor account mismatch detected=%s (kept prefs)", account.c_str());
        }
    }
    PruneSeen();
}

void StartAccountMonitor(void) {
    if (gAccountTimer) return;
    dispatch_source_t timer =
        dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, dispatch_get_main_queue());
    dispatch_source_set_timer(timer, dispatch_time(DISPATCH_TIME_NOW, NSEC_PER_SEC),
                              NSEC_PER_SEC, NSEC_PER_SEC / 5);
    dispatch_source_set_event_handler(timer, ^{
        CheckAccountBinding();
    });
    gAccountTimer = timer;
    dispatch_resume(timer);
}

void StopAccountMonitor(void) {
    if (!gAccountTimer) return;
    dispatch_source_cancel(gAccountTimer);
    gAccountTimer = nil;
}

/// 红包取祝福语，转账取付款说明。只用于规则过滤和通知。
std::string TitleFromContent(const std::string &xml, ReceiptKind kind) {
    const bool transfer = kind == ReceiptKind::Transfer;
    const std::string tag = transfer ? "pay_memo" : "sendertitle";
    const size_t open = xml.find("<" + tag + ">");
    if (open == std::string::npos) return {};
    const size_t begin = open + tag.size() + 2;
    const size_t end = xml.find("</" + tag + ">", begin);
    if (end == std::string::npos || end - begin > 1024) return {};
    std::string value = xml.substr(begin, end - begin);
    if (value.rfind("<![CDATA[", 0) == 0 && value.size() >= 12) {
        value = value.substr(9, value.size() - 12);
    }
    return value;
}

/// 自己发到群里的消息是「自己 -> 群」，换成与别人发的一样的方向再走同一套流程。
/// 只有打开「领取自己发的群红包」时才会换。
std::shared_ptr<MessageSnapshot> OwnGroupSnapshot(const std::shared_ptr<MessageSnapshot> &snapshot) {
    if (!snapshot || ![ReceiveRules()[@"receiveOwn"] boolValue] || !gBoundAccountToken) return nullptr;
    NSString *from = StringValue(snapshot->from);
    if (!from.length || !IsGroupSession(StringValue(snapshot->to)) ||
        !ConstantTimeEqual(gBoundAccountToken, AccountToken(from))) return nullptr;
    auto copy = std::make_shared<MessageSnapshot>(*snapshot);
    copy->from = copy->session = snapshot->to;
    copy->to = copy->sender = snapshot->from;
    return copy;
}

void HandleSnapshot(const std::shared_ptr<MessageSnapshot> &original,
                    const std::shared_ptr<DisplayStorage> &display) {
    @autoreleasepool {
        const auto ownSnapshot = OwnGroupSnapshot(original);
        const bool own = ownSnapshot != nullptr;
        const auto &snapshot = own ? ownSnapshot : original;
        if (!snapshot || snapshot->generation != gGeneration.load(std::memory_order_acquire) ||
            !ActiveNativeProfile() || !Fresh(snapshot->created)) {
            AutoLog("snapshot reject: stale/gen/profile/fresh created=%u", snapshot ? snapshot->created : 0);
            return;
        }
        if (!AnyPacketsEnabled() && !AnyTransfersEnabled()) {
            AutoLog("snapshot reject: no feature enabled");
            return;
        }
        NSString *toAccount = StringValue(snapshot->to);
        const BOOL boundMatchesTo = gBoundAccountToken && toAccount.length &&
            ConstantTimeEqual(gBoundAccountToken, AccountToken(toAccount));
        if (!boundMatchesTo) {
            AutoLog("snapshot reject: to=%s does not match bound account", toAccount.UTF8String ?: "");
            return;
        }
        std::string account = snapshot->to;
        const std::string detected = CurrentAccount();
        if (!detected.empty() && detected != account) {
            AutoLog("snapshot warn: detected=%s != to=%s", detected.c_str(), account.c_str());
        }
        if (account.empty() || account == snapshot->from || (!own && account == snapshot->sender)) {
            AutoLog("snapshot reject: self message from=%s sender=%s",
                    snapshot->from.c_str(), snapshot->sender.c_str());
            return;
        }
        Receipt receipt;
        BOOL parsed = NO;
        @try {
            parsed = ParseReceipt(*snapshot, StringValue(account), own, receipt);
        } @catch (NSException *exception) {
            AutoLog("snapshot reject: ParseReceipt exception %s",
                    exception.reason.UTF8String ?: "");
            return;
        }
        if (!parsed) {
            AutoLog("snapshot reject: ParseReceipt failed wire=%u from=%s to=%s sender=%s contentLen=%zu head=%.120s",
                    snapshot->wireType, snapshot->from.c_str(), snapshot->to.c_str(),
                    snapshot->sender.c_str(), snapshot->content.size(), snapshot->content.c_str());
            return;
        }
        receipt.title = TitleFromContent(snapshot->content, receipt.kind);
        const bool transfer = receipt.kind == ReceiptKind::Transfer;
        const bool group = receipt.group;
        const uint64_t capturedEpoch = transfer
            ? (group ? snapshot->groupTransferEpoch : snapshot->privateTransferEpoch)
            : (group ? snapshot->groupPacketEpoch : snapshot->privatePacketEpoch);
        const bool accepted = GateFor(receipt).accepts(capturedEpoch, snapshot->createdMs);
        AutoLog("snapshot parsed kind=%s group=%d gate=%d created=%u createdMs=%lld display=%d",
                transfer ? "transfer" : "packet", group ? 1 : 0, accepted ? 1 : 0,
                snapshot->created, static_cast<long long>(snapshot->createdMs),
                display ? 1 : 0);
        if (!accepted ||
            (!transfer && (receipt.kind != ReceiptKind::RedPacket || !display)) ||
            Blocked(receipt)) {
            AutoLog("snapshot reject: gate/display/blocked");
            return;
        }
        auto attempt = std::make_shared<Attempt>();
        attempt->key = SeenKey(receipt);
        attempt->receipt = std::move(receipt);
        attempt->generation = snapshot->generation;
        attempt->epoch = capturedEpoch;
        attempt->created = snapshot->created;
        attempt->createdMs = snapshot->createdMs;
        attempt->display = display;
        // 延迟按用户设置入队。attempt 持有 receipt/display 的共享指针，
        // 跨 dispatch_after 仍然安全；入队和 Pump 都留在主线程。
        const int64_t delay = CQReceiveRulesDelay(
            ReceiveRules(), StringValue(attempt->receipt.session), ConfiguredDelayMilliseconds());
        AutoLog("snapshot enqueue kind=%s session=%s delay=%lld",
                transfer ? "transfer" : "packet", attempt->receipt.session.c_str(),
                static_cast<long long>(delay));
        dispatch_block_t enqueue = ^{
            auto &queue = transfer ? Transfers(group) : gPackets;
            queue.enqueue(attempt);
            if (transfer) PumpTransfer(group);
            else CQAutoReceivePump();
        };
        if (delay > 0) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW,
                                         delay * NSEC_PER_MSEC),
                           dispatch_get_main_queue(), enqueue);
        } else {
            enqueue();
        }
    }
}

// 收到红包或转账就发系统通知（不领取）。和自动收款共用消息终结器的观察点。
std::atomic<bool> gPayAlert{false};
std::mutex gPayAlertSeenLock;
std::deque<uint64_t> gPayAlertSeenOrder;
std::unordered_set<uint64_t> gPayAlertSeen;
constexpr size_t kPayAlertSeenLimit = 500;

bool PayAlertFirstTime(uint64_t serverID) {
    std::lock_guard<std::mutex> lock(gPayAlertSeenLock);
    if (!gPayAlertSeen.insert(serverID).second) return false;
    gPayAlertSeenOrder.push_back(serverID);
    if (gPayAlertSeenOrder.size() > kPayAlertSeenLimit) {
        gPayAlertSeen.erase(gPayAlertSeenOrder.front());
        gPayAlertSeenOrder.pop_front();
    }
    return true;
}

NSString *PayAlertSender(const MessageSnapshot &snapshot) {
    NSString *session = StringValue(snapshot.session);
    NSString *sessionName = CQContactNameDisplay(session);
    if (!sessionName.length) sessionName = session;
    if (!IsGroupSession(session)) return sessionName;
    std::string sender = snapshot.sender;
    if (sender.empty()) {
        const size_t colon = snapshot.content.find(":\n");
        if (colon != std::string::npos && colon < 128) sender = snapshot.content.substr(0, colon);
    }
    if (sender.empty()) return sessionName;
    NSString *senderID = StringValue(sender);
    NSString *senderName = CQContactNameDisplay(senderID);
    return [NSString stringWithFormat:@"%@ · %@", sessionName, senderName.length ? senderName : senderID];
}

void HandlePayAlert(const std::shared_ptr<MessageSnapshot> &snapshot) {
    @autoreleasepool {
        if (!gPayAlert.load(std::memory_order_acquire) || !snapshot) return;
        const std::string account = CurrentAccount();
        if (account.empty() || snapshot->to != account || snapshot->from == account ||
            snapshot->sender == account) {
            return;
        }
        const CQPayAlertKind kind = CQPayAlertClassify(snapshot->content, account);
        if (kind == CQPayAlertKindNone || !PayAlertFirstTime(snapshot->serverID)) return;
        const bool transfer = kind == CQPayAlertKindTransfer;
        NSString *title = StringValue(CQPayAlertField(snapshot->content, transfer ? "pay_memo" : "sendertitle"));
        NSString *amount = transfer ? StringValue(CQPayAlertField(snapshot->content, "feedesc")) : nil;
        NSString *body = CQPayAlertBody(kind, PayAlertSender(*snapshot), title, amount);
        AutoLog("pay alert kind=%s", transfer ? "transfer" : "packet");
        UNMutableNotificationContent *content = [[UNMutableNotificationContent alloc] init];
        content.title = @"纯情助手";
        content.body = body;
        content.sound = UNNotificationSound.defaultSound;
        [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:
            [UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString
                                                 content:content trigger:nil]
                                 withCompletionHandler:nil];
    }
}

void PayAlertObserve(const void *object, uint32_t mode) {
    if (mode != 1 || !object || !ActiveNativeProfile()) return;
    @autoreleasepool {
        try {
            auto snapshot = std::make_shared<MessageSnapshot>();
            if (!CopySnapshot(object, *snapshot)) return;
            if (snapshot->content.find("<wcpayinfo") == std::string::npos) return;
            dispatch_async(dispatch_get_main_queue(), ^{
                HandlePayAlert(snapshot);
            });
        } catch (...) {
            AutoLog("pay alert exception");
        }
    }
}

void PostObserver(const void *object, uint32_t mode) {
    if (gPayAlert.load(std::memory_order_acquire)) PayAlertObserve(object, mode);
    CQAutoReceiveObserveFinalizedObject(object, mode);
}

/// 自动收款或到账提醒任一打开就要观察消息。只在主线程调用。
void UpdatePostObserver() {
    const bool any = gPayAlert.load(std::memory_order_acquire) || gBoundAccountToken != nil;
    CQMessageCaptureSetPostObjectObserver(any ? PostObserver : nullptr);
}

}

void CQAutoReceiveDebugLog(NSString *message) {
    AutoLog("%s", message.UTF8String ?: "");
}

BOOL CQAutoReceiveSupportsProfile(const CQPatchProfile *profile) {
    if (!profile || !profile->buildVersion ||
        !CQMessageCaptureSupportsProfile(profile) ||
        !profile->messageCreateTimeSecOffset || !profile->messageServerIDOffset ||
        !profile->messageTypeOffset || !profile->messageContentOffset) return NO;
    const NativeProfile *native = ProfileForBuild(profile->buildVersion);
    return native && native->receiveService && native->openService &&
        native->messageToDisplay && native->displayDestroy;
}

BOOL CQTransferReceiveSupportsProfile(const CQPatchProfile *profile) {
    if (!CQAutoReceiveSupportsProfile(profile)) return NO;
    const NativeProfile *native = ProfileForBuild(profile->buildVersion);
    return native && native->transferTask != 0 && native->transferSubscribe != 0;
}

BOOL CQAutoReceiveEnabledForKey(NSString *key) {
    if (!CQMessageCaptureIsInstalled() || !ActiveNativeProfile()) return NO;
    if ([key isEqualToString:kCQRedPacketPrivateKey]) return gPrivatePackets.enabled.load();
    if ([key isEqualToString:kCQRedPacketGroupKey]) return gGroupPackets.enabled.load();
    if ([key isEqualToString:kCQTransferPrivateAccountKey]) return gPrivateTransfers.enabled.load();
    if ([key isEqualToString:kCQTransferGroupAccountKey]) return gGroupTransfers.enabled.load();
    return NO;
}

NSData *CQAutoReceiveAccountTokenWithError(NSError **error) {
    if (!NSThread.isMainThread) {
        if (error) *error = ReceiveError(@"账号识别必须在主线程执行");
        return nil;
    }
    NSError *profileError = nil;
    const CQPatchProfile *profile = CQCurrentProcessProfile(&profileError);
    NSError *runtimeError = nil;
    if (!profile || !PrepareRuntime(profile->buildVersion, profile, &runtimeError)) {
        if (error) {
            *error = runtimeError ?: profileError ?:
                ReceiveError(@"当前微信版本不支持自动收款");
        }
        return nil;
    }
    // 领取账号始终取微信当前登录账号，不提供手动填写。
    const std::string account = CurrentAccount();
    if (account.empty()) {
        AutoLog("account detect failed");
        if (error) {
            *error = ReceiveError(@"暂时无法从微信读取登录账号，请确认微信已登录后再试。");
        }
        return nil;
    }
    AutoLog("account detected=%s", account.c_str());
    if (gBoundAccountToken) EnforceConfiguredAccount(account);
    NSData *token = AccountToken(StringValue(account));
    if (!token) {
        if (error) *error = ReceiveError(@"登录账号格式无效");
    }
    return token;
}

NSData *CQAutoReceiveAccountToken(void) {
    return CQAutoReceiveAccountTokenWithError(nil);
}

int64_t CQAutoReceiveDelayMilliseconds(void) {
    return ConfiguredDelayMilliseconds();
}

void CQAutoReceiveSetDelayMilliseconds(int64_t milliseconds) {
    if (milliseconds < 0) milliseconds = 0;
    if (milliseconds > kMaximumDelayMilliseconds) milliseconds = kMaximumDelayMilliseconds;
    [[NSUserDefaults standardUserDefaults] setObject:@(milliseconds)
                                              forKey:kCQAutoReceiveDelayKey];
}

NSString *CQAutoReceiveReplyText(BOOL transfer) {
    return ConfiguredReplyText(transfer);
}

void CQAutoReceiveSetReplyText(NSString *text, BOOL transfer) {
    NSUserDefaults *defaults = [NSUserDefaults standardUserDefaults];
    if (!text.length) {
        [defaults removeObjectForKey:ReplyDefaultsKey(transfer)];
        return;
    }
    NSUInteger replyLength = text.length < kMaxReplyBytes ? text.length : kMaxReplyBytes;
    [defaults setObject:[text substringToIndex:replyLength] forKey:ReplyDefaultsKey(transfer)];
}

NSString *CQAutoReceiveStatusText(BOOL transfer) {
    NSString *status = transfer ? gTransferStatus : gPacketStatus;
    return status.length ? status : nil;
}

BOOL CQAutoReceiveConfigure(const CQPatchProfile *profile,
                             NSData *privatePacketAccount, NSData *groupPacketAccount,
                             NSData *privateTransferAccount,
                             NSData *groupTransferAccount,
                             NSError **error) {
    if (!NSThread.isMainThread) {
        if (error) *error = ReceiveError(@"自动收款配置必须在主线程更新");
        return NO;
    }
    MigrateReplyPreferences();
    static std::string lastSignature;
    static bool offLogged = false;
    NSData *token = privatePacketAccount ?: groupPacketAccount ?: privateTransferAccount ?: groupTransferAccount;
    if (!token) {
        if (!offLogged) {
            AutoLog("configure off");
            offLogged = true;
        }
        lastSignature.clear();
        if (!gBoundAccountToken) {
            UpdatePostObserver();
            return YES;
        }
        StopAccountMonitor();
        gPrivatePackets.set(false, 0);
        gGroupPackets.set(false, 0);
        gPrivateTransfers.set(false, 0);
        gGroupTransfers.set(false, 0);
        gBoundAccountToken = nil;
        UpdatePostObserver();
        gGeneration.fetch_add(1, std::memory_order_acq_rel);
        CancelCurrentPacket(nullptr);
        CancelTransfers(false);
        CancelTransfers(true);
        gPacketStatus = nil;
        gTransferStatus = nil;
        if (gSeen.count) {
            dispatch_after(dispatch_time(DISPATCH_TIME_NOW, kSeenRetentionSeconds * NSEC_PER_SEC),
                           dispatch_get_main_queue(), ^{
                PruneSeen();
            });
        }
        return YES;
    }
    if (!CQAutoReceiveSupportsProfile(profile) ||
        ((privateTransferAccount || groupTransferAccount) && !CQTransferReceiveSupportsProfile(profile))) {
        AutoLog("configure reject: profile=%p supports=%d transferSupports=%d pktPriv=%lu pktGroup=%lu trPriv=%lu trGroup=%lu",
                profile, CQAutoReceiveSupportsProfile(profile) ? 1 : 0,
                CQTransferReceiveSupportsProfile(profile) ? 1 : 0,
                (unsigned long)privatePacketAccount.length, (unsigned long)groupPacketAccount.length,
                (unsigned long)privateTransferAccount.length, (unsigned long)groupTransferAccount.length);
        CQAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
        if (error) *error = ReceiveError(@"当前微信构建不支持原生后台收款");
        return NO;
    }
    if (ActiveNativeProfile() != ProfileForBuild(profile->buildVersion) &&
        !PrepareRuntime(profile->buildVersion, profile, error)) {
        AutoLog("configure reject: prepare runtime failed: %s",
                error && *error ? (*error).localizedDescription.UTF8String : "(null)");
        CQAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
        return NO;
    }
    const std::string account = CurrentAccount();
    const std::string signature = account + "|" +
        (privatePacketAccount ? "P" : "-") + (groupPacketAccount ? "G" : "-") +
        (privateTransferAccount ? "p" : "-") + (groupTransferAccount ? "g" : "-");
    const bool changed = signature != lastSignature;
    if (changed) {
        offLogged = false;
        lastSignature = signature;
        AutoLog("configure account=%s packetPrivate=%d packetGroup=%d transferPrivate=%d transferGroup=%d tokenMatch=%d",
                account.empty() ? "(empty)" : account.c_str(),
                privatePacketAccount ? 1 : 0, groupPacketAccount ? 1 : 0,
                privateTransferAccount ? 1 : 0, groupTransferAccount ? 1 : 0,
                (!account.empty() && token.length == CC_SHA256_DIGEST_LENGTH &&
                 ConstantTimeEqual(token, AccountToken(StringValue(account)))) ? 1 : 0);
    }
    if (token.length != CC_SHA256_DIGEST_LENGTH ||
        (privatePacketAccount && !ConstantTimeEqual(token, privatePacketAccount)) ||
        (groupPacketAccount && !ConstantTimeEqual(token, groupPacketAccount)) ||
        (privateTransferAccount && !ConstantTimeEqual(token, privateTransferAccount)) ||
        (groupTransferAccount && !ConstantTimeEqual(token, groupTransferAccount)) ||
        (!account.empty() && !ConstantTimeEqual(token, AccountToken(StringValue(account))))) {
        AutoLog("configure rejected: token mismatch");
        ClearAutoReceivePreferences();
        CQAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
        if (error) *error = ReceiveError(@"收款设置与当前账号不匹配，已关闭自动收款");
        return NO;
    }
    if (gBoundAccountToken && !ConstantTimeEqual(gBoundAccountToken, token)) {
        CQAutoReceiveConfigure(nullptr, nil, nil, nil, nil, nil);
    }
    if (!gBoundAccountToken) {
        gGeneration.fetch_add(1, std::memory_order_acq_rel);
        gBoundAccountToken = [token copy];
    }
    const int64_t nowMs = std::chrono::duration_cast<std::chrono::milliseconds>(
        std::chrono::system_clock::now().time_since_epoch()).count();
    gPrivatePackets.set(privatePacketAccount != nil, nowMs);
    gGroupPackets.set(groupPacketAccount != nil, nowMs);
    gPrivateTransfers.set(privateTransferAccount != nil, nowMs);
    gGroupTransfers.set(groupTransferAccount != nil, nowMs);
    if (gPackets.current && !GateFor(gPackets.current->receipt).enabled.load()) {
        FinishPacket(gPackets.current, nullptr);
    }
    gPackets.promote();
    if (!privateTransferAccount) CancelTransfers(false);
    if (!groupTransferAccount) CancelTransfers(true);
    UpdatePostObserver();
    StartAccountMonitor();
    if (changed) {
        AutoLog("configure applied pktPriv=%d pktGroup=%d trPriv=%d trGroup=%d capture=%d",
                gPrivatePackets.enabled.load() ? 1 : 0, gGroupPackets.enabled.load() ? 1 : 0,
                gPrivateTransfers.enabled.load() ? 1 : 0, gGroupTransfers.enabled.load() ? 1 : 0,
                CQMessageCaptureIsInstalled() ? 1 : 0);
    }
    CQAutoReceivePump();
    PumpTransfer(false);
    PumpTransfer(true);
    return YES;
}

void CQAutoReceiveObserveFinalizedObject(const void *object, uint32_t mode) {
    if (!object || !ActiveNativeProfile()) return;
    const bool packets = AnyPacketsEnabled();
    const bool transfers = AnyTransfersEnabled();
    if (!packets && !transfers) return;
    if (mode != 1) return;
    @autoreleasepool {
        try {
            const CQPatchProfile *patch = gPatchProfile.load(std::memory_order_acquire);
            uint32_t wire = 0;
            if (patch) {
                ReadValue(static_cast<const uint8_t *>(object) + patch->messageTypeOffset, wire);
            }
            const bool appWire = wire == 49 || wire == 2000 || wire == 2001 ||
                wire == 419430449 || wire == 436207665 || wire == 469762097;
            if (!appWire) return;
            auto snapshot = std::make_shared<MessageSnapshot>();
            const char *reason = nullptr;
            if (!CopySnapshot(object, *snapshot, &reason)) {
                // 启动时会回放大量历史消息，stale 属于正常情况，不写日志。
                if (!reason || std::strcmp(reason, "stale") != 0) {
                    AutoLog("observer reject wire=%u reason=%s", wire, reason ? reason : "?");
                }
                return;
            }
            const bool hasPay = snapshot->content.find("<wcpayinfo") != std::string::npos;
            const bool packetWire = snapshot->wireType == 49 ||
                snapshot->wireType == 2001 ||
                snapshot->wireType == 436207665 ||
                snapshot->wireType == 469762097;
            const bool packetCandidate = packets && packetWire && hasPay &&
                snapshot->content.find("receivehongbao") != std::string::npos;
            const bool transferCandidate = transfers && hasPay &&
                snapshot->content.find("<transferid") != std::string::npos;
            if (!packetCandidate && !transferCandidate) return;
            AutoLog("observer msg wire=%u created=%u from=%s to=%s sender=%s len=%zu hasPay=%d packet=%d transfer=%d",
                    snapshot->wireType, snapshot->created, snapshot->from.c_str(),
                    snapshot->to.c_str(), snapshot->sender.c_str(), snapshot->content.size(),
                    hasPay ? 1 : 0, packetCandidate ? 1 : 0, transferCandidate ? 1 : 0);
            std::shared_ptr<DisplayStorage> display;
            if (packetCandidate) {
                if (!ConvertMessage(object, display)) {
                    AutoLog("observer reject: ConvertMessage failed");
                    return;
                }
            }
            dispatch_async(dispatch_get_main_queue(), ^{
                HandleSnapshot(snapshot, display);
            });
        } catch (...) {
            AutoLog("observer exception");
        }
    }
}

BOOL CQPayAlertConfigure(const CQPatchProfile *profile, BOOL enabled, NSError **error) {
    if (!NSThread.isMainThread) {
        if (error) *error = ReceiveError(@"到账提醒必须在主线程更新");
        return NO;
    }
    if (enabled) {
        if (!CQAutoReceiveSupportsProfile(profile)) {
            if (error) *error = ReceiveError(@"当前微信版本还不支持红包转账提醒");
            enabled = NO;
        } else if (ActiveNativeProfile() != ProfileForBuild(profile->buildVersion) &&
                   !PrepareRuntime(profile->buildVersion, profile, error)) {
            enabled = NO;
        }
    }
    const bool changed = gPayAlert.exchange(enabled, std::memory_order_acq_rel) != static_cast<bool>(enabled);
    if (changed) AutoLog("pay alert enabled=%d", enabled ? 1 : 0);
    UpdatePostObserver();
    return enabled || !error || !*error;
}
