#import "CQProcess.h"

#import <mach/mach.h>
#import <mach/mach_vm.h>
#import <mach-o/dyld.h>

#include <cstring>

const void *CQFindLoadedWeChatDylib(uintptr_t *slide) {
    static const char kSuffix[] = "/Contents/Resources/wechat.dylib";
    constexpr size_t kLength = sizeof(kSuffix) - 1;
    for (uint32_t index = 0; index < _dyld_image_count(); ++index) {
        const char *name = _dyld_get_image_name(index);
        const size_t length = name ? strlen(name) : 0;
        if (length < kLength || memcmp(name + length - kLength, kSuffix, kLength) != 0) continue;
        if (slide) *slide = static_cast<uintptr_t>(_dyld_get_image_vmaddr_slide(index));
        return _dyld_get_image_header(index);
    }
    return nullptr;
}

bool CQIsReadable(const void *address, size_t length) {
    if (!address || length == 0) return false;
    uintptr_t current = reinterpret_cast<uintptr_t>(address);
    const uintptr_t end = current + length;
    if (end < current) return false;
    while (current < end) {
        mach_vm_address_t region = current;
        mach_vm_size_t size = 0;
        vm_region_basic_info_data_64_t info = {};
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t object = MACH_PORT_NULL;
        const kern_return_t result = mach_vm_region(
            mach_task_self(), &region, &size, VM_REGION_BASIC_INFO_64,
            reinterpret_cast<vm_region_info_t>(&info), &count, &object);
        if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
        if (result != KERN_SUCCESS || size == 0 || region > current ||
            (info.protection & VM_PROT_READ) == 0) return false;
        const uintptr_t next = static_cast<uintptr_t>(region + size);
        if (next <= current) return false;
        current = next;
    }
    return true;
}

bool CQSafeRead(const void *address, void *out, size_t length) {
    if (!address || !out || length == 0) return false;
    vm_size_t copied = 0;
    return vm_read_overwrite(mach_task_self(), reinterpret_cast<vm_address_t>(address), length,
                             reinterpret_cast<vm_address_t>(out), &copied) == KERN_SUCCESS &&
           copied == length;
}
