#import "CQArm64Hook.h"

#import "CQCodePatch.h"

#import <libkern/OSCacheControl.h>
#import <sys/mman.h>

#include <cstring>

namespace {

constexpr size_t kEntryBytes = 16;
constexpr size_t kTrampolineBytes = 32;
constexpr uint32_t kJump[2] = {0x58000050u, 0xD61F0200u};  // ldr x16, #8; br x16

void WriteJump(uint8_t *out, uint64_t target) {
    memcpy(out, kJump, sizeof(kJump));
    memcpy(out + sizeof(kJump), &target, sizeof(target));
}

NSError *HookError(NSString *message) {
    return [NSError errorWithDomain:@"Chunqing.Arm64Hook"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

}  // namespace

BOOL CQArm64HookInstall(CQArm64Hook *hook, void *entry, const uint32_t *expected,
                         size_t count, void *replacement, NSError **error) {
    if (hook->installed) return YES;
    if (!entry || !expected || count < 4 || !replacement) {
        if (error) *error = HookError(@"钩子参数不完整");
        return NO;
    }
    if (memcmp(entry, expected, count * sizeof(uint32_t)) != 0) {
        if (error) *error = HookError(@"入口字节不匹配");
        return NO;
    }

    // 入口固定时跳板内容不变，重装可以沿用。
    if (!hook->trampoline || hook->entry != entry) {
        void *page = mmap(nullptr, kTrampolineBytes, PROT_READ | PROT_WRITE,
                          MAP_ANON | MAP_PRIVATE, -1, 0);
        if (page == MAP_FAILED) {
            if (error) *error = HookError(@"无法分配跳板");
            return NO;
        }
        memcpy(page, entry, kEntryBytes);
        WriteJump(static_cast<uint8_t *>(page) + kEntryBytes,
                  reinterpret_cast<uint64_t>(entry) + kEntryBytes);
        sys_icache_invalidate(page, kTrampolineBytes);
        if (mprotect(page, kTrampolineBytes, PROT_READ | PROT_EXEC) != 0) {
            munmap(page, kTrampolineBytes);
            if (error) *error = HookError(@"无法将跳板设为可执行");
            return NO;
        }
        memcpy(hook->saved, entry, kEntryBytes);
        hook->entry = static_cast<uint8_t *>(entry);
        hook->trampoline = page;
    }

    uint8_t patch[kEntryBytes];
    WriteJump(patch, reinterpret_cast<uint64_t>(replacement));
    if (!CQPatchCodeBytes(entry, patch, sizeof(patch), error)) return NO;
    hook->installed = YES;
    return YES;
}

BOOL CQArm64HookUninstall(CQArm64Hook *hook, NSError **error) {
    if (!hook->installed) return YES;
    if (!CQPatchCodeBytes(hook->entry, hook->saved, sizeof(hook->saved), error)) return NO;
    hook->installed = NO;
    return YES;
}
