#import <Foundation/Foundation.h>

/// 各功能共用的进程内查询：已加载的 wechat.dylib、安全读内存。
/// 已加载的 wechat.dylib 的 Mach-O 头；没加载时返回空。slide 可以传空。
const void *CQFindLoadedWeChatDylib(uintptr_t *slide);

static inline bool CQFindWeChatSlide(uintptr_t *slide) {
    return CQFindLoadedWeChatDylib(slide) != nullptr;
}

/// 没加载时返回 0。
static inline uintptr_t CQCurrentWeChatSlide(void) {
    uintptr_t slide = 0;
    CQFindLoadedWeChatDylib(&slide);
    return slide;
}

/// 整段都已映射且可读。
bool CQIsReadable(const void *address, size_t length);

/// 由内核拷贝，地址无效时返回 false 而不是崩溃。
bool CQSafeRead(const void *address, void *out, size_t length);
