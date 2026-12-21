// Offline only. Fake native functions stand in for wechat.dylib: this checks the
// plugin's own logic and calling conventions, not WeChat's behaviour.
#import "../Sources/CQFavoriteVoice.mm"
#undef NDEBUG
#include <cassert>
#include <stdexcept>
#include <thread>
#include <vector>

static std::string Silk(int packets, bool terminator = false) {
    std::string out("\x02#!SILK_V3", 10);
    for (int i = 0; i < packets; ++i) out += std::string("\x03\x00" "abc", 5);
    if (terminator) out += "\xFF\xFF";
    return out;
}
static int SilkMs(const std::string &s) { return CQSilkDurationMs(s.data(), s.size()); }

static void TestSilk() {
    assert(SilkMs(Silk(50)) == 1000 && SilkMs(Silk(50, true)) == 1000);
    assert(SilkMs(Silk(0)) == 0 && SilkMs("") == 0);
    assert(SilkMs("#!AMR\nxxxxxxxxxxx") == 0);
    assert(SilkMs(Silk(3).substr(1)) == 0);              // no rate byte
    assert(SilkMs(Silk(3) + "\x01") == 0);               // half a length
    assert(SilkMs(Silk(3) + std::string("\x09\x00z", 3)) == 0);  // truncated packet
    assert(SilkMs(Silk(3, true) + "x") == 0);            // data after terminator
}

struct FakeVoice {
    const uintptr_t *vtable;
    uint8_t pad0[0x90 - 8];
    std::string session;
    uint8_t pad1[0xE4 - 0xA8];
    uint32_t type, subtype;
    uint8_t pad2[0x5A8 - 0xEC];
    std::string silk;
    int duration;
    int pad3;
    VoiceExtra extra;
};
static_assert(offsetof(FakeVoice, session) == kMessageSessionOffset);
static_assert(offsetof(FakeVoice, type) == kMessageTypeOffset);
static_assert(offsetof(FakeVoice, silk) == kMessageSilkOffset);
static_assert(offsetof(FakeVoice, duration) == kMessageDurationOffset);
static_assert(offsetof(FakeVoice, extra) == kMessageExtraOffset && sizeof(FakeVoice) == 0x5F8);

static uintptr_t fakeVtable[kVtableHeaderWords + kVtableSlots];
static uintptr_t otherVtable[kVtableHeaderWords + kVtableSlots];
static bool wrongClass;
static int baseClones, originals;
static std::string localPath, alternatePath, storedVoice, downloadedVoice;
static bool storeMissing, downloadThrows;
static std::atomic_int downloads{0}, copies{0}, launches{0};
static dispatch_semaphore_t holdLaunch;

static MessagePtr FakeMakeVoice(void *, const std::string *session, const std::string *silk,
                                const int *duration, const void *extra) {
    auto voice = std::make_shared<FakeVoice>();
    voice->vtable = (wrongClass ? otherVtable : fakeVtable) + kVtableHeaderWords;
    voice->session = *session;
    voice->silk = *silk;
    voice->duration = *duration;
    voice->extra = *static_cast<const VoiceExtra *>(extra);
    return voice;
}
static MessagePtr FakeBaseClone(void *) { ++baseClones; return std::make_shared<FakeVoice>(); }
static void *FakeFirst(void *item) { return Field<void *>(item, 0x10); }
static std::string FakeLocal(void *, int a, int b) { assert(a == 1 && b == 0); return localPath; }
static std::string FakeAlternate(void *, int a) { assert(a == 1); return alternatePath; }

static std::shared_ptr<void> FakeContext() { return std::make_shared<int>(1); }
static std::shared_ptr<void> FakeDatabase(void *parent) {
    assert(*static_cast<int *>(parent) == 1);
    return std::make_shared<int>(2);
}
static std::shared_ptr<void> FakeStore(void *parent) {
    assert(*static_cast<int *>(parent) == 2);
    return storeMissing ? nullptr : std::make_shared<int>(3);
}
static std::string FakeBytes(void *store, const std::string *dataID) {
    assert(*static_cast<int *>(store) == 3 && *dataID == "voice-id");
    return storedVoice;
}
static std::shared_ptr<void> FakeDownload(void *store, void *item, int, void *, void **progress) {
    assert(*static_cast<int *>(store) == 3 && item && progress && !*progress);
    ++downloads;
    return std::make_shared<int>(4);
}
static void FakeAwait(Promise *promise) {
    assert(*static_cast<int *>(promise->state.get()) == 4 && promise->unknown10 == 0);
    if (downloadThrows) throw std::runtime_error("expired");
    storedVoice = downloadedVoice;
}
static void *FakeApplication() { static int application; return &application; }
static std::shared_ptr<void> FakeScope(void *application) {
    assert(application == FakeApplication());
    return std::shared_ptr<void>(calloc(1, 64), [](void *scope) { free(scope); });
}
static std::shared_ptr<void> FakeReadyScope(void *application) {
    auto scope = FakeScope(application);
    Field<void *>(scope.get(), kScopeExecutorOffset) = application;
    return scope;
}
static MessagePtr FakeLaunch(void *, const CodeLocation *location, std::function<void()> *body, int flag) {
    assert(location->line > 0 && flag == 1);
    ++launches;
    std::thread([body = std::move(*body), hold = holdLaunch] {
        if (hold) dispatch_semaphore_wait(hold, DISPATCH_TIME_FOREVER);
        body();
    }).detach();
    return nullptr;
}
static void *FakeCopy(void *to, const void *from) {
    ++copies;
    auto *source = const_cast<void *>(from);
    new (static_cast<uint8_t *>(to) + kDataItemIDOffset) std::string(Field<std::string>(source, kDataItemIDOffset));
    return to;
}
static void *FakeDestroy(void *item) {
    using std::string;
    Field<string>(item, kDataItemIDOffset).~string();
    --copies;
    return item;
}

__attribute__((noinline)) static intptr_t FakeConvert(void *item, MessagePtr *out) {
    // Big frame and several callee-saved registers: the entry is plain prologue.
    volatile uint8_t frame[512] = {};
    std::vector<int> keep(3, Field<int32_t>(item, kFavoriteTypeOffset));
    frame[7] = static_cast<uint8_t>(keep[1]);
    ++originals;
    out->reset();
    return 5 + frame[8];
}

static void Write(const std::string &path, const std::string &data) {
    assert([[NSData dataWithBytes:data.data() length:data.size()] writeToFile:@(path.c_str()) atomically:YES]);
}

static MessagePtr CallSlot(const MessagePtr &message) {
    const uintptr_t *vtable = Field<const uintptr_t *>(message.get(), 0);
    return reinterpret_cast<CloneFn>(vtable[kVtableCloneSlot])(message.get());
}

static void TestConversion() {
    for (size_t i = 0; i < std::size(fakeVtable); ++i) fakeVtable[i] = 0x1000 + i;
    gNative = {FakeFirst, FakeLocal, FakeAlternate, FakeMakeVoice, FakeBaseClone,
               reinterpret_cast<uintptr_t>(fakeVtable + kVtableHeaderWords),
               FakeContext, FakeDatabase, FakeStore, FakeBytes, FakeDownload, FakeAwait,
               FakeApplication, FakeReadyScope, FakeLaunch, FakeCopy, FakeDestroy};
    PrepareVtable();
    for (size_t i = 0; i < std::size(fakeVtable); ++i) {
        assert((gVoiceVtable[i] == fakeVtable[i]) == (i != kVtableHeaderWords + kVtableCloneSlot));
    }

    // Hook a real function, so trampoline and patching are exercised too.
    uint32_t words[4];
    void *entry = reinterpret_cast<void *>(&FakeConvert);
    memcpy(words, entry, sizeof(words));
    NSError *error = nil;
    uint32_t bad[4] = {1, 2, 3, 4};
    assert(!CQArm64HookInstall(&gItemHook, entry, bad, 4, reinterpret_cast<void *>(&ConvertItem), &error));
    assert(!memcmp(words, entry, sizeof(words)));
    if (!CQArm64HookInstall(&gItemHook, entry, words, 4, reinterpret_cast<void *>(&ConvertItem), &error)) {
        fprintf(stderr, "hook: %s\n", error.localizedDescription.UTF8String);
        abort();
    }
    ConvertFn volatile convert = &FakeConvert;

    const std::string dir = NSTemporaryDirectory().fileSystemRepresentation;
    const std::string good = dir + "/cq-voice.silk", amr = dir + "/cq-voice.amr", longer = dir + "/cq-long.silk";
    Write(good, Silk(100));
    Write(amr, "#!AMR\nnot silk");
    Write(longer, Silk(61 * 50 + 1));

    alignas(16) uint8_t data[0x5D8] = {}, item[0x7D0] = {};
    Field<int32_t>(data, kFavoriteTypeOffset) = kFavoriteTypeVoice;
    Field<int32_t>(item, kFavoriteTypeOffset) = kFavoriteTypeVoice;
    new (data + kDataItemIDOffset) std::string("voice-id");
    Field<void *>(item, 0x10) = data;

    // Converted through the alternate path when the first one is missing.
    MessagePtr message;
    localPath = dir + "/cq-missing";
    alternatePath = good;
    assert(convert(item, &message) == 0 && message && originals == 0);
    auto *voice = static_cast<FakeVoice *>(message.get());
    assert(voice->type == kMessageTypeVoice && voice->silk == Silk(100) && voice->duration == 2000);
    assert(voice->extra.format == 4 && voice->session.empty());

    // Each recipient gets a full, independent copy, and copies can be cloned again.
    voice->subtype = 7;
    MessagePtr copy = CallSlot(CallSlot(message));
    auto *cloned = static_cast<FakeVoice *>(copy.get());
    assert(cloned != voice && cloned->silk == voice->silk && cloned->duration == 2000);
    assert(cloned->type == kMessageTypeVoice && cloned->subtype == 7 && baseClones == 0);

    // Every refusal falls back to WeChat's own converter and its error code.
    int expected = 0;
    auto refused = [&] {
        MessagePtr out;
        return convert(item, &out) == 5 && !out && originals == ++expected;
    };
    localPath = amr; assert(refused());
    localPath = longer; assert(refused());
    localPath = alternatePath = ""; assert(refused());
    // No file on disk: read the favorites store, and download when it has nothing.
    assert(launches > 0 && downloads > 0);
    auto accepted = [&](int durationMs) {
        MessagePtr out;
        assert(convert(item, &out) == 0 && originals == expected);
        return static_cast<FakeVoice *>(out.get())->duration == durationMs;
    };
    downloads = 0;
    storedVoice = Silk(50); assert(accepted(1000) && downloads == 0);
    storedVoice = ""; downloadedVoice = Silk(100); assert(accepted(2000) && downloads == 1);
    storedVoice = "#!AMR\nnot silk"; assert(refused());
    storedVoice = std::string(kMaxVoiceBytes + 1, 'x'); assert(refused());
    storedVoice = ""; downloadThrows = true; assert(refused());
    downloadThrows = false; storeMissing = true; assert(refused());
    storeMissing = false; gNative.workScope = FakeScope; assert(refused());
    gNative.workScope = FakeReadyScope;

    // Timing out refuses the forward. The late result must not touch freed memory.
    storedVoice = Silk(50);
    holdLaunch = dispatch_semaphore_create(0);
    gVoiceTimeout = 20 * NSEC_PER_MSEC;
    assert(refused() && copies == 1);
    dispatch_semaphore_signal(holdLaunch);
    for (int i = 0; i < 200 && copies != 0; ++i) usleep(5000);
    assert(copies == 0);
    holdLaunch = nil;
    gVoiceTimeout = 5 * NSEC_PER_SEC;

    localPath = good; wrongClass = true; assert(refused());
    CallSlot(message);
    assert(baseClones == 1);
    wrongClass = false;
    Field<void *>(item, 0x10) = nullptr; assert(refused());
    Field<int32_t>(item, kFavoriteTypeOffset) = 2; assert(refused());

    assert(CQArm64HookUninstall(&gItemHook, &error));
    assert(!memcmp(words, entry, sizeof(words)));
    for (const auto &path : {good, amr, longer}) unlink(path.c_str());
}

int main() {
    @autoreleasepool {
        TestSilk();
        CQPatchProfile empty = {};
        NSError *error = nil;
        assert(!CQFavoriteVoiceSupportsProfile(nullptr) && !CQFavoriteVoiceSupportsProfile(&empty));
        assert(!CQFavoriteVoiceInstall(&empty, &error) && error);
        assert(CQFavoriteVoiceUninstall(nil) && !CQFavoriteVoiceIsInstalled());
        TestConversion();
        puts("test-favorite-voice: ok");
    }
}
