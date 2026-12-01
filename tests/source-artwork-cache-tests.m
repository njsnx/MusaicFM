#import <Foundation/Foundation.h>
#import <ScreenSaver/ScreenSaver.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <CommonCrypto/CommonDigest.h>
#import "Preferences.h"
#import "Artwork.h"

static NSUInteger assertions;
static NSString *suiteRoot;
static NSUInteger caseIndex;
static IMP originalPrivateWrite;
static BOOL failNextSnapshotWrite;
static BOOL injectConcurrentStores;
static NSData *concurrentArchive, *concurrentSnapshot;
#define CHECK(condition, ...) do { assertions++; if (!(condition)) { \
    fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, [[NSString stringWithFormat:__VA_ARGS__] UTF8String]); exit(1); \
} } while (0)

// Link-time tripwires: DEBUG filesystem storage must handle every credential
// operation. These tests cannot read or change a personal Keychain item.
OSStatus SecItemAdd(CFDictionaryRef query, CFTypeRef *result) { fprintf(stderr, "Unexpected Keychain add\n"); exit(2); }
OSStatus SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributes) { fprintf(stderr, "Unexpected Keychain update\n"); exit(2); }
OSStatus SecItemDelete(CFDictionaryRef query) { fprintf(stderr, "Unexpected Keychain delete\n"); exit(2); }
OSStatus SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) { fprintf(stderr, "Unexpected Keychain read\n"); exit(2); }
static id ForbiddenDefaults(id object, SEL selector, NSString *module) {
    fprintf(stderr, "Unexpected real ScreenSaverDefaults access\n"); exit(2);
}
static BOOL FailSnapshotWriteOnce(id object, SEL selector, NSData *data, NSString *name, NSError **error) {
    if (failNextSnapshotWrite && [name isEqualToString:@"settings.plist"]) {
        failNextSnapshotWrite = NO;
        if (injectConcurrentStores) {
            ((BOOL (*)(id, SEL, NSData *, NSString *, NSError **))originalPrivateWrite)(object, selector,
                concurrentArchive, @"legacy-settings.archive", NULL);
            ((BOOL (*)(id, SEL, NSData *, NSString *, NSError **))originalPrivateWrite)(object, selector,
                concurrentSnapshot, @"settings.plist", NULL);
        }
        if (error) *error = [NSError errorWithDomain:@"fixture.snapshot-write" code:EIO userInfo:nil];
        return NO;
    }
    return ((BOOL (*)(id, SEL, NSData *, NSString *, NSError **))originalPrivateWrite)(object, selector, data, name, error);
}

static NSString *UseCase(NSString *name) {
    NSString *path = [suiteRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"%lu-%@", (unsigned long)++caseIndex, name]];
    CHECK(mkdir(path.fileSystemRepresentation, 0700) == 0, @"Create private fixture directory");
    setenv("MUSAICFM_SETTINGS_ROOT", path.fileSystemRepresentation, 1);
    unsetenv("MUSAICFM_READ_SHARED_SNAPSHOT");
    return path;
}
static NSString *Root(void) { return NSProcessInfo.processInfo.environment[@"MUSAICFM_SETTINGS_ROOT"]; }
static NSString *Path(NSString *name) { return [Root() stringByAppendingPathComponent:name]; }
static Artwork *Art(NSString *suffix) {
    Artwork *artwork = [Artwork new];
    artwork.artworkUrl = [NSURL URLWithString:[@"https://example.invalid/fixture-cover-" stringByAppendingString:suffix]];
    artwork.album = @"Fixture Album"; artwork.artist = @"Fixture Artist";
    return artwork;
}
static NSArray *Records(NSUInteger count, NSString *prefix) {
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:count];
    for (NSUInteger index = 0; index < count; index++) [result addObject:Art([NSString stringWithFormat:@"%@-%lu.jpg", prefix, (unsigned long)index])];
    return result.copy;
}
static Preferences *Fixture(void) {
    Preferences *preferences = [Preferences new];
    preferences.lastfmUser = @"fixture-user"; preferences.lastfmTag = @"fixture-tag";
    preferences.appleMusicLibraryID = @"fixture-library"; preferences.appleMusicPlaylistID = @"fixture-playlist";
    preferences.mode = PreferencesModeLastFmUser;
    return preferences;
}
static void Save(Preferences *preferences) {
    NSError *error;
    CHECK([preferences save:&error] && !error, @"Save actual preferences: %@", error);
}
static Preferences *Reload(void) {
    Preferences *preferences = [Preferences new]; [preferences reload]; return preferences;
}
static NSDictionary *ReadPlist(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    CHECK(data != nil, @"Read saved fixture property list");
    NSDictionary *result = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    CHECK([result isKindOfClass:NSDictionary.class], @"Saved fixture is a property list dictionary");
    return result;
}
static void WritePrivate(NSData *data, NSString *path) {
    CHECK([data writeToFile:path atomically:YES] && chmod(path.fileSystemRepresentation, 0600) == 0, @"Write private fixture file");
}
static NSString *ImageFilename(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *filename = [NSMutableString new];
    for (NSUInteger index = 0; index < CC_SHA256_DIGEST_LENGTH; index++) [filename appendFormat:@"%02x", digest[index]];
    [filename appendString:@".jpg"];
    return filename;
}
static BOOL Contains(id object, id needle) {
    if ([object isEqual:needle]) return YES;
    if ([object isKindOfClass:NSDictionary.class]) {
        for (id key in object) if (Contains(key, needle) || Contains(object[key], needle)) return YES;
    } else if ([object isKindOfClass:NSArray.class]) {
        for (id value in object) if (Contains(value, needle)) return YES;
    }
    return NO;
}
static NSData *PlistData(NSDictionary *object) {
    return [NSPropertyListSerialization dataWithPropertyList:object format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
}

// Valid secure archives with the Preferences class name but deliberately old
// or malformed cache fields exercise the real decoder and validation path.
@interface CacheArchiveFixture : NSObject <NSSecureCoding>
@property (nonatomic, strong) id cache;
@property (nonatomic) BOOL includesCache;
@end
@implementation CacheArchiveFixture
+ (BOOL)supportsSecureCoding { return YES; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:4 forKey:@"rows"]; [coder encodeInteger:5 forKey:@"delays"];
    [coder encodeInteger:0 forKey:@"mode"]; [coder encodeInteger:0 forKey:@"lastfmWeekly"];
    [coder encodeObject:@"fixture-user" forKey:@"lastfmUser"]; [coder encodeObject:@"fixture-tag" forKey:@"lastfmTag"];
    [coder encodeObject:@[Art(@"old-current.jpg")] forKey:@"artworks"];
    if (self.includesCache) [coder encodeObject:self.cache forKey:@"sourceArtworkCache"];
}
- (instancetype)initWithCoder:(NSCoder *)coder { return [super init]; }
@end
static NSData *ArchiveFixture(id cache, BOOL includesCache) {
    CacheArchiveFixture *fixture = [CacheArchiveFixture new]; fixture.cache = cache; fixture.includesCache = includesCache;
    NSKeyedArchiver *archiver = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
    [archiver setClassName:@"Preferences" forClass:CacheArchiveFixture.class];
    [archiver encodeObject:fixture forKey:NSKeyedArchiveRootObjectKey]; [archiver finishEncoding];
    return archiver.encodedData;
}

static void TestFreshnessAndSaving(void) {
    UseCase(@"freshness"); Preferences *preferences = Fixture();
    NSString *source = preferences.selectedSourceIdentifier;
    NSDate *success = [NSDate dateWithTimeIntervalSinceNow:-100];
    CHECK([preferences cachedArtworkForSourceIdentifier:source] == nil &&
        [preferences freshArtworkForSourceIdentifier:source now:success] == nil &&
        [preferences artworkLastSuccessForSourceIdentifier:source] == nil, @"Unknown source has no cached success");
    NSArray *artwork = Records(2, @"fresh");
    [preferences noteArtworkSuccess:artwork forSourceIdentifier:source atDate:success];
    CHECK([[preferences freshArtworkForSourceIdentifier:source now:[success dateByAddingTimeInterval:899]] isEqualToArray:artwork],
        @"Successful artwork is fresh inside the 15-minute TTL");
    CHECK([preferences freshArtworkForSourceIdentifier:source now:[success dateByAddingTimeInterval:901]] == nil &&
        [[preferences cachedArtworkForSourceIdentifier:source] isEqualToArray:artwork], @"Expired artwork remains available as stale fallback");
    CHECK([[preferences artworkLastSuccessForSourceIdentifier:source] isEqualToDate:success], @"Cache records provider success time");
    preferences.rows = 7; preferences.delays = 2; preferences.artworkTransitionStyles = MusaicArtworkTransitionSlideUp;
    Save(preferences);
    CHECK([[preferences artworkLastSuccessForSourceIdentifier:source] isEqualToDate:success] &&
        [preferences freshArtworkForSourceIdentifier:source now:[success dateByAddingTimeInterval:901]] == nil,
        @"Saving layout or animation settings never renews the source success time");
    Preferences *loaded = Reload();
    CHECK([[loaded artworkLastSuccessForSourceIdentifier:source] isEqualToDate:success] &&
        [loaded cachedArtworkForSourceIdentifier:source].count == 2, @"Helper archive/reload preserves artwork history and original dates");
    [preferences noteArtworkSuccess:@[] forSourceIdentifier:@"lastfm:tag:fixture-empty" atDate:success];
    NSArray *empty = [preferences freshArtworkForSourceIdentifier:@"lastfm:tag:fixture-empty" now:success];
    CHECK(empty != nil && empty.count == 0, @"An empty successful result is distinct from an unknown or stale result");
    [preferences noteArtworkSuccess:artwork forSourceIdentifier:@"lastfm:tag:fixture-future" atDate:[NSDate dateWithTimeIntervalSinceNow:3600]];
    CHECK([preferences cachedArtworkForSourceIdentifier:@"lastfm:tag:fixture-future"] == nil,
        @"Future-dated source success cannot create a warm cache");
}

static void TestQueryIdentity(void) {
    UseCase(@"source-identity"); Preferences *preferences = Fixture();
    NSString *original = preferences.selectedSourceIdentifier; NSDate *date = [NSDate dateWithTimeIntervalSinceNow:-100];
    [preferences noteArtworkSuccess:Records(1, @"identity") forSourceIdentifier:original atDate:date];
    preferences.rows = 6; preferences.delays = 3; preferences.artworkTransitionStyles = MusaicArtworkTransitionFlip;
    CHECK([original isEqualToString:preferences.selectedSourceIdentifier], @"Visual preferences do not change source query identity");
    preferences.lastfmWeekly = 1;
    CHECK(![original isEqualToString:preferences.selectedSourceIdentifier] &&
        [preferences freshArtworkForSourceIdentifier:preferences.selectedSourceIdentifier now:date] == nil,
        @"Changing the Last.fm period does not reuse another query's cache");
    preferences.mode = PreferencesModeAppleMusicPlaylist;
    NSString *playlist = preferences.selectedSourceIdentifier;
    preferences.appleMusicPlaylistName = @"Renamed Fixture Playlist";
    CHECK([playlist isEqualToString:preferences.selectedSourceIdentifier], @"Playlist display names do not invalidate stable identity");
    preferences.appleMusicPlaylistID = @"another-playlist";
    CHECK(![playlist isEqualToString:preferences.selectedSourceIdentifier], @"Playlist IDs scope the artwork cache");
    playlist = preferences.selectedSourceIdentifier; preferences.appleMusicLibraryID = @"another-library";
    CHECK(![playlist isEqualToString:preferences.selectedSourceIdentifier], @"Music library identity scopes the artwork cache");
    playlist = preferences.selectedSourceIdentifier; preferences.appleMusicLimit = 100;
    CHECK(![playlist isEqualToString:preferences.selectedSourceIdentifier], @"Music query limits scope the artwork cache");
    playlist = preferences.selectedSourceIdentifier; preferences.mode = PreferencesModeAppleMusicFavouriteSongs;
    CHECK(![playlist isEqualToString:preferences.selectedSourceIdentifier], @"Music filters have separate artwork cache identities");
    preferences.mode = PreferencesModeSpotifyUser; NSString *albums = preferences.selectedSourceIdentifier;
    preferences.mode = PreferencesModeSpotifyLikedSongs;
    CHECK(![albums isEqualToString:preferences.selectedSourceIdentifier], @"Spotify album and liked-song caches are separate");
}

static void TestFailureCooldown(void) {
    UseCase(@"cooldown"); Preferences *preferences = Fixture(); NSString *source = preferences.selectedSourceIdentifier;
    NSDate *failureDate = [NSDate dateWithTimeIntervalSinceNow:-10];
    NSError *timeout = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil];
    [preferences noteArtworkFailure:timeout forSourceIdentifier:source atDate:failureDate];
    NSDate *retry = [preferences retryAfterForSourceIdentifier:source now:failureDate];
    CHECK([retry isEqualToDate:[failureDate dateByAddingTimeInterval:60]], @"Provider failure starts a 60-second retry cooldown");
    CHECK([preferences retryAfterForSourceIdentifier:source now:[failureDate dateByAddingTimeInterval:59]] != nil &&
        [preferences retryAfterForSourceIdentifier:source now:[failureDate dateByAddingTimeInterval:61]] == nil,
        @"Failure cooldown expires without creating a successful cache entry");
    CHECK([preferences freshArtworkForSourceIdentifier:source now:failureDate] == nil,
        @"Failure never masquerades as a successful empty result");
    // The expiry check above legitimately removes the elapsed cooldown; install
    // a live one before checking that cancellation leaves it unchanged.
    [preferences noteArtworkFailure:timeout forSourceIdentifier:source atDate:failureDate];
    for (NSError *cancel in @[[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil],
        [NSError errorWithDomain:NSCocoaErrorDomain code:NSUserCancelledError userInfo:nil],
        [NSError errorWithDomain:@"com.obrhoff.MusaicFM.AppleMusicLibrary" code:5 userInfo:nil]]) {
        [preferences noteArtworkFailure:cancel forSourceIdentifier:source atDate:[failureDate dateByAddingTimeInterval:30]];
        CHECK([[preferences retryAfterForSourceIdentifier:source now:failureDate] isEqualToDate:retry],
            @"Cancellation does not start or extend provider failure cooldowns");
    }
    Save(preferences); Preferences *loaded = Reload();
    CHECK([loaded retryAfterForSourceIdentifier:source now:failureDate] == nil, @"Failure cooldowns are volatile and absent after archive reload");
    [preferences noteArtworkSuccess:@[] forSourceIdentifier:source atDate:failureDate];
    CHECK([preferences retryAfterForSourceIdentifier:source now:failureDate] == nil,
        @"A successful refresh clears a prior failure cooldown");
    for (NSUInteger index = 0; index < 40; index++) [preferences noteArtworkFailure:timeout
        forSourceIdentifier:[NSString stringWithFormat:@"lastfm:tag:fixture-failure-%lu", (unsigned long)index] atDate:failureDate];
    NSUInteger retained = 0;
    for (NSUInteger index = 0; index < 40; index++) if ([preferences retryAfterForSourceIdentifier:
        [NSString stringWithFormat:@"lastfm:tag:fixture-failure-%lu", (unsigned long)index] now:failureDate]) retained++;
    CHECK(retained > 0 && retained <= 32, @"Volatile failure history is bounded across repeated source failures");
}

static void TestBoundsAndLRU(void) {
    UseCase(@"cache-bounds"); Preferences *preferences = Fixture(); NSDate *date = [NSDate dateWithTimeIntervalSinceNow:-100];
    for (NSUInteger index = 0; index < 8; index++) [preferences noteArtworkSuccess:Records(1, @"lru")
        forSourceIdentifier:[NSString stringWithFormat:@"lastfm:tag:fixture-lru-%lu", (unsigned long)index] atDate:date];
    CHECK([preferences cachedArtworkForSourceIdentifier:@"lastfm:tag:fixture-lru-0"] != nil, @"Touch an old cache entry before eviction");
    [preferences noteArtworkSuccess:Records(1, @"ninth") forSourceIdentifier:@"lastfm:tag:fixture-lru-8" atDate:date];
    CHECK([preferences cachedArtworkForSourceIdentifier:@"lastfm:tag:fixture-lru-1"] == nil &&
        [preferences cachedArtworkForSourceIdentifier:@"lastfm:tag:fixture-lru-0"] != nil &&
        [preferences cachedArtworkForSourceIdentifier:@"lastfm:tag:fixture-lru-8"] != nil,
        @"The ninth source evicts the least recently used entry rather than a recently touched entry");
    NSUInteger entries = 0;
    for (NSUInteger index = 0; index < 9; index++) if ([preferences cachedArtworkForSourceIdentifier:
        [NSString stringWithFormat:@"lastfm:tag:fixture-lru-%lu", (unsigned long)index]]) entries++;
    CHECK(entries <= 8, @"Source cache holds no more than eight entries");
    Preferences *records = Fixture();
    for (NSUInteger index = 0; index < 3; index++) [records noteArtworkSuccess:Records(4000, [NSString stringWithFormat:@"records-%lu", (unsigned long)index])
        forSourceIdentifier:[NSString stringWithFormat:@"lastfm:tag:fixture-records-%lu", (unsigned long)index] atDate:date];
    NSUInteger retained = 0;
    for (NSUInteger index = 0; index < 3; index++) retained += [records cachedArtworkForSourceIdentifier:
        [NSString stringWithFormat:@"lastfm:tag:fixture-records-%lu", (unsigned long)index]].count;
    CHECK(retained > 0 && retained <= 10000, @"Total cached artwork records are bounded across sources");
    Preferences *bytes = Fixture();
    NSString *padding = [@"x" stringByPaddingToLength:1000 withString:@"x" startingAtIndex:0];
    for (NSUInteger sourceIndex = 0; sourceIndex < 8; sourceIndex++) {
        NSMutableArray *artworks = [NSMutableArray new];
        for (NSUInteger index = 0; index < 500; index++) [artworks addObject:Art([NSString stringWithFormat:@"%@-%lu-%lu.jpg", padding, (unsigned long)sourceIndex, (unsigned long)index])];
        [bytes noteArtworkSuccess:artworks forSourceIdentifier:[NSString stringWithFormat:@"lastfm:tag:fixture-bytes-%lu", (unsigned long)sourceIndex] atDate:date];
    }
    NSUInteger textBytes = 0;
    for (NSUInteger index = 0; index < 8; index++) for (Artwork *artwork in [bytes cachedArtworkForSourceIdentifier:
        [NSString stringWithFormat:@"lastfm:tag:fixture-bytes-%lu", (unsigned long)index]]) {
        textBytes += [artwork.artworkUrl.absoluteString lengthOfBytesUsingEncoding:NSUTF8StringEncoding] +
            [artwork.album lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + [artwork.artist lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    }
    CHECK(textBytes > 0 && textBytes <= 4 * 1024 * 1024, @"Cached artwork text stays within the approximate four-MiB budget");
    Save(bytes);
    CHECK([[NSData dataWithContentsOfFile:Path(@"legacy-settings.archive")] length] <= 8 * 1024 * 1024,
        @"The complete secure archive respects its hard eight-MiB bound");
}

static void TestPersistenceAndCorruption(void) {
    UseCase(@"persistence"); Preferences *preferences = Fixture(); NSDate *date = [NSDate dateWithTimeIntervalSinceNow:-100];
    NSString *history = @"lastfm:tag:private-history-only-source";
    [preferences noteArtworkSuccess:Records(1, @"persisted-history") forSourceIdentifier:history atDate:date];
    preferences.artworks = Records(1, @"current"); preferences.artworkSourceIdentifier = preferences.selectedSourceIdentifier;
    Save(preferences);
    NSDictionary *snapshot = ReadPlist(Path(@"settings.plist"));
    CHECK(!Contains(snapshot, @"sourceArtworkCache") && !Contains(snapshot, history) && !Contains(snapshot, @"fetchedAt") &&
        !Contains(snapshot, @"lastAccess") && !Contains(snapshot, date), @"Host snapshot excludes source cache tables and success/access timestamps");
    Preferences *loaded = Reload();
    CHECK([loaded cachedArtworkForSourceIdentifier:history].count == 1 &&
        [[loaded artworkLastSuccessForSourceIdentifier:history] isEqualToDate:date], @"Private helper archive persists source history and dates");
    setenv("MUSAICFM_READ_SHARED_SNAPSHOT", "1", 1); Preferences *host = Reload();
    CHECK(host.usesSharedSnapshot && [host cachedArtworkForSourceIdentifier:history] == nil,
        @"System host consumes the active snapshot without importing helper cache history");
    unsetenv("MUSAICFM_READ_SHARED_SNAPSHOT");
    UseCase(@"old-archive"); WritePrivate(ArchiveFixture(nil, NO), Path(@"legacy-settings.archive"));
    Preferences *old = Reload();
    CHECK(old.artworks.count == 1 && [old freshArtworkForSourceIdentifier:old.selectedSourceIdentifier now:date] == nil,
        @"Old archives keep their visible artwork but do not invent a successful fetch timestamp");
    CHECK(old.artworkTransitionStyles == MusaicArtworkTransitionAll, @"Old archives default to all transition styles");
    UseCase(@"invalid-history");
    NSString *validSource = @"lastfm:tag:fixture-valid-history";
    NSDictionary *valid = @{@"artworks": Records(1, @"valid-history"), @"fetchedAt": date, @"lastAccess": date};
    Artwork *unsafe = Art(@"invalid-history"); unsafe.artworkUrl = [NSURL URLWithString:@"javascript:fixture"];
    NSDictionary *cache = @{validSource: valid,
        @"lastfm:tag:fixture-invalid-record": @{@"artworks": @[unsafe], @"fetchedAt": date, @"lastAccess": date},
        @"lastfm:tag:fixture-invalid-array": @{@"artworks": @[@"not-artwork"], @"fetchedAt": date, @"lastAccess": date},
        @"lastfm:tag:fixture-invalid-time": @{@"artworks": @[], @"fetchedAt": @"not-a-date", @"lastAccess": date},
        @"lastfm:tag:fixture-future-time": @{@"artworks": @[], @"fetchedAt": [NSDate dateWithTimeIntervalSinceNow:3600], @"lastAccess": date}};
    WritePrivate(ArchiveFixture(cache, YES), Path(@"legacy-settings.archive")); Preferences *validated = Reload();
    CHECK([validated cachedArtworkForSourceIdentifier:validSource].count == 1, @"Valid cache entry survives secure archive validation");
    for (NSString *source in cache) if (![source isEqualToString:validSource]) CHECK([validated cachedArtworkForSourceIdentifier:source] == nil,
        @"Malformed or future cache entry is rejected completely");
    UseCase(@"corrupt-archive"); WritePrivate([@"not-a-keyed-archive" dataUsingEncoding:NSUTF8StringEncoding], Path(@"legacy-settings.archive"));
    Preferences *corrupt = Reload();
    CHECK([corrupt cachedArtworkForSourceIdentifier:validSource] == nil, @"Corrupt archive cannot warm any source cache");
}

static void TestTransactionAndInvalidation(void) {
    NSString *root = UseCase(@"transaction"); Preferences *preferences = Fixture();
    NSDate *date = [NSDate dateWithTimeIntervalSinceNow:-100]; NSString *source = preferences.selectedSourceIdentifier;
    NSArray *previous = Records(1, @"transaction-previous"), *replacement = Records(1, @"transaction-next");
    NSError *error;
    CHECK([preferences saveRefreshedArtworks:previous forSourceIdentifier:source atDate:date error:&error] && !error,
        @"Successful refresh transaction publishes artwork with its real fetch time");
    CHECK([preferences.artworks isEqualToArray:previous] && [preferences.artworkSourceIdentifier isEqualToString:source] &&
        [[preferences artworkLastSuccessForSourceIdentifier:source] isEqualToDate:date], @"Refresh transaction updates active artwork, source, and success history together");
    CHECK(chmod(root.fileSystemRepresentation, 0755) == 0, @"Make isolated storage invalid for failure injection");
    error = nil;
    CHECK(![preferences saveRefreshedArtworks:replacement forSourceIdentifier:source atDate:[date dateByAddingTimeInterval:10] error:&error] && error,
        @"Unsafe storage makes a refresh transaction fail explicitly");
    CHECK([preferences.artworks isEqualToArray:previous] && [preferences.artworkSourceIdentifier isEqualToString:source] &&
        [[preferences cachedArtworkForSourceIdentifier:source] isEqualToArray:previous] &&
        [[preferences artworkLastSuccessForSourceIdentifier:source] isEqualToDate:date], @"Failed save rolls active artwork and cache timestamp back together");
    CHECK(chmod(root.fileSystemRepresentation, 0700) == 0, @"Restore private fixture directory");
    NSData *priorArchive = [NSData dataWithContentsOfFile:Path(@"legacy-settings.archive")];
    NSData *priorSnapshot = [NSData dataWithContentsOfFile:Path(@"settings.plist")];
    Method write = class_getClassMethod(Preferences.class, NSSelectorFromString(@"writePrivateData:name:error:"));
    CHECK(write != NULL, @"Actual persistence writer is available for one-shot snapshot fault injection");
    originalPrivateWrite = method_setImplementation(write, (IMP)FailSnapshotWriteOnce);
    failNextSnapshotWrite = YES; error = nil;
    BOOL saved = [preferences saveRefreshedArtworks:replacement forSourceIdentifier:source atDate:[date dateByAddingTimeInterval:20] error:&error];
    method_setImplementation(write, originalPrivateWrite);
    CHECK(!saved && error && !failNextSnapshotWrite, @"Snapshot failure occurs after the new helper archive was written");
    CHECK([preferences.artworks isEqualToArray:previous] &&
        [[preferences artworkLastSuccessForSourceIdentifier:source] isEqualToDate:date],
        @"Partial-save failure rolls the in-memory artwork and freshness time back");
    CHECK([[NSData dataWithContentsOfFile:Path(@"legacy-settings.archive")] isEqualToData:priorArchive] &&
        [[NSData dataWithContentsOfFile:Path(@"settings.plist")] isEqualToData:priorSnapshot],
        @"Partial-save failure restores both nonsecret persisted stores byte-for-byte");
    CHECK([[Reload() artworkLastSuccessForSourceIdentifier:source] isEqualToDate:date],
        @"Reopening after a failed refresh cannot load a newly warm timestamp");
    for (NSString *key in @[@"spotify:2", @"spotify:4", @"applemusic:v1:6:fixture-library::5000", @"lastfm:tag:fixture-retained"])
        [preferences noteArtworkSuccess:Records(1, key) forSourceIdentifier:key atDate:date];
    NSError *timeout = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut userInfo:nil];
    [preferences noteArtworkFailure:timeout forSourceIdentifier:@"spotify:2" atDate:date];
    [preferences invalidateArtworkCacheForSourcePrefix:@"spotify:"];
    CHECK([preferences cachedArtworkForSourceIdentifier:@"spotify:2"] == nil && [preferences cachedArtworkForSourceIdentifier:@"spotify:4"] == nil &&
        [preferences retryAfterForSourceIdentifier:@"spotify:2" now:date] == nil, @"Spotify invalidation removes only its success and failure history");
    CHECK([preferences cachedArtworkForSourceIdentifier:@"applemusic:v1:6:fixture-library::5000"] != nil &&
        [preferences cachedArtworkForSourceIdentifier:@"lastfm:tag:fixture-retained"] != nil, @"Spotify invalidation preserves Music and Last.fm histories");
    preferences.mode = PreferencesModeAppleMusicLibrary;
    preferences.artworks = previous; preferences.artworkSourceIdentifier = preferences.selectedSourceIdentifier;
    [preferences noteArtworkSuccess:Records(1, @"spotify-again") forSourceIdentifier:@"spotify:2" atDate:date];
    [preferences clearSpotifyCredentials];
    CHECK([preferences cachedArtworkForSourceIdentifier:@"spotify:2"] == nil &&
        [preferences cachedArtworkForSourceIdentifier:@"lastfm:tag:fixture-retained"] != nil &&
        [preferences.artworks isEqualToArray:previous] && preferences.mode == PreferencesModeAppleMusicLibrary,
        @"Actual Spotify credential clearing invalidates its cache while preserving the active Music source");

    Preferences *other = Fixture(); other.lastfmUser = @"concurrent-fixture-user";
    NSString *otherSource = other.selectedSourceIdentifier;
    other.artworks = Records(1, @"concurrent"); other.artworkSourceIdentifier = otherSource;
    [other noteArtworkSuccess:other.artworks forSourceIdentifier:otherSource atDate:[date dateByAddingTimeInterval:30]];
    concurrentArchive = [NSKeyedArchiver archivedDataWithRootObject:other requiringSecureCoding:YES error:NULL];
    concurrentSnapshot = PlistData([other valueForKey:@"snapshot"]);
    CHECK(concurrentArchive.length && concurrentSnapshot.length, @"Prepare valid independent helper stores for concurrency fixture");
    originalPrivateWrite = method_setImplementation(write, (IMP)FailSnapshotWriteOnce);
    injectConcurrentStores = YES; failNextSnapshotWrite = YES; error = nil;
    // Reuse the model's currently selected Music identity; the independent
    // writer above deliberately selects another source while this save fails.
    saved = [preferences saveRefreshedArtworks:replacement forSourceIdentifier:preferences.selectedSourceIdentifier
        atDate:[date dateByAddingTimeInterval:40] error:&error];
    method_setImplementation(write, originalPrivateWrite);
    injectConcurrentStores = NO;
    CHECK(!saved && error && !failNextSnapshotWrite, @"Failed refresh detects an intervening helper write");
    CHECK([[NSData dataWithContentsOfFile:Path(@"legacy-settings.archive")] isEqualToData:concurrentArchive] &&
        [[NSData dataWithContentsOfFile:Path(@"settings.plist")] isEqualToData:concurrentSnapshot],
        @"Rollback never overwrites stores committed by another helper after this transaction began");
    Preferences *concurrent = Reload();
    CHECK([concurrent.lastfmUser isEqualToString:@"concurrent-fixture-user"] &&
        [concurrent cachedArtworkForSourceIdentifier:otherSource].count == 1,
        @"Reopening retains the intervening helper's source and fresh artwork");
}

static void TestLocalFileValidity(void) {
    NSString *root = UseCase(@"local-cache");
    NSString *directory = [root stringByAppendingPathComponent:@"artwork"];
    CHECK(mkdir(directory.fileSystemRepresentation, 0700) == 0, @"Create private artwork directory");
    NSData *imageBytes = [@"fixture-artwork-bytes" dataUsingEncoding:NSUTF8StringEncoding];
    NSString *path = [directory stringByAppendingPathComponent:ImageFilename(imageBytes)];
    WritePrivate(imageBytes, path);
    Artwork *artwork = Art(@"local"); artwork.artworkUrl = [NSURL fileURLWithPath:path];
    Preferences *preferences = Fixture(); NSDate *date = [NSDate dateWithTimeIntervalSinceNow:-100];
    NSString *source = @"applemusic:v1:6:fixture-library::5000";
    [preferences noteArtworkSuccess:@[artwork] forSourceIdentifier:source atDate:date];
    CHECK([preferences freshArtworkForSourceIdentifier:source now:date].count == 1,
        @"Private local artwork file supports a fresh Music cache hit");
    CHECK(chmod(path.fileSystemRepresentation, 0644) == 0, @"Make isolated image file permissions unsafe");
    CHECK([preferences cachedArtworkForSourceIdentifier:source] == nil, @"Readable-by-others image files cannot produce a cache hit");
    CHECK(chmod(path.fileSystemRepresentation, 0600) == 0, @"Restore private image permissions");
    NSString *alias = [directory stringByAppendingPathComponent:@"hardlink.jpg"];
    CHECK(link(path.fileSystemRepresentation, alias.fileSystemRepresentation) == 0, @"Create an isolated hardlink fixture");
    CHECK([preferences cachedArtworkForSourceIdentifier:source] == nil, @"Multiply-linked image files cannot produce a cache hit");
    CHECK(unlink(alias.fileSystemRepresentation) == 0, @"Remove isolated hardlink fixture");
    CHECK(truncate(path.fileSystemRepresentation, 4 * 1024 * 1024 + 1) == 0, @"Create an oversized sparse image fixture");
    CHECK([preferences cachedArtworkForSourceIdentifier:source] == nil, @"Oversized local image files invalidate a cache hit");
    WritePrivate(imageBytes, path);
    NSMutableData *corrupt = [NSMutableData dataWithLength:imageBytes.length];
    memset(corrupt.mutableBytes, 'X', corrupt.length);
    int descriptor = open(path.fileSystemRepresentation, O_WRONLY | O_NOFOLLOW);
    CHECK(descriptor >= 0 && write(descriptor, corrupt.bytes, corrupt.length) == (ssize_t)corrupt.length,
        @"Overwrite isolated image bytes without changing file size, permissions, or identity");
    close(descriptor);
    CHECK([preferences cachedArtworkForSourceIdentifier:source] == nil,
        @"Same-size local image corruption invalidates the content-addressed cache hit");
    WritePrivate(imageBytes, path);
    NSString *backup = [directory stringByAppendingPathComponent:@"backup.jpg"];
    CHECK(rename(path.fileSystemRepresentation, backup.fileSystemRepresentation) == 0 &&
        symlink(backup.fileSystemRepresentation, path.fileSystemRepresentation) == 0, @"Create an isolated image symlink fixture");
    CHECK([preferences cachedArtworkForSourceIdentifier:source] == nil, @"Image symlinks cannot produce a cache hit");
    CHECK(unlink(path.fileSystemRepresentation) == 0, @"Remove isolated cached image fixture");
    CHECK([preferences cachedArtworkForSourceIdentifier:source] == nil,
        @"Missing local image invalidates a cached source hit instead of returning broken artwork");
}

static void TestTransitions(void) {
    UseCase(@"transition-styles"); Preferences *preferences = Fixture();
    CHECK(preferences.artworkTransitionStyles == MusaicArtworkTransitionAll, @"New preferences enable all six transitions by default");
    for (NSNumber *input in @[@0, @128, @(NSUIntegerMax)]) {
        preferences.artworkTransitionStyles = input.unsignedIntegerValue; [preferences validate];
        CHECK(preferences.artworkTransitionStyles == MusaicArtworkTransitionAll, @"Zero or unknown transition bits produce a bounded usable mask");
    }
    NSUInteger subset = MusaicArtworkTransitionFlip | MusaicArtworkTransitionSlideDown;
    preferences.artworkTransitionStyles = subset | 128; [preferences validate];
    CHECK(preferences.artworkTransitionStyles == subset, @"Known transition selections survive removal of unknown bits");
    Save(preferences); Preferences *loaded = Reload();
    CHECK(loaded.artworkTransitionStyles == subset, @"Transition selections survive helper archive decoding and settings copying");
    NSDictionary *snapshot = ReadPlist(Path(@"settings.plist"));
    CHECK([snapshot[@"artworkTransitionStyles"] unsignedIntegerValue] == subset, @"Shared snapshot carries only the validated transition mask");
    setenv("MUSAICFM_READ_SHARED_SNAPSHOT", "1", 1); Preferences *host = Reload();
    CHECK(host.artworkTransitionStyles == subset, @"System host imports selected transition styles");
    NSMutableDictionary *oldSnapshot = snapshot.mutableCopy; [oldSnapshot removeObjectForKey:@"artworkTransitionStyles"];
    WritePrivate(PlistData(oldSnapshot), Path(@"settings.plist")); [host reload];
    CHECK(host.artworkTransitionStyles == MusaicArtworkTransitionAll, @"Old shared snapshots default to all transition styles");
    oldSnapshot[@"artworkTransitionStyles"] = @128;
    WritePrivate(PlistData(oldSnapshot), Path(@"settings.plist")); [host reload];
    CHECK(host.artworkTransitionStyles == MusaicArtworkTransitionAll, @"Unknown-only shared transition masks cannot leave animation disabled");
    oldSnapshot[@"artworkTransitionStyles"] = @(MusaicArtworkTransitionFlip);
    WritePrivate(PlistData(oldSnapshot), Path(@"settings.plist")); [host reload];
    oldSnapshot[@"artworkTransitionStyles"] = @"invalid-mask-type";
    WritePrivate(PlistData(oldSnapshot), Path(@"settings.plist")); [host reload];
    CHECK(host.lastPersistenceError != nil && host.artworkTransitionStyles == MusaicArtworkTransitionFlip,
        @"Malformed shared transition field cannot replace a working host snapshot");
    unsetenv("MUSAICFM_READ_SHARED_SNAPSHOT");
}

int main(void) {
    @autoreleasepool {
        suiteRoot = NSProcessInfo.processInfo.environment[@"MUSAICFM_SETTINGS_ROOT"];
        CHECK(suiteRoot.isAbsolutePath, @"Isolated DEBUG settings root is mandatory");
        Method defaults = class_getClassMethod(ScreenSaverDefaults.class, @selector(defaultsForModuleWithName:));
        CHECK(defaults != NULL, @"ScreenSaverDefaults tripwire is available");
        method_setImplementation(defaults, (IMP)ForbiddenDefaults);
        TestFreshnessAndSaving(); TestQueryIdentity(); TestFailureCooldown(); TestBoundsAndLRU();
        TestPersistenceAndCorruption(); TestTransactionAndInvalidation(); TestLocalFileValidity(); TestTransitions();
        printf("Source artwork cache assertions: %lu; failures: 0\n", (unsigned long)assertions);
        puts("Actual Preferences/Artwork implementations used isolated DEBUG files. No Keychain, real defaults, network, Music, or UI access occurred.");
    }
    return 0;
}
