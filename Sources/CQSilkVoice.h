#pragma once

#include <cstddef>
#include <cstdint>
#include <cstring>

/// 校验微信语音用的 silk 数据并数出时长（毫秒）。不合格返回 0。
///
/// 布局：1 字节采样率代码（微信编码器写 0–3）+ "#!SILK_V3"，
/// 之后每包是 int16 小端长度 + 负载，每包 20 ms，可选 0xFFFF 结尾。
/// 包长越界说明文件不完整，同样按不合格处理。
inline int CQSilkDurationMs(const void *data, size_t size) {
    static constexpr char kMagic[] = "#!SILK_V3";
    constexpr size_t kMagicBytes = sizeof(kMagic) - 1;
    constexpr int kPacketMs = 20;
    constexpr int kMaxPackets = 10 * 60 * 1000 / kPacketMs;

    const auto *bytes = static_cast<const uint8_t *>(data);
    if (!bytes || size < 1 + kMagicBytes || bytes[0] > 3 ||
        memcmp(bytes + 1, kMagic, kMagicBytes) != 0) {
        return 0;
    }
    size_t offset = 1 + kMagicBytes;
    int packets = 0;
    while (offset < size) {
        if (size - offset < 2) return 0;
        const uint16_t length = static_cast<uint16_t>(bytes[offset] | (bytes[offset + 1] << 8));
        offset += 2;
        if (length == 0xFFFF) return offset == size ? packets * kPacketMs : 0;
        if (length > 0x7FFF || length > size - offset || ++packets > kMaxPackets) return 0;
        offset += length;
    }
    return packets * kPacketMs;
}
