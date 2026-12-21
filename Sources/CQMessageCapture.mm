#import "CQMessageCapture.h"
#import "CQProcess.h"
#import "CQCodePatch.h"
#import "CQLibcppString.h"

#import <Foundation/Foundation.h>
#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <mach-o/dyld.h>
#import <sys/mman.h>
#import <libkern/OSCacheControl.h>

#include <atomic>
#include <cerrno>
#include <cstring>
#include <map>
#include <mutex>
#include <string>
#include <unistd.h>

// 消息终结器约定：x0 = 消息对象。字段偏移来自构建 profile。
// 入口前 4 条指令可能含 B.cond / CBZ / TBZ 一类 PC 相对跳转，
// 跳板里必须重编码，不能整块拷贝。
constexpr size_t kTrampBytes = 48;
constexpr size_t kMaxCapturedMessages = 8192;

namespace {

std::atomic_bool gInstalled(false);
std::atomic_bool gCaptureActive(false);
std::atomic_bool gCaptureContent(false);
std::atomic<uint64_t> gCaptureGeneration(0);
uint8_t *gEntryAddress = nullptr;
uint8_t gSavedEntry[16] = {};
void *gTrampoline = nullptr;
using FinalizerFn = void (*)(void *, uint32_t);

struct CapturedMessage {
    uint64_t type = 0;
    std::string content;
    uint32_t createTimeSec = 0;
};

std::mutex gMutex;
std::map<uint64_t, CapturedMessage> gCaptured;
uint64_t gCreateTimeSecOffset = 0;
uint64_t gTypeOffset = 0;
uint64_t gServerIDOffset = 0;
uint64_t gContentOffset = 0;

std::atomic<CQMessageCaptureObjectObserver> gObjectObserver{nullptr};
std::atomic<CQMessageCapturePostObjectObserver> gPostObjectObserver{nullptr};

NSError *CaptureError(NSString *message) {
    return [NSError errorWithDomain:@"Chunqing.MessageCapture"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"消息捕获错误"}];
}

bool ReadLibcppStringAt(const void *object, std::string &out) {
    const auto *bytes = reinterpret_cast<const uint8_t *>(object);
    if (!CQIsReadable(bytes, 24)) return false;
    CQLibcppStringView view = CQInspectLibcppString(bytes);
    if (!view.valid || !view.data || view.length > 8192) return false;
    if (view.length == 0) {
        out.clear();
        return true;
    }
    if (!CQIsReadable(view.data, view.length)) return false;
    out.assign(view.data, view.length);
    return true;
}

}  // namespace

extern "C" void CQMessageCapturePostPoint(void *object, uint32_t mode) {
    if (!gInstalled.load(std::memory_order_acquire) || !object) return;
    CQMessageCapturePostObjectObserver observer =
        gPostObjectObserver.load(std::memory_order_acquire);
    if (!observer) return;
    try {
        @try {
            observer(object, mode);
        } @catch (id) {
        }
    } catch (...) {
    }
}

// 捕获点：由裸函数桩在保存全部寄存器后调用，x0 = 消息对象。
// 只做防御性读取与入库，任何异常都不得传播回微信。
extern "C" void CQMessageCaptureCapturePoint(void *object) {
    if (!gInstalled.load(std::memory_order_acquire) ||
        !gCaptureActive.load(std::memory_order_acquire) || !object) return;
    try {
        @try {
            CQMessageCaptureObjectObserver observer = gObjectObserver.load();
            if (observer) observer(object);
            const auto *base = reinterpret_cast<const uint8_t *>(object);
            uint32_t type = 0;
            uint64_t serverID = 0;
            if (gTypeOffset == 0 || gServerIDOffset == 0 ||
                !CQIsReadable(base + gTypeOffset, sizeof(type)) ||
                !CQIsReadable(base + gServerIDOffset, sizeof(serverID))) {
                return;
            }
            memcpy(&type, base + gTypeOffset, sizeof(type));
            memcpy(&serverID, base + gServerIDOffset, sizeof(serverID));
            if (serverID == 0) return;

            const uint64_t generation = gCaptureGeneration.load(std::memory_order_relaxed);
            bool captureContent = gCaptureContent.load(std::memory_order_relaxed);
            std::string content;
            uint32_t createTimeSec = 0;
            if (captureContent) {
                if (gContentOffset != 0 &&
                    CQIsReadable(base + gContentOffset, 24)) {
                    ReadLibcppStringAt(base + gContentOffset, content);
                }
                if (content.size() > 4096) content.resize(4096);
                if (gCreateTimeSecOffset != 0 &&
                    CQIsReadable(base + gCreateTimeSecOffset, sizeof(createTimeSec))) {
                    memcpy(&createTimeSec, base + gCreateTimeSecOffset, sizeof(createTimeSec));
                }
            }

            std::lock_guard<std::mutex> lock(gMutex);
            if (!gCaptureActive.load(std::memory_order_acquire)) return;
            if (captureContent &&
                gCaptureGeneration.load(std::memory_order_relaxed) != generation) {
                captureContent = false;
            }
            if (gCaptured.find(serverID) == gCaptured.end() &&
                gCaptured.size() >= kMaxCapturedMessages) {
                gCaptured.erase(gCaptured.begin());
            }
            CapturedMessage &slot = gCaptured[serverID];
            uint32_t keptTime = slot.createTimeSec;
            slot.type = type;
            // 撤回前同一条消息会再进终结器，这时正文经常已经空了。
            // 空读不能盖掉已经记下的原文，否则提示会丢掉「撤回内容」。
            // 关闭正文捕获时仍清空，避免开关关掉之后继续留着正文。
            if (!captureContent) {
                slot.content.clear();
            } else if (!content.empty()) {
                slot.content = std::move(content);
            }
            slot.createTimeSec = captureContent && createTimeSec != 0 ? createTimeSec : keptTime;
        } @catch (id) {
        }
    } catch (...) {
    }
}

std::atomic<void *> gCaptureTrampolineTarget{nullptr};

extern "C" __attribute__((used, noinline, visibility("hidden"))) void CQMessageCaptureArmHook(
    void *message, uint32_t flag) {
    FinalizerFn original = reinterpret_cast<FinalizerFn>(
        gCaptureTrampolineTarget.load(std::memory_order_acquire));
    if (original) original(message, flag);
    CQMessageCapturePostPoint(message, flag);
}

// 裸函数桩：被入口补丁（ldr x16/br x16）跳入。保存 x0-x18/x29/x30 →
// 调用捕获点（x0 原样作为参数）→ 恢复全部寄存器 → 跳到跳板执行原
// prologue 语义。NZCV 一并保存：入口分支可能依赖调用前的标志位。
__attribute__((naked)) static void CQCaptureStub(void) {
    __asm__ volatile(
        "stp x29, x30, [sp, #-0xB0]!\n"
        "stp x0, x1, [sp, #0x10]\n"
        "stp x2, x3, [sp, #0x20]\n"
        "stp x4, x5, [sp, #0x30]\n"
        "stp x6, x7, [sp, #0x40]\n"
        "stp x8, x9, [sp, #0x50]\n"
        "stp x10, x11, [sp, #0x60]\n"
        "stp x12, x13, [sp, #0x70]\n"
        "stp x14, x15, [sp, #0x80]\n"
        "stp x16, x17, [sp, #0x90]\n"
        "str x18, [sp, #0xA0]\n"
        "mrs x18, nzcv\n"
        "str x18, [sp, #0xA8]\n"
        "bl _CQMessageCaptureCapturePoint\n"
        "ldp x0, x1, [sp, #0x10]\n"
        "ldp x2, x3, [sp, #0x20]\n"
        "ldp x4, x5, [sp, #0x30]\n"
        "ldp x6, x7, [sp, #0x40]\n"
        "ldp x8, x9, [sp, #0x50]\n"
        "ldp x10, x11, [sp, #0x60]\n"
        "ldp x12, x13, [sp, #0x70]\n"
        "ldp x14, x15, [sp, #0x80]\n"
        "ldp x16, x17, [sp, #0x90]\n"
        "ldr x18, [sp, #0xA8]\n"
        "msr nzcv, x18\n"
        "ldr x18, [sp, #0xA0]\n"
        "ldp x29, x30, [sp], #0xB0\n"
        "adrp x16, _CQMessageCaptureArmHook@PAGE\n"
        "add x16, x16, _CQMessageCaptureArmHook@PAGEOFF\n"
        "br x16\n"
    );
}

namespace {

void Put32(uint8_t *out, size_t offset, uint32_t value) {
    memcpy(out + offset, &value, sizeof(value));
}

void Put64(uint8_t *out, size_t offset, uint64_t value) {
    memcpy(out + offset, &value, sizeof(value));
}

constexpr uint32_t kLdrX17Pc8 = 0x58000051u;  // ldr x17, [pc, #8]
constexpr uint32_t kBrX17 = 0xD61F0220u;      // br x17

enum class BranchKind {
    None,
    BCond,
    CompareAndBranch,
    TestAndBranch,
    Unconditional,
};

BranchKind BranchKindOf(uint32_t insn, int *immBits) {
    if ((insn & 0xFF000010u) == 0x54000000u) {
        if (immBits) *immBits = 19;
        return BranchKind::BCond;
    }
    if ((insn & 0x7E000000u) == 0x34000000u) {
        if (immBits) *immBits = 19;
        return BranchKind::CompareAndBranch;
    }
    if ((insn & 0x7E000000u) == 0x36000000u) {
        if (immBits) *immBits = 14;
        return BranchKind::TestAndBranch;
    }
    if ((insn & 0x7C000000u) == 0x14000000u) {
        if (immBits) *immBits = 26;
        return BranchKind::Unconditional;
    }
    return BranchKind::None;
}

bool IsPcRelativeNonBranch(uint32_t insn) {
    if ((insn & 0x1F000000u) == 0x10000000u) return true;  // ADR / ADRP
    return (insn & 0x3B000000u) == 0x18000000u;            // LDR literal
}

bool IsIndirectBranchOrCall(uint32_t insn) {
    if ((insn & 0xFC000000u) == 0x94000000u) return true;
    const uint32_t masked = insn & 0xFFFFFC1Fu;
    return masked == 0xD61F0000u || masked == 0xD63F0000u ||
        masked == 0xD65F0000u;
}

int64_t SignExtend(uint64_t value, int bits) {
    const uint64_t sign = 1ULL << (bits - 1);
    return static_cast<int64_t>((value ^ sign) - sign);
}

uint32_t ReencodeBranch(uint32_t insn, BranchKind kind, int64_t byteOffset) {
    const uint32_t words = static_cast<uint32_t>(byteOffset / 4);
    switch (kind) {
        case BranchKind::BCond:
        case BranchKind::CompareAndBranch:
            return (insn & ~(0x7FFFFu << 5)) | ((words & 0x7FFFFu) << 5);
        case BranchKind::TestAndBranch:
            return (insn & ~(0x3FFFu << 5)) | ((words & 0x3FFFu) << 5);
        case BranchKind::Unconditional:
            return (insn & 0xFC000000u) | (words & 0x03FFFFFFu);
        case BranchKind::None:
            return insn;
    }
    return insn;
}

// 跳板布局（48 字节）：
//   [0x00..0x0C] 原 4 条序言。PC 相对跳转就地重编码，目标指向 [0x20]。
//   [0x10] ldr x17,[pc,#8] / br x17     → 入口补丁之后（原函数继续）
//   [0x18] <continuation runtime address>
//   [0x20] ldr x17,[pc,#8] / br x17     → 原跳转目标（早退或其它分支）
//   [0x28] <branch target>
// messageFinalizerContinuation 是镜像虚拟地址。这里必须换成
// entryAddress 同一基址上的运行时地址，否则 br x17 会跳到未加 slide 的低地址。
BOOL BuildTrampoline(uint64_t entryAddress,
                     const CQPatchProfile *profile,
                     uint8_t *trampolineOut,
                     size_t trampolineCap,
                     NSError **error) {
    if (!profile || !trampolineOut || trampolineCap < kTrampBytes) {
        if (error) *error = CaptureError(@"跳板缓冲区不足");
        return NO;
    }
    uint8_t *t = trampolineOut;
    bool sawBranch = false;
    uint64_t branchTarget = 0;
    for (size_t index = 0; index < 4; ++index) {
        uint32_t insn = profile->messageFinalizerPrologue[index];
        const size_t slot = index * sizeof(uint32_t);
        int immBits = 0;
        BranchKind kind = BranchKindOf(insn, &immBits);
        if (kind == BranchKind::None) {
            if (IsIndirectBranchOrCall(insn) || IsPcRelativeNonBranch(insn)) {
                if (error) *error = CaptureError(@"消息终结器序言含 PC 相对非跳转指令，拒绝安装");
                return NO;
            }
            Put32(t, slot, insn);
            continue;
        }
        if (sawBranch) {
            if (error) *error = CaptureError(@"消息终结器序言含多条跳转，拒绝安装");
            return NO;
        }
        sawBranch = true;
        const uint64_t imm = (insn >> 5) &
            (immBits == 26 ? 0x03FFFFFFULL : (immBits == 14 ? 0x3FFFULL : 0x7FFFFULL));
        branchTarget = entryAddress + slot + static_cast<uint64_t>(SignExtend(imm, immBits) * 4);
        if (branchTarget >= entryAddress && branchTarget < entryAddress + 16) {
            if (error) *error = CaptureError(@"消息终结器序言分支落入入口补丁区，拒绝安装");
            return NO;
        }
        Put32(t, slot, ReencodeBranch(insn, kind, static_cast<int64_t>(0x20 - slot)));
    }
    if (profile->messageFinalizerContinuation < profile->messageFinalizerAddress) {
        if (error) *error = CaptureError(@"消息终结器续点在入口之前");
        return NO;
    }
    // 跳板搬运入口前 4 条指令。续点若落在这 16 字节里面，条件不成立时要落到
    // 跳板已经执行完的指令之后，不能回到其中间。
    uint64_t resumeDelta =
        profile->messageFinalizerContinuation - profile->messageFinalizerAddress;
    if (resumeDelta > 64) {
        if (error) *error = CaptureError(@"消息终结器续点离入口过远");
        return NO;
    }
    if (resumeDelta < 16) resumeDelta = 16;
    Put32(t, 0x10, kLdrX17Pc8);
    Put32(t, 0x14, kBrX17);
    Put64(t, 0x18, entryAddress + resumeDelta);
    Put32(t, 0x20, kLdrX17Pc8);
    Put32(t, 0x24, kBrX17);
    Put64(t, 0x28, branchTarget);
    sys_icache_invalidate(t, kTrampBytes);
    return YES;
}

bool Rel26InRange(uintptr_t from, uintptr_t to) {
    const int64_t delta = static_cast<int64_t>(to) - static_cast<int64_t>(from);
    return (delta & 3) == 0 && delta >= -(1LL << 27) && delta <= (1LL << 27) - 4;
}

void *AllocateNearbyPage(uintptr_t target, size_t page) {
    const uintptr_t window = 0x07f00000ULL;
    const uintptr_t start = target > window ? target - window : 0;
    const uintptr_t limit = target + window;
    mach_vm_address_t address = start;

    auto tryHint = [&](uintptr_t hint) -> void * {
        if (hint < start || hint >= limit) return nullptr;
        void *mapped = mmap(reinterpret_cast<void *>(hint), page,
                            PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (mapped == MAP_FAILED) return nullptr;
        if (Rel26InRange(target, reinterpret_cast<uintptr_t>(mapped))) return mapped;
        munmap(mapped, page);
        return nullptr;
    };

    while (address < limit) {
        mach_vm_address_t region = address;
        mach_vm_size_t regionSize = 0;
        vm_region_basic_info_data_64_t info = {};
        mach_msg_type_number_t infoCount = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t objectName = MACH_PORT_NULL;
        kern_return_t result = mach_vm_region(mach_task_self(), &region, &regionSize,
                                              VM_REGION_BASIC_INFO_64,
                                              reinterpret_cast<vm_region_info_t>(&info),
                                              &infoCount, &objectName);
        if (objectName != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), objectName);
        uintptr_t gapEnd = result == KERN_SUCCESS ? static_cast<uintptr_t>(region) : limit;
        if (gapEnd > limit) gapEnd = limit;
        if (gapEnd > address && gapEnd - address >= page) {
            uintptr_t aligned = (address + page - 1) & ~(static_cast<uintptr_t>(page) - 1);
            uintptr_t last = (gapEnd - page) & ~(static_cast<uintptr_t>(page) - 1);
            if (aligned <= last) {
                uintptr_t desired = target & ~(static_cast<uintptr_t>(page) - 1);
                if (desired < aligned) desired = aligned;
                if (desired > last) desired = last;
                if (void *mapped = tryHint(desired)) return mapped;
            }
        }
        if (result != KERN_SUCCESS) break;
        uintptr_t next = static_cast<uintptr_t>(region + regionSize);
        if (next <= address) break;
        address = next;
    }
    return nullptr;
}

__attribute__((unused)) void *CreateBranchStub(uintptr_t entry, NSError **error) {
    const size_t page = static_cast<size_t>(getpagesize());
    void *memory = AllocateNearbyPage(entry, page);
    if (!memory) {
        if (error) *error = CaptureError(@"无法在消息终结器附近分配分支桩");
        return nullptr;
    }
    uint8_t *stub = static_cast<uint8_t *>(memory);
    Put32(stub, 0, 0x58000050u);
    Put32(stub, 4, 0xD61F0200u);
    Put64(stub, 8, reinterpret_cast<uint64_t>(&CQCaptureStub));
    sys_icache_invalidate(stub, 16);
    if (mprotect(memory, page, PROT_READ | PROT_EXEC) != 0) {
        int savedErrno = errno;
        munmap(memory, page);
        if (error) *error = CaptureError([NSString stringWithFormat:
            @"无法设置分支桩权限: %s", strerror(savedErrno)]);
        return nullptr;
    }
    return memory;
}

}  // namespace

BOOL CQMessageCaptureSupportsProfile(const CQPatchProfile *profile) {
    return profile && profile->messageFinalizerAddress != 0 &&
           profile->messageFinalizerContinuation != 0 &&
           profile->messageServerIDOffset != 0 &&
           profile->messageTypeOffset != 0 && profile->messageContentOffset != 0;
}

BOOL CQMessageCaptureInstall(const CQPatchProfile *profile, NSError **error) {
    if (gInstalled.load()) return YES;
    if (!CQMessageCaptureSupportsProfile(profile)) {
        if (error) *error = CaptureError(@"当前微信构建没有登记消息终结器几何信息");
        return NO;
    }

    uintptr_t slide = 0;
    const bool found = CQFindWeChatSlide(&slide);
    if (!found) {
        if (error) *error = CaptureError(@"wechat.dylib 尚未加载");
        return NO;
    }

    uint8_t *entry = reinterpret_cast<uint8_t *>(slide + profile->messageFinalizerAddress);
    if (!CQIsReadable(entry, sizeof(gSavedEntry)) ||
        memcmp(entry, profile->messageFinalizerPrologue, sizeof(gSavedEntry)) != 0) {
        if (error) *error = CaptureError(@"消息终结器入口字节不匹配，拒绝安装捕获 Hook");
        return NO;
    }

    void *trampoline = mmap(nullptr, kTrampBytes, PROT_READ | PROT_WRITE,
                            MAP_PRIVATE | MAP_ANON, -1, 0);
    if (trampoline == MAP_FAILED) {
        if (error) *error = CaptureError(@"无法分配消息捕获跳板");
        return NO;
    }
    if (!BuildTrampoline(
            reinterpret_cast<uint64_t>(entry), profile,
            static_cast<uint8_t *>(trampoline), kTrampBytes, error)) {
        munmap(trampoline, kTrampBytes);
        return NO;
    }
    if (mprotect(trampoline, kTrampBytes, PROT_READ | PROT_EXEC) != 0) {
        int savedErrno = errno;
        munmap(trampoline, kTrampBytes);
        if (error) *error = CaptureError([NSString stringWithFormat:
            @"无法将消息捕获跳板设为可执行: %s", strerror(savedErrno)]);
        return NO;
    }

    void *previousTrampoline = gCaptureTrampolineTarget.load(std::memory_order_acquire);
    memcpy(gSavedEntry, entry, sizeof(gSavedEntry));
    // 入口前 16 字节直接写入「ldr x17, #8; br x17; <CQCaptureStub>」绝对跳转，
    // 不再依赖在入口附近分配分支桩（wechat.dylib 的地址窗口常被占满，
    // 之前会因此安装失败）。捕获桩会保存寄存器、调用捕获点，再经跳板
    // 重放并修正这 4 条序言。
    uint32_t patchBytes[4] = {};
    patchBytes[0] = 0x58000051u;  // ldr x17, #8
    patchBytes[1] = 0xD61F0220u;  // br x17
    const uint64_t stubAddress = reinterpret_cast<uint64_t>(&CQCaptureStub);
    memcpy(&patchBytes[2], &stubAddress, sizeof(stubAddress));
    gEntryAddress = entry;
    // 跳板地址在补丁生效前发布，进入入口的线程可以直接跳到跳板。
    gTrampoline = trampoline;
    gCaptureTrampolineTarget.store(trampoline, std::memory_order_release);

    if (!CQPatchCodeBytes(entry, patchBytes, sizeof(patchBytes), error)) {
        gEntryAddress = nullptr;
        gTrampoline = previousTrampoline;
        gCaptureTrampolineTarget.store(previousTrampoline, std::memory_order_release);
        if (previousTrampoline == nullptr) munmap(trampoline, kTrampBytes);
        return NO;
    }

    gCreateTimeSecOffset = profile->messageCreateTimeSecOffset;
    gTypeOffset = profile->messageTypeOffset;
    gServerIDOffset = profile->messageServerIDOffset;
    gContentOffset = profile->messageContentOffset;
    gInstalled.store(true);
    return YES;
}

BOOL CQMessageCaptureUninstall(NSError **error) {
    if (!gInstalled.load()) return YES;
    if (gEntryAddress &&
        !CQPatchCodeBytes(gEntryAddress, gSavedEntry, sizeof(gSavedEntry), error)) {
        return NO;
    }
    // 入口已恢复。跳板留在原处：桩里还没读指针的线程仍要能跳回去。
    gInstalled.store(false);
    gEntryAddress = nullptr;
    CQMessageCaptureSetPostObjectObserver(nullptr);
    CQMessageCaptureSetPreCaptureActive(NO);
    return YES;
}

BOOL CQMessageCaptureIsInstalled(void) {
    return gInstalled.load();
}

void CQMessageCaptureSetObjectObserver(CQMessageCaptureObjectObserver observer) {
    gObjectObserver.store(observer);
}

void CQMessageCaptureSetPostObjectObserver(CQMessageCapturePostObjectObserver observer) {
    gPostObjectObserver.store(observer, std::memory_order_release);
}

void CQMessageCaptureSetContentCaptureEnabled(BOOL enabled) {
    if (enabled == YES) {
        gCaptureContent.store(true, std::memory_order_relaxed);
        return;
    }
    gCaptureContent.store(false, std::memory_order_relaxed);
    gCaptureGeneration.fetch_add(1, std::memory_order_relaxed);
    std::lock_guard<std::mutex> lock(gMutex);
    gCaptured.clear();
}

void CQMessageCaptureSetPreCaptureActive(BOOL active) {
    gCaptureActive.store(active == YES, std::memory_order_release);
    if (active != YES) {
        gCaptureContent.store(false, std::memory_order_relaxed);
        gCaptureGeneration.fetch_add(1, std::memory_order_relaxed);
        std::lock_guard<std::mutex> lock(gMutex);
        gCaptured.clear();
    }
}

NSString *CQMessageCaptureContent(uint64_t serverID) {
    if (serverID == 0) return nil;
    std::lock_guard<std::mutex> lock(gMutex);
    auto it = gCaptured.find(serverID);
    if (it == gCaptured.end() || it->second.content.empty()) return nil;
    return [NSString stringWithUTF8String:it->second.content.c_str()] ?: nil;
}

NSUInteger CQMessageCaptureType(uint64_t serverID) {
    if (serverID == 0) return 0;
    std::lock_guard<std::mutex> lock(gMutex);
    auto it = gCaptured.find(serverID);
    return it != gCaptured.end() ? static_cast<NSUInteger>(it->second.type) : 0;
}

uint32_t CQMessageCaptureCreateTime(uint64_t serverID) {
    if (serverID == 0) return 0;
    std::lock_guard<std::mutex> lock(gMutex);
    auto it = gCaptured.find(serverID);
    return it != gCaptured.end() ? it->second.createTimeSec : 0;
}
