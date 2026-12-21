#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

/// arm64 函数入口钩子：搬走入口前 4 条指令，入口改成 ldr x16/br x16 跳到替换函数。
///
/// 调用方必须保证这 4 条指令与 PC 无关（没有 adrp / bl / 条件跳转）。
/// 卸载后跳板保留映射：可能还有线程停在里面，重装时直接复用。
struct CQArm64Hook {
    uint8_t *entry = nullptr;
    uint8_t saved[16] = {};
    void *trampoline = nullptr;
    BOOL installed = NO;

    template <typename Function>
    Function original() const {
        return reinterpret_cast<Function>(trampoline);
    }
};

/// 先核对 expected 的 count 条指令，一致才写入。
BOOL CQArm64HookInstall(CQArm64Hook *hook,
                         void *entry,
                         const uint32_t *expected,
                         size_t count,
                         void *replacement,
                         NSError **error);

/// 恢复原入口。没装过时返回 YES。
BOOL CQArm64HookUninstall(CQArm64Hook *hook, NSError **error);

NS_ASSUME_NONNULL_END
