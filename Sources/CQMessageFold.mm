#import "CQMessageFold.h"
#import "CQProcess.h"

#import "CQCodePatch.h"

#import <atomic>
#import <cstring>
#import <mach-o/dyld.h>

namespace {

// 老构建 0x59b350 的 b.ge：字数达到 8 时跳去截成前 7 个字并接上「…更多」。
// 改成 nop 后落到旁边的 mov x21, #-1，按全文排版。
// 270604 改成 csetm x21,lt + b.lt：还要先把 csetm 改成 mov x21, #-1，
// 再把 b.lt 改成跳同一目标的无条件跳转。
constexpr uint32_t kFoldBranch = 0x54000B2Au;
constexpr uint32_t kFoldBranchNop = 0xD503201Fu;
constexpr uint32_t kFoldCsetm = 0xDA9FA3F5u;
constexpr uint32_t kFoldMovMinusOne = 0x92800000u;
constexpr size_t kPatchIndex = 1;
constexpr size_t kWindowCount = 6;
constexpr size_t kMaxSavedWords = 2;

std::atomic_bool gInstalled(false);

struct SavedWord {
    uint8_t *address;
    uint32_t original;
};

SavedWord gSaved[kMaxSavedWords];
size_t gSavedCount = 0;

NSError *CQMessageFoldError(NSString *message) {
    return [NSError errorWithDomain:@"Chunqing.MessageFold"
                               code:1
                           userInfo:@{NSLocalizedDescriptionKey: message ?: @"消息折叠错误"}];
}

NSString *CQHexBytes(const uint8_t *bytes, size_t length) {
    NSMutableString *text = [NSMutableString string];
    for (size_t i = 0; i < length; ++i) [text appendFormat:@"%02x", bytes[i]];
    return text;
}

}  // namespace

BOOL CQMessageFoldSupportsProfile(const CQPatchProfile *profile) {
    return profile && profile->messageFoldGateAddress != 0;
}

BOOL CQMessageFoldInstall(const CQPatchProfile *profile, NSError **error) {
    if (gInstalled.load()) return YES;
    if (!CQMessageFoldSupportsProfile(profile)) {
        if (error) *error = CQMessageFoldError(@"当前微信构建尚未登记禁用消息折叠");
        return NO;
    }

    uintptr_t slide = 0;
    if (!CQFindWeChatSlide(&slide)) {
        if (error) *error = CQMessageFoldError(@"wechat.dylib 尚未加载");
        return NO;
    }

    uint8_t *entry = reinterpret_cast<uint8_t *>(slide + profile->messageFoldGateAddress);
    const size_t length = kWindowCount * sizeof(uint32_t);
    const uint32_t *window = profile->messageFoldGateWindow;
    if (memcmp(entry, window, length) != 0 ||
        (window[kPatchIndex] != kFoldBranch && window[kPatchIndex] != kFoldCsetm)) {
        if (error) {
            *error = CQMessageFoldError([NSString stringWithFormat:
                @"消息折叠入口字节不匹配（当前 %@）", CQHexBytes(entry, length)]);
        }
        return NO;
    }

    if (window[kPatchIndex] == kFoldBranch) {
        uint8_t *site = entry + kPatchIndex * sizeof(uint32_t);
        uint32_t replacement = kFoldBranchNop;
        NSError *patchError = nil;
        if (!CQPatchCodeBytes(site, &replacement, sizeof(replacement), &patchError)) {
            if (error) *error = patchError;
            return NO;
        }
        gSaved[0] = {site, kFoldBranch};
        gSavedCount = 1;
    } else {
        const uint32_t branch = window[2];
        if ((branch & 0xFF000010u) != 0x54000000u) {
            if (error) *error = CQMessageFoldError(@"消息折叠条件跳转格式不认识，拒绝安装");
            return NO;
        }
        // b.cond 的 imm19 是有符号相对字数，符号扩展到 b 的 imm26 后保持同一跳转目标。
        int32_t imm19 = static_cast<int32_t>((branch >> 5) & 0x7FFFFu);
        if (imm19 & 0x40000) imm19 |= ~0x7FFFF;
        uint32_t unconditional = 0x14000000u | (static_cast<uint32_t>(imm19) & 0x3FFFFFFu);
        uint32_t movMinusOne = kFoldMovMinusOne | (window[kPatchIndex] & 31u);

        uint8_t *site = entry + kPatchIndex * sizeof(uint32_t);
        uint8_t *branchSite = entry + 2 * sizeof(uint32_t);
        NSError *patchError = nil;
        if (!CQPatchCodeBytes(site, &movMinusOne, sizeof(movMinusOne), &patchError)) {
            if (error) *error = patchError;
            return NO;
        }
        if (!CQPatchCodeBytes(branchSite, &unconditional, sizeof(unconditional), &patchError)) {
            uint32_t original = window[kPatchIndex];
            CQPatchCodeBytes(site, &original, sizeof(original), nullptr);
            if (error) *error = patchError;
            return NO;
        }
        gSaved[0] = {site, window[kPatchIndex]};
        gSaved[1] = {branchSite, branch};
        gSavedCount = 2;
    }
    gInstalled.store(true);
    return YES;
}

BOOL CQMessageFoldUninstall(NSError **error) {
    if (!gInstalled.load()) return YES;
    for (size_t index = gSavedCount; index > 0; --index) {
        SavedWord &saved = gSaved[index - 1];
        NSError *patchError = nil;
        if (!CQPatchCodeBytes(saved.address, &saved.original,
                               sizeof(saved.original), &patchError)) {
            if (error) *error = patchError;
            return NO;
        }
    }
    gSavedCount = 0;
    gInstalled.store(false);
    return YES;
}

BOOL CQMessageFoldIsInstalled(void) {
    return gInstalled.load();
}
