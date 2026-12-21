#pragma once

#include <cstddef>
#include <cstdint>
#include <cstring>

struct CQLibcppStringView {
    const char *data = nullptr;
    size_t length = 0;
    bool isLong = false;
    bool valid = false;
};

/// Inspects a libc++ std::string object without calling into it.
/// arm64 macOS libc++ uses the alternate layout.
inline CQLibcppStringView CQInspectLibcppString(const uint8_t *bytes) {
    if (!bytes) return {};
    // Alternate layout:
    //   short: data starts at byte 0 (up to 22 bytes), byte 23 = size | long flag (MSB)
    //   long:  offset 0 = data pointer, offset 8 = size, offset 16 = capacity | long flag
    const int8_t flag = static_cast<int8_t>(bytes[23]);
    if (flag >= 0) {
        const size_t length = static_cast<uint8_t>(flag) & 0x7Fu;
        if (length > 22) return {};
        return {reinterpret_cast<const char *>(bytes), length, false, true};
    }
    const char *data = nullptr;
    uint64_t rawLength = 0;
    memcpy(&data, bytes, sizeof(data));
    memcpy(&rawLength, bytes + 8, sizeof(rawLength));
    const size_t length = static_cast<size_t>(rawLength & 0x7FFFFFFFFFFFFFFFULL);
    if (length > (1ULL << 31) || (length > 0 && !data)) return {};
    return {data, length, true, true};
}
