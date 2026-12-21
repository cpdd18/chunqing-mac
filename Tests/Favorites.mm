// Offline only. No running WeChat or message submission required.
#import "../Sources/CQMessageRepeat.mm"
#undef NDEBUG
#include <cassert>

static int destroyed;
static void FakeCopy(void *to, const void *from) { memcpy(to, from, kMessageDataBytes); }
static void FakeDestroy(void *) { ++destroyed; }

int main() {
    @autoreleasepool {
        assert([CQTemporaryFavoriteTypeName(34) isEqual:@"语音"]);
        assert(!CQTemporaryFavoriteTypeName(0) && !CQTemporaryFavoriteTypeName(10000) &&
               !CQTemporaryFavoriteTypeName(49));
        gMessageCopy = reinterpret_cast<void *>(FakeCopy);
        gMessageDestroy = reinterpret_cast<void *>(FakeDestroy);
        alignas(16) uint8_t bytes[kMessageDataBytes] = {};
        bytes[kMessageTypeOffset] = 34;
        auto voice = std::make_shared<RepeatPayload>(bytes, "test-session");
        voice->type = 34;
        voice->sourceID = 42;

        // The snapshot is independent of the source and outlives it.
        CQTemporaryFavorite favorite{CopyPayload(*voice), voice->session, 42, 34};
        bytes[kMessageTypeOffset] = 0;
        voice.reset();
        assert(destroyed == 1);
        auto *stored = static_cast<RepeatPayload *>(favorite.message.get());
        assert(stored->message[kMessageTypeOffset] == 34 && stored->sourceID == 42);

        // No recipient or no installed native entry: never submits.
        assert(!SubmitMessage(stored, ""));
        assert(!SubmitFavorite(favorite, @"test-target"));
        assert(destroyed == 2);

        assert(CQTemporaryFavoritesAdd(favorite, @"test") == CQTemporaryFavoriteAdded);
        assert(CQTemporaryFavoritesAdd(favorite, @"test") == CQTemporaryFavoriteDuplicate);
        favorite.message.reset();
        assert(destroyed == 2);
        for (uint64_t id = 100; id < 119; ++id) {
            assert(CQTemporaryFavoritesAdd({nullptr, "test-session", id, 34}, @"") ==
                   CQTemporaryFavoriteAdded);
        }
        assert(CQTemporaryFavoritesAdd({nullptr, "test-session", 999, 34}, @"") ==
               CQTemporaryFavoriteFull);
        CQTemporaryFavoritesClear();
        assert(destroyed == 3 && CQTemporaryFavoritesCount() == 0);
        puts("test-favorites: ok");
    }
}
