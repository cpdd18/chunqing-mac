#import "CQRevokedStore.h"

#include <deque>
#include <mutex>
#include <unordered_set>

namespace {

NSString *const kKey = @"ChunqingRevokedMessageIDs";

std::mutex gLock;
bool gLoaded = false;
std::deque<uint64_t> gOrder;
std::unordered_set<uint64_t> gIDs;

/// 偏好里存成十进制字符串数组，旧的在前。
void LoadLocked() {
    if (gLoaded) return;
    gLoaded = true;
    NSArray *stored = [NSUserDefaults.standardUserDefaults arrayForKey:kKey];
    for (id item in stored) {
        if (![item isKindOfClass:[NSString class]]) continue;
        const uint64_t value = strtoull([item UTF8String], nullptr, 10);
        if (value == 0 || !gIDs.insert(value).second) continue;
        gOrder.push_back(value);
    }
    while (gOrder.size() > kCQRevokedStoreLimit) {
        gIDs.erase(gOrder.front());
        gOrder.pop_front();
    }
}

void SaveLocked() {
    NSMutableArray *values = [NSMutableArray arrayWithCapacity:gOrder.size()];
    for (uint64_t value : gOrder) [values addObject:[NSString stringWithFormat:@"%llu", value]];
    [NSUserDefaults.standardUserDefaults setObject:values forKey:kKey];
}

}  // namespace

void CQRevokedStoreRemember(uint64_t serverID) {
    if (serverID == 0) return;
    @autoreleasepool {
        std::lock_guard<std::mutex> lock(gLock);
        LoadLocked();
        if (!gIDs.insert(serverID).second) return;
        gOrder.push_back(serverID);
        while (gOrder.size() > kCQRevokedStoreLimit) {
            gIDs.erase(gOrder.front());
            gOrder.pop_front();
        }
        SaveLocked();
    }
}

bool CQRevokedStoreContains(uint64_t serverID) {
    if (serverID == 0) return false;
    @autoreleasepool {
        std::lock_guard<std::mutex> lock(gLock);
        LoadLocked();
        return gIDs.count(serverID) != 0;
    }
}

void CQRevokedStoreReset(void) {
    std::lock_guard<std::mutex> lock(gLock);
    gLoaded = true;
    gOrder.clear();
    gIDs.clear();
    [NSUserDefaults.standardUserDefaults removeObjectForKey:kKey];
}
