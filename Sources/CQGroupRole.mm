#import "CQGroupRole.h"

#import "CQArm64Hook.h"
#import "CQLibcppString.h"
#import "CQRevokedStore.h"

#include <algorithm>
#include <atomic>
#include <chrono>
#include <cstring>
#include <iterator>
#include <mutex>
#include <pthread.h>
#include <unordered_map>

namespace {

// 名字回调：+0x8 消息格子，+0x10 发言人 ID。
constexpr size_t kRequestCell = 0x8;
constexpr size_t kRequestSender = 0x10;
// 消息格子 +0x258 指向消息，消息 +0x120 起依次是群 ID、自己、发言人。
constexpr size_t kCellMessage = 0x258;
constexpr size_t kMessageRoom = 0x120 + 0x10;
constexpr size_t kMessageSender = 0x120 + 0x40;
constexpr size_t kMessageServerID = 0x120 + 0x90;
// 群资料对象。
constexpr size_t kRoomID = 0x8;
constexpr size_t kRoomOwner = 0x20;
constexpr size_t kRoomMembers = 0x50 + 0x8;
constexpr size_t kRoomMemberCount = 0x50 + 0x10;
constexpr size_t kMemberID = 0x8;
constexpr size_t kMemberFlag = 0x20;
constexpr int kMaxMembers = 10000;
constexpr auto kCacheLifetime = std::chrono::seconds(60);
// 消息行控件 +0x258 是当前消息。
constexpr size_t kRowMessage = 0x258;
// Qt::WA_StyledBackground：不打开的话行不画样式表里的背景。
constexpr int kStyledBackground = 93;
constexpr size_t kMaxTintedRows = 5000;
// Qt 5 内部：QObject +0x8 是 d 指针，QWidgetPrivate +0x58 是 extra，extra +0x48 是样式表。
constexpr size_t kObjectPrivate = 0x8;
constexpr size_t kWidgetExtra = 0x58;
constexpr size_t kExtraStyleSheet = 0x48;

struct SharedPtr {
    void *ptr = nullptr;
    void *control = nullptr;
    ~SharedPtr() {}
};

/// 微信写名字时只读这两个字符串（0x519ac0）。
struct NameData {
    std::string name;
    std::string extra;
};

using NameFn = void (*)(void *, void *);
using CreateFn = void *(*)(void *, void *, void *, void *, void *, void *, void *, void *);
using DestroyFn = void *(*)(void *);
using RoomInfoFn = SharedPtr (*)(void *, const std::string *);
using LayoutFn = void *(*)(void *, void *, void *, void *, void *, void *, void *, void *);
using FromLatin1Fn = void *(*)(const char *, int);
using SetStringFn = void (*)(void *, void **);
using SetAttributeFn = void (*)(void *, int, bool);
using DeallocateFn = void (*)(void *, size_t, size_t);
/// QString 只有一个数据指针；带空析构让它经 x8 返回，和微信的调用方式一致。
struct QStringResult {
    void *data = nullptr;
    ~QStringResult() {}
};
using ObjectNameFn = QStringResult (*)(const void *);

struct CachedRoom {
    CQGroupRoleRoom room;
    std::chrono::steady_clock::time_point loadedAt;
};

CQArm64Hook gNameHook, gCreateHook, gDestroyHook, gRoomInfoHook, gLayoutHook;
const CQGroupRoleSites *gSites = nullptr;
uintptr_t gSlide = 0;
std::atomic<void *> gStorage{nullptr};
std::atomic<bool> gShowRoles{false}, gShowRecall{false}, gShowTint{false};
std::atomic<uint32_t> gTintColor{CQGroupRoleDefaultTintColor};
// 只在主线程用：上过色的行、当时那条消息的服务器 ID 和颜色。
struct TintedRow {
    uint64_t serverID = 0;
    uint32_t color = 0;
};
std::unordered_map<void *, TintedRow> gTintedRows;
bool gInTint = false;
std::mutex gRoomsLock;
std::unordered_map<std::string, CachedRoom> gRooms;

std::string_view View(const void *address) {
    if (!address) return {};
    const CQLibcppStringView value = CQInspectLibcppString(static_cast<const uint8_t *>(address));
    if (!value.valid || value.length > 4096) return {};
    return {value.data, value.length};
}

template <typename T>
T Read(const void *base, size_t offset) {
    T value;
    memcpy(&value, static_cast<const uint8_t *>(base) + offset, sizeof(value));
    return value;
}

bool IsGroup(std::string_view id) {
    constexpr std::string_view kSuffix = "@chatroom";
    return id.size() > kSuffix.size() && id.size() < 64 &&
           id.compare(id.size() - kSuffix.size(), kSuffix.size(), kSuffix) == 0;
}

void Release(SharedPtr &value) {
    void *control = value.control;
    value = {};
    if (!control || !gSlide || !gSites) return;
    auto *shared = reinterpret_cast<std::atomic<long> *>(control) + 1;
    if (shared->fetch_sub(1, std::memory_order_acq_rel) != 0) return;
    void *vtable = *static_cast<void **>(control);
    if (!vtable) return;
    auto destroy = *reinterpret_cast<void (**)(void *)>(static_cast<char *>(vtable) + 16);
    if (destroy) destroy(control);
    reinterpret_cast<void (*)(void *)>(gSlide + gSites->releaseWeak)(control);
}

void ForgetRooms() {
    std::lock_guard<std::mutex> lock(gRoomsLock);
    gRooms.clear();
}

void *StorageCreate(void *self, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) {
    void *result = gCreateHook.original<CreateFn>()(self, a1, a2, a3, a4, a5, a6, a7);
    gStorage.store(self, std::memory_order_release);
    ForgetRooms();
    return result;
}

void *StorageDestroy(void *self) {
    void *expected = self;
    if (gStorage.compare_exchange_strong(expected, nullptr)) ForgetRooms();
    return gDestroyHook.original<DestroyFn>()(self);
}

/// 打开群资料时微信自己也会读，顺便记下存储对象，开关打开后不重启也能用。
SharedPtr RoomInfo(void *storage, const std::string *room) {
    if (storage) gStorage.store(storage, std::memory_order_release);
    return gRoomInfoHook.original<RoomInfoFn>()(storage, room);
}

bool LoadRoom(const std::string &roomID, CQGroupRoleRoom &room) {
    void *storage = gStorage.load(std::memory_order_acquire);
    if (!storage || !gSites) return false;
    if (Read<uintptr_t>(storage, 0) != gSlide + gSites->storageVtable) return false;
    SharedPtr object = gRoomInfoHook.original<RoomInfoFn>()(storage, &roomID);
    const bool ok = object.ptr && CQGroupRoleParseRoom(object.ptr, roomID, room);
    Release(object);
    return ok;
}

CQGroupRoleKind RoleIn(const std::string &roomID, std::string_view member) {
    const auto now = std::chrono::steady_clock::now();
    {
        std::lock_guard<std::mutex> lock(gRoomsLock);
        auto found = gRooms.find(roomID);
        if (found != gRooms.end() && now - found->second.loadedAt < kCacheLifetime) {
            return CQGroupRoleOf(member, found->second.room);
        }
    }
    CQGroupRoleRoom room;
    if (!LoadRoom(roomID, room)) return CQGroupRoleKindNone;
    const CQGroupRoleKind kind = CQGroupRoleOf(member, room);
    std::lock_guard<std::mutex> lock(gRoomsLock);
    gRooms[roomID] = {std::move(room), now};
    return kind;
}

struct Decoration {
    CQGroupRoleKind kind = CQGroupRoleKindNone;
    bool revoked = false;
};

/// 只在能从消息格子读到同一个发言人时才加标识，读不准就原样显示。
Decoration DecorationFor(const void *request) {
    Decoration result;
    const bool roles = gShowRoles.load(std::memory_order_relaxed);
    const bool recall = gShowRecall.load(std::memory_order_relaxed);
    if (!request || (!roles && !recall)) return result;
    const std::string_view sender = View(static_cast<const uint8_t *>(request) + kRequestSender);
    const void *cell = Read<const void *>(request, kRequestCell);
    if (sender.empty() || !cell) return result;
    const void *message = Read<const void *>(cell, kCellMessage);
    if (!message) return result;
    const std::string_view room = View(static_cast<const uint8_t *>(message) + kMessageRoom);
    const std::string_view author = View(static_cast<const uint8_t *>(message) + kMessageSender);
    if (author != sender || !IsGroup(room)) return result;
    if (recall) result.revoked = CQRevokedStoreContains(Read<uint64_t>(message, kMessageServerID));
    if (roles) result.kind = RoleIn(std::string(room), sender);
    return result;
}

void SenderName(void *request, void *data) {
    const NameFn original = gNameHook.original<NameFn>();
    const Decoration decoration = data ? DecorationFor(request) : Decoration{};
    if (decoration.kind == CQGroupRoleKindNone && !decoration.revoked) return original(request, data);
    const uint8_t *source = static_cast<const uint8_t *>(data);
    NameData copy{CQGroupRoleDecorate(View(source), decoration.kind, decoration.revoked),
                  std::string(View(source + 0x18))};
    original(request, &copy);
}

template <typename Fn>
Fn Qt(const CQCodeSite &site) {
    return reinterpret_cast<Fn>(gSlide + site.address);
}

/// 和微信一样释放 QString 数据：-1 是常量不用管，0 是不共享直接释放，否则减到 0 再释放。
void ReleaseString(void *data) {
    if (!data) return;
    auto *ref = static_cast<std::atomic<int> *>(data);
    const int count = ref->load(std::memory_order_relaxed);
    if (count == -1) return;
    if (count != 0 && ref->fetch_sub(1, std::memory_order_acq_rel) != 1) return;
    Qt<DeallocateFn>(gSites->qtDeallocate)(data, 2, 8);
}

void SetString(const CQCodeSite &setter, void *object, const char *text) {
    void *value = Qt<FromLatin1Fn>(gSites->qtFromLatin1)(text, static_cast<int>(strlen(text)));
    Qt<SetStringFn>(setter)(object, &value);
    ReleaseString(value);
}

int StringLength(const void *data) {
    return data ? Read<int>(data, 4) : 0;
}

/// 行的名字（只认 ASCII）。没有名字就起成我们的。读不懂时返回空串。
std::string RowName(void *row) {
    QStringResult name = Qt<ObjectNameFn>(gSites->qtObjectName)(row);
    std::string result;
    const int length = StringLength(name.data);
    if (length > 0 && length < 128) {
        const auto offset = Read<intptr_t>(name.data, 0x10);
        const auto *chars = reinterpret_cast<const char16_t *>(static_cast<const uint8_t *>(name.data) + offset);
        for (int index = 0; index < length; ++index) {
            if (chars[index] > 0x7f) {
                result.clear();
                break;
            }
            result.push_back(static_cast<char>(chars[index]));
        }
    }
    ReleaseString(name.data);
    if (length == 0) {
        SetString(gSites->qtSetObjectName, row, CQGroupRoleTintName);
        result = CQGroupRoleTintName;
    }
    return result;
}

/// 行自己有没有样式表。插件上过色的行不算。
bool HasOwnStyle(const void *row) {
    const void *data = Read<const void *>(row, kObjectPrivate);
    const void *extra = data ? Read<const void *>(data, kWidgetExtra) : nullptr;
    return extra && StringLength(Read<const void *>(extra, kExtraStyleSheet)) > 0;
}

void UpdateTint(void *row) {
    const auto found = gTintedRows.find(row);
    const uint32_t color = gTintColor.load(std::memory_order_relaxed);
    // 颜色改过的行当作换了消息，重新上色。
    uint64_t tinted = found == gTintedRows.end() ? 0 : found->second.serverID;
    if (tinted && found->second.color != color) tinted = ~tinted;
    const void *message = Read<const void *>(row, kRowMessage);
    const uint64_t serverID = message ? Read<uint64_t>(message, kMessageServerID) : 0;
    const bool enabled = gShowTint.load(std::memory_order_relaxed);
    const bool revoked = enabled && serverID && CQRevokedStoreContains(serverID);
    switch (CQGroupRoleTintActionFor(enabled, serverID, revoked, tinted)) {
        case CQGroupRoleTintActionKeep:
            return;
        case CQGroupRoleTintActionClear:
            SetString(gSites->qtSetStyleSheet, row, "");
            gTintedRows.erase(row);
            return;
        case CQGroupRoleTintActionApply: {
            if (!tinted && HasOwnStyle(row)) return;
            const std::string style = CQGroupRoleTintStyle(RowName(row));
            if (style.empty()) return;
            if (gTintedRows.size() >= kMaxTintedRows) gTintedRows.clear();
            Qt<SetAttributeFn>(gSites->qtSetAttribute)(row, kStyledBackground, true);
            SetString(gSites->qtSetStyleSheet, row, style.c_str());
            gTintedRows[row] = {serverID, color};
            return;
        }
    }
}

void *RowLayout(void *row, void *a1, void *a2, void *a3, void *a4, void *a5, void *a6, void *a7) {
    void *result = gLayoutHook.original<LayoutFn>()(row, a1, a2, a3, a4, a5, a6, a7);
    if (row && !gInTint && pthread_main_np()) {
        gInTint = true;
        UpdateTint(row);
        gInTint = false;
    }
    return result;
}

bool SiteMatches(const CQCodeSite &site, uintptr_t slide) {
    return memcmp(reinterpret_cast<const void *>(slide + site.address), site.words, sizeof(site.words)) == 0;
}

NSError *RoleError(NSString *message) {
    return [NSError errorWithDomain:@"Chunqing.GroupRole" code:1
                           userInfo:@{NSLocalizedDescriptionKey: message}];
}

}  // namespace

CQGroupRoleKind CQGroupRoleOf(std::string_view member, const CQGroupRoleRoom &room) {
    if (member.empty()) return CQGroupRoleKindNone;
    if (member == room.owner) return CQGroupRoleKindOwner;
    const bool admin = std::any_of(room.admins.begin(), room.admins.end(),
                                   [&](const std::string &id) { return id == member; });
    return admin ? CQGroupRoleKindAdmin : CQGroupRoleKindNone;
}

std::string CQGroupRoleDecorate(std::string_view name, CQGroupRoleKind kind, bool revoked) {
    std::string result(name);
    if (kind == CQGroupRoleKindOwner) result += " · 群主";
    if (kind == CQGroupRoleKindAdmin) result += " · 管理员";
    if (revoked) result += " · 已撤回";
    return result;
}

const char CQGroupRoleTintName[] = "ChunqingRecalled";
std::string CQGroupRoleTintStyle(std::string_view rowName) {
    if (rowName.empty()) return {};
    for (const char ch : rowName) {
        const bool plain = (ch >= 'a' && ch <= 'z') || (ch >= 'A' && ch <= 'Z') || (ch >= '0' && ch <= '9') || ch == '_';
        if (!plain) return {};
    }
    const uint32_t color = gTintColor.load(std::memory_order_relaxed);
    char rgba[64];
    snprintf(rgba, sizeof(rgba), "rgba(%u, %u, %u, %.2f)", (color >> 24) & 0xff, (color >> 16) & 0xff,
             (color >> 8) & 0xff, (color & 0xff) / 255.0);
    return "QWidget#" + std::string(rowName) + " { background-color: " + rgba + "; }";
}

NSString *const kCQRecallTintColorKey = @"ChunqingRecallTintColor";

void CQGroupRoleSetTintColor(uint32_t rgba) {
    gTintColor.store(rgba ? rgba : CQGroupRoleDefaultTintColor);
}

uint32_t CQGroupRoleTintColor(void) {
    return gTintColor.load();
}

uint32_t CQGroupRoleParseTintColor(NSString *text) {
    NSString *hex = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    if ([hex hasPrefix:@"#"]) hex = [hex substringFromIndex:1];
    if (hex.length != 6 && hex.length != 8) return 0;
    unsigned long long value = 0;
    NSScanner *scanner = [NSScanner scannerWithString:hex];
    if (![scanner scanHexLongLong:&value] || !scanner.isAtEnd) return 0;
    if (hex.length == 6) value = (value << 8) | (CQGroupRoleDefaultTintColor & 0xff);
    return static_cast<uint32_t>(value) ?: 0;
}

void CQGroupRoleSetOptions(bool roles, bool recallMark, bool recallTint) {
    gShowRoles.store(roles);
    gShowRecall.store(recallMark);
    gShowTint.store(recallTint);
}

CQGroupRoleTintAction CQGroupRoleTintActionFor(bool enabled, uint64_t serverID, bool revoked, uint64_t tintedID) {
    if (enabled && serverID && revoked) {
        return tintedID == serverID ? CQGroupRoleTintActionKeep : CQGroupRoleTintActionApply;
    }
    return tintedID ? CQGroupRoleTintActionClear : CQGroupRoleTintActionKeep;
}

bool CQGroupRoleParseRoom(const void *object, std::string_view roomID, CQGroupRoleRoom &room) {
    room = {};
    if (!object || View(static_cast<const uint8_t *>(object) + kRoomID) != roomID) return false;
    room.owner = std::string(View(static_cast<const uint8_t *>(object) + kRoomOwner));
    const void *block = Read<const void *>(object, kRoomMembers);
    const int count = Read<int>(object, kRoomMemberCount);
    if (!block || count <= 0 || count > kMaxMembers) return true;
    const int stored = Read<int>(block, 0);
    const int usable = std::min(count, stored);
    for (int index = 0; index < usable; ++index) {
        const void *member = Read<const void *>(block, 8 + 8 * static_cast<size_t>(index));
        if (!member) continue;
        if ((Read<uint32_t>(member, kMemberFlag) & CQGroupRoleAdminFlag) == 0) continue;
        const uintptr_t tagged = Read<uintptr_t>(member, kMemberID);
        const std::string_view id = View(reinterpret_cast<const void *>(tagged & ~uintptr_t(3)));
        if (!id.empty()) room.admins.emplace_back(id);
    }
    return true;
}

BOOL CQGroupRoleInstall(const CQGroupRoleSites *sites, uintptr_t slide, NSError **error) {
    if (!sites) {
        if (error) *error = RoleError(@"当前微信版本还不支持群主管理员标识和撤回标记");
        return NO;
    }
    if (CQGroupRoleIsInstalled()) return YES;
    if (memcmp(reinterpret_cast<void *>(slide + sites->releaseWeak), sites->releaseWeakWords,
               sizeof(sites->releaseWeakWords)) != 0) {
        if (error) *error = RoleError(@"群资料释放入口与登记的不一致");
        return NO;
    }
    for (const CQCodeSite *site : {&sites->qtFromLatin1, &sites->qtObjectName, &sites->qtSetObjectName,
                                   &sites->qtSetStyleSheet, &sites->qtSetAttribute, &sites->qtDeallocate}) {
        if (!SiteMatches(*site, slide)) {
            if (error) *error = RoleError(@"撤回底色用到的 Qt 函数与登记的不一致");
            return NO;
        }
    }
    gSites = sites;
    gSlide = slide;
    auto install = [&](CQArm64Hook *hook, const CQCodeSite &site, void *replacement) {
        return CQArm64HookInstall(hook, reinterpret_cast<void *>(slide + site.address), site.words,
                                   std::size(site.words), replacement, error);
    };
    if (install(&gCreateHook, sites->storageCreate, reinterpret_cast<void *>(&StorageCreate)) &&
        install(&gDestroyHook, sites->storageDestroy, reinterpret_cast<void *>(&StorageDestroy)) &&
        install(&gRoomInfoHook, sites->roomInfo, reinterpret_cast<void *>(&RoomInfo)) &&
        install(&gNameHook, sites->senderName, reinterpret_cast<void *>(&SenderName)) &&
        install(&gLayoutHook, sites->rowLayout, reinterpret_cast<void *>(&RowLayout))) {
        return YES;
    }
    CQGroupRoleUninstall(nil);
    return NO;
}

BOOL CQGroupRoleUninstall(NSError **error) {
    BOOL ok = YES;
    for (CQArm64Hook *hook : {&gLayoutHook, &gNameHook, &gRoomInfoHook, &gDestroyHook, &gCreateHook}) {
        ok = CQArm64HookUninstall(hook, error) && ok;
    }
    gStorage.store(nullptr);
    ForgetRooms();
    if (pthread_main_np()) gTintedRows.clear();
    return ok;
}

BOOL CQGroupRoleIsInstalled(void) {
    return gNameHook.installed && gRoomInfoHook.installed && gDestroyHook.installed && gCreateHook.installed &&
           gLayoutHook.installed;
}
