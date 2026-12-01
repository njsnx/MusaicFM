#import <Foundation/Foundation.h>
#import <CoreGraphics/CoreGraphics.h>
#import <ImageIO/ImageIO.h>
#import "AppleMusicLibrary.h"
#import "AppleMusicArtworkStore.h"
#import "Artwork.h"
#import "Preferences.h"
#import "MusicScripting.h"

@interface NSObject (MusicFixtureDiagnostics)
- (NSDictionary *)diagnosticInfo;
- (NSDictionary *)debugInfo;
@end

// These isolated objects never read user defaults, a real Music library, or
// Keychain. Production scripting is linked but never instantiated.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation Preferences
+ (BOOL)supportsSecureCoding { return YES; }
+ (NSURL *)sharedSnapshotURL { return nil; }
- (NSString *)selectedSourceIdentifier { return @"fixture-source"; }
- (void)encodeWithCoder:(NSCoder *)coder { }
- (instancetype)initWithCoder:(NSCoder *)coder { return [self init]; }
@end
#pragma clang diagnostic pop

@interface FixtureMusicSource : NSObject <AppleMusicLibraryDataSource>
@property (nonatomic, copy) NSArray<NSDictionary *> *tracks;
@property (nonatomic, copy) NSArray<NSDictionary *> *playlists;
@property (nonatomic, copy) NSDictionary<NSString *, id> *images;
@property (nonatomic, copy) NSString *lastPlaylistID;
@property (nonatomic, copy) BOOL (^cancellationCheck)(void);
@property (nonatomic) NSInteger queryMode;
@property (nonatomic, strong) NSMutableArray<NSString *> *requestedArtworkIDs;
@property (nonatomic) NSUInteger libraryCalls;
@property (nonatomic) BOOL changeLibraryOnVerification;
@property (nonatomic, copy) NSArray<NSString *> *libraryIdentifiers;
@property (nonatomic, strong) NSError *trackError;
@property (nonatomic, strong) NSError *imageError;
@property (atomic) BOOL holdNextTracks;
@property (atomic) BOOL enteredHeldTracks;
@property (nonatomic, strong) dispatch_semaphore_t releaseTracks;
@end

@implementation FixtureMusicSource
- (instancetype)init {
    if ((self = [super init])) {
        _tracks = @[]; _playlists = @[@{@"id": @"fixture-playlist", @"name": @"Fixture Playlist"}];
        _images = @{}; _requestedArtworkIDs = [NSMutableArray new];
        _releaseTracks = dispatch_semaphore_create(0);
    }
    return self;
}
- (NSString *)libraryIdentifierWithError:(NSError **)error {
    self.libraryCalls++;
    if (self.libraryIdentifiers.count)
        return self.libraryIdentifiers[MIN(self.libraryCalls - 1, self.libraryIdentifiers.count - 1)];
    return self.changeLibraryOnVerification && self.libraryCalls > 1 ? @"fixture-library-B" : @"fixture-library-A";
}
- (NSArray *)playlistsWithError:(NSError **)error { return self.playlists; }
- (NSDictionary *)diagnosticInfo {
    return @{@"stage": @"fixture.ready", @"queryMode": @(self.queryMode), @"getterBatches": @0};
}
- (NSArray *)tracksForPlaylistIdentifier:(NSString *)identifier error:(NSError **)error {
    self.lastPlaylistID = identifier;
    if (self.holdNextTracks) {
        self.holdNextTracks = NO; self.enteredHeldTracks = YES;
        dispatch_semaphore_wait(self.releaseTracks, DISPATCH_TIME_FOREVER);
    }
    if (self.cancellationCheck && self.cancellationCheck()) {
        if (error) *error = [NSError errorWithDomain:AppleMusicLibraryErrorDomain code:AppleMusicLibraryErrorCancelled userInfo:nil];
        return nil;
    }
    if (self.trackError) { if (error) *error = self.trackError; return nil; }
    return self.tracks;
}
- (NSData *)artworkDataForTrackIdentifier:(NSString *)identifier error:(NSError **)error {
    [self.requestedArtworkIDs addObject:identifier];
    if (self.imageError) { if (error) *error = self.imageError; return nil; }
    id value = self.images[identifier];
    return [value isKindOfClass:NSData.class] ? value : nil;
}
@end

@interface FixtureLocationMusicSource : FixtureMusicSource
@property (nonatomic, copy) NSDictionary<NSString *, id> *locationStates;
@property (nonatomic, strong) NSMutableArray<NSString *> *locationQueries;
@end
@implementation FixtureLocationMusicSource
- (instancetype)init {
    if ((self = [super init])) _locationQueries = [NSMutableArray new];
    return self;
}
- (BOOL)trackHasLocalLocation:(NSString *)identifier known:(BOOL *)known {
    [self.locationQueries addObject:identifier];
    id value = self.locationStates[identifier];
    BOOL available = [value isKindOfClass:NSNumber.class];
    if (known) *known = available;
    return available && [value boolValue];
}
@end

// A local stand-in for SBElementArray's getter batching. It deliberately has no
// SBApplication ancestry and cannot send Apple Events.
@interface FixtureScriptCollection : NSObject
@property (nonatomic, copy) NSArray *objects;
@property (nonatomic) BOOL omitMissingPlayedDates;
@property (nonatomic) NSUInteger playedDateBulkReads;
@property (nonatomic) BOOL omitMissingDateAdded;
@property (nonatomic) NSUInteger dateAddedBulkReads;
@property (nonatomic) BOOL returnPlainFilteredArray;
@property (nonatomic) NSUInteger getterBatchCalls;
@property (nonatomic) NSUInteger canonicalGetCalls;
@property (nonatomic) NSUInteger indexedReads;
@property (nonatomic, strong) FixtureScriptCollection *lastFilteredCollection;
+ (instancetype)collection:(NSArray *)objects;
- (NSArray *)arrayByApplyingSelector:(SEL)selector;
- (id)filteredArrayUsingPredicate:(NSPredicate *)predicate;
- (id)objectAtIndex:(NSUInteger)index;
- (NSArray *)get;
@end
@implementation FixtureScriptCollection
+ (instancetype)collection:(NSArray *)objects {
    FixtureScriptCollection *collection = [self new]; collection.objects = objects; return collection;
}
- (NSArray *)arrayByApplyingSelector:(SEL)selector {
    self.getterBatchCalls++;
    BOOL playedDate = selector == @selector(playedDate) && self.omitMissingPlayedDates;
    BOOL dateAdded = selector == @selector(dateAdded) && self.omitMissingDateAdded;
    if (playedDate || dateAdded) {
        if (playedDate) self.playedDateBulkReads++;
        else self.dateAddedBulkReads++;
        NSString *key = playedDate ? @"playedDate" : @"dateAdded";
        NSMutableArray *dates = [NSMutableArray new];
        for (id object in self.objects) {
            id date = [object valueForKey:@"metadata"][key];
            if (date && date != NSNull.null) [dates addObject:date];
        }
        return dates;
    }
    return [self.objects valueForKey:NSStringFromSelector(selector)];
}
- (id)filteredArrayUsingPredicate:(NSPredicate *)predicate {
    FixtureScriptCollection *filtered = [FixtureScriptCollection collection:[self.objects filteredArrayUsingPredicate:predicate]];
    filtered.omitMissingPlayedDates = self.omitMissingPlayedDates;
    filtered.omitMissingDateAdded = self.omitMissingDateAdded;
    self.lastFilteredCollection = filtered;
    return self.returnPlainFilteredArray ? filtered.objects : filtered;
}
- (id)objectAtIndex:(NSUInteger)index { self.indexedReads++; return self.objects[index]; }
- (NSArray *)get { self.canonicalGetCalls++; return self.objects; }
@end

@interface FixtureScriptItem : NSObject
@property (nonatomic, copy) NSString *persistentID;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, strong) id specialKind;
@property (nonatomic, strong) id kind;
@property (nonatomic, strong) FixtureScriptCollection *libraryPlaylists;
@property (nonatomic, strong) FixtureScriptCollection *tracks;
@end
@implementation FixtureScriptItem @end

@interface FixtureScriptApplication : NSObject
@property (nonatomic, strong) FixtureScriptCollection *playlists;
@property (nonatomic, strong) FixtureScriptCollection *sources;
@property (nonatomic, strong) FixtureScriptCollection *tracks;
@end
@implementation FixtureScriptApplication @end

@interface FixtureScriptArtwork : NSObject
@property (nonatomic, strong) NSData *rawData;
@end
@implementation FixtureScriptArtwork @end

@interface FixtureScriptTrack : NSObject
@property (nonatomic, strong) NSMutableDictionary *metadata;
@property (nonatomic, strong) FixtureScriptCollection *artworks;
@property (nonatomic) NSUInteger individualPlayedDateReads;
@property (nonatomic) NSUInteger individualDateAddedReads;
@property (nonatomic, readonly) NSString *persistentID;
@property (nonatomic, readonly) NSNumber *playedCount;
@property (nonatomic, readonly) id playedDate;
@property (nonatomic, readonly) id dateAdded;
@end
@implementation FixtureScriptTrack
- (NSString *)persistentID { return self.metadata[@"id"]; }
- (NSNumber *)playedCount { return self.metadata[@"playedCount"] ?: @0; }
- (id)playedDate { self.individualPlayedDateReads++; return self.metadata[@"playedDate"]; }
- (id)dateAdded { self.individualDateAddedReads++; return self.metadata[@"dateAdded"]; }
- (id)valueForUndefinedKey:(NSString *)key { return self.metadata[key]; }
@end

@interface FixtureScriptFileTrack : FixtureScriptTrack
@property (nonatomic, strong) id location;
@end
@implementation FixtureScriptFileTrack @end

static NSUInteger assertions, failures, caseNumber;
static NSString *fixtureRoot;
static NSData *validImage;

static void check(BOOL condition, NSString *message) {
    assertions++;
    printf("%s %s\n", condition ? "PASS" : "FAIL", message.UTF8String);
    if (!condition) failures++;
}
static BOOL await(BOOL (^ready)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:6];
    while (!ready() && deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return ready();
}
static void drain(void) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:0.08];
    while (deadline.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
}
static NSData *imageData(void) {
    CGColorSpaceRef colorSpace = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, 24, 24, 8, 0, colorSpace,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    CGContextSetRGBFillColor(context, 0.2, 0.4, 0.7, 1);
    CGContextFillRect(context, CGRectMake(0, 0, 24, 24));
    CGImageRef image = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    NSMutableData *data = [NSMutableData new];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(destination, image, NULL);
    BOOL success = CGImageDestinationFinalize(destination);
    CFRelease(destination); CGImageRelease(image);
    return success ? data : nil;
}
static NSMutableDictionary *track(NSString *identifier, NSString *album) {
    return [@{@"id": identifier, @"album": album, @"albumArtist": @"Fixture Artist", @"artist": @"Fixture Artist",
        @"compilation": @NO, @"year": @2026, @"favorited": @NO, @"albumFavorited": @NO,
        @"cloudStatus": @(MusicEClSUnknown), @"dateAdded": NSDate.distantPast,
        @"playedDate": NSDate.distantPast, @"mediaKind": @(MusicEMdKSong)} mutableCopy];
}
static AppleMusicLibrary *provider(Preferences *preferences, id<AppleMusicLibraryDataSource> source) {
    NSString *path = [fixtureRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"cache-%lu", (unsigned long)++caseNumber]];
    AppleMusicArtworkStore *store = [[AppleMusicArtworkStore alloc] initWithDirectory:[NSURL fileURLWithPath:path isDirectory:YES]];
    return [[AppleMusicLibrary alloc] initWithPreferences:preferences source:source artworkStore:store];
}
static Preferences *settings(NSUInteger mode) {
    Preferences *preferences = [Preferences new];
    preferences.mode = mode; preferences.appleMusicLimit = 5000;
    preferences.appleMusicPlaylistID = @"fixture-playlist";
    preferences.appleMusicLibraryID = @"previous-library";
    preferences.artworks = @[@"previous-artwork-fixture"];
    preferences.artworkSourceIdentifier = @"previous-source";
    return preferences;
}
static NSArray<Artwork *> *fetch(AppleMusicLibrary *library, NSError **failure) {
    __block BOOL done = NO;
    __block NSArray *artworks;
    __block NSError *error;
    [library fetchArtworkWithProgress:nil completion:^(NSArray *result, NSError *problem) {
        check(NSThread.isMainThread, @"Fetch completion is delivered on main");
        artworks = result; error = problem; done = YES;
    }];
    check(await(^BOOL { return done; }), @"Fetch reaches a terminal completion");
    if (failure) *failure = error;
    return artworks;
}
static NSSet *albumNames(NSArray<Artwork *> *artworks) {
    return [NSSet setWithArray:[artworks valueForKey:@"album"]];
}
static BOOL safeQueryDiagnostics(NSDictionary *info) {
    if (![info isKindOfClass:NSDictionary.class] || !info.count) return NO;
    NSSet *keys = [NSSet setWithArray:@[@"stage", @"queryMode", @"elapsedMs", @"getterBatches", @"collectionType",
        @"batchElapsedMs", @"valueCount", @"dateIDCount", @"dateValueCount", @"fallbackReads", @"eventErrorCode",
        @"getterStrategy", @"exceptionType", @"filteredCollectionType"]];
    for (id key in info) {
        if (![keys containsObject:key]) return NO;
        id value = info[key];
        if (![value isKindOfClass:NSString.class] && ![value isKindOfClass:NSNumber.class]) return NO;
    }
    NSString *text = info.description;
    return ![text containsString:@"PRIVATE_FIXTURE"] && ![text containsString:@"plain-played-"] &&
        ![text containsString:@"PLAIN_FILTERED_ARRAY_LIBRARY"] && ![text containsString:@"Fixture Plain Played"] &&
        ![text containsString:@"file://"] && ![text containsString:@"/Users/"];
}

static void testGroupingAndModes(void) {
    NSMutableDictionary *albumFavorite = track(@"album-favorite", @"Fixture Album Favorite");
    albumFavorite[@"albumFavorited"] = @YES;
    NSMutableDictionary *songFavorite = track(@"song-favorite", @"Fixture Song Favorite");
    songFavorite[@"favorited"] = @YES;
    NSMutableDictionary *plain = track(@"plain", @"Fixture Plain");
    NSArray *tracks = @[albumFavorite, songFavorite, plain];
    for (NSUInteger mode = 6; mode <= 9; mode++) {
        FixtureMusicSource *source = [FixtureMusicSource new]; source.tracks = tracks;
        source.images = @{@"album-favorite": validImage, @"song-favorite": validImage, @"plain": validImage};
        Preferences *preferences = settings(mode);
        AppleMusicLibrary *library = provider(preferences, source);
        NSError *error;
        NSArray *result = fetch(library, &error);
        check(!error, [NSString stringWithFormat:@"Mode %lu succeeds", (unsigned long)mode]);
        NSSet *expected = mode == 7 ? [NSSet setWithObject:@"Fixture Album Favorite"] :
            mode == 8 ? [NSSet setWithObject:@"Fixture Song Favorite"] :
            [NSSet setWithArray:@[@"Fixture Album Favorite", @"Fixture Song Favorite", @"Fixture Plain"]];
        check([albumNames(result) isEqualToSet:expected], [NSString stringWithFormat:@"Mode %lu applies its own favorite filter", (unsigned long)mode]);
        check(mode == 9 ? [source.lastPlaylistID isEqualToString:@"fixture-playlist"] : source.lastPlaylistID == nil,
            @"Only selected-playlist mode forwards the playlist identifier");
        check([preferences.artworks isEqualToArray:@[@"previous-artwork-fixture"]] &&
            [preferences.artworkSourceIdentifier isEqualToString:@"previous-source"] &&
            [preferences.appleMusicLibraryID isEqualToString:@"previous-library"],
            @"Provider does not mutate preferences or publish source/library provenance");
        check([library.libraryIdentifier isEqualToString:@"fixture-library-A"], @"Successful fetch exposes verified library identity");
        for (Artwork *artwork in result) check(artwork.artworkUrl.isFileURL &&
            [NSFileManager.defaultManager fileExistsAtPath:artwork.artworkUrl.path], @"Returned artwork exists as a cached local file");
    }
    FixtureMusicSource *source = [FixtureMusicSource new];
    NSMutableDictionary *sameA = track(@"same-a", @"Fixture Group");
    NSMutableDictionary *sameB = track(@"same-b", @" fixture group ");
    sameB[@"albumArtist"] = @" fixture artist ";
    NSMutableDictionary *differentYear = track(@"different-year", @"Fixture Group"); differentYear[@"year"] = @2025;
    NSMutableDictionary *compilationA = track(@"compilation-a", @"Fixture Collection"); compilationA[@"albumArtist"] = @"";
    compilationA[@"compilation"] = @YES; compilationA[@"artist"] = @"Fixture Performer A";
    NSMutableDictionary *compilationB = track(@"compilation-b", @"Fixture Collection"); compilationB[@"albumArtist"] = @"";
    compilationB[@"compilation"] = @YES; compilationB[@"artist"] = @"Fixture Performer B";
    NSMutableDictionary *notCompilation = track(@"not-compilation", @"Fixture Collection");
    notCompilation[@"albumArtist"] = @"Various Artists";
    NSMutableDictionary *video = track(@"video", @"Fixture Video"); video[@"mediaKind"] = @(MusicEMdKMusicVideo);
    source.tracks = @[sameA, sameB, differentYear, compilationA, compilationB, notCompilation, video];
    NSMutableDictionary *images = [NSMutableDictionary new]; for (NSDictionary *record in source.tracks) images[record[@"id"]] = validImage;
    source.images = images;
    NSArray *result = fetch(provider(settings(6), source), NULL);
    check(result.count == 4, @"Grouping normalizes names, retains year/compilation boundaries, and excludes videos");
    NSPredicate *various = [NSPredicate predicateWithFormat:@"artist == %@", @"Various Artists"];
    check([result filteredArrayUsingPredicate:various].count == 2, @"Compilation tracks with different performers share one album artist");
}

static void testRecency(void) {
    NSDate *now = NSDate.date;
    for (NSUInteger mode = 10; mode <= 11; mode++) {
        NSString *dateKey = mode == 10 ? @"dateAdded" : @"playedDate";
        NSMutableDictionary *newest = track(@"newest", @"Fixture Newest"); newest[dateKey] = [now dateByAddingTimeInterval:-86400];
        NSMutableDictionary *older = track(@"older", @"Fixture Older"); older[dateKey] = [now dateByAddingTimeInterval:-89 * 86400];
        NSMutableDictionary *expired = track(@"expired", @"Fixture Expired"); expired[dateKey] = [now dateByAddingTimeInterval:-91 * 86400];
        FixtureMusicSource *source = [FixtureMusicSource new]; source.tracks = @[expired, older, newest];
        source.images = @{@"newest": validImage, @"older": validImage, @"expired": validImage};
        Preferences *preferences = settings(mode);
        NSArray *result = fetch(provider(preferences, source), NULL);
        check([[result valueForKey:@"album"] isEqualToArray:@[@"Fixture Newest", @"Fixture Older"]],
            [NSString stringWithFormat:@"Mode %lu uses a 90-day cutoff and newest-first ordering", (unsigned long)mode]);
        preferences.appleMusicLimit = 1;
        NSArray *limited = fetch(provider(preferences, source), NULL);
        check(limited.count == 1 && [((Artwork *)limited.firstObject).album isEqualToString:@"Fixture Newest"],
            @"Album limit is applied after recency sorting");
    }
}

static void testFallbacksAndFailures(void) {
    FixtureMusicSource *source = [FixtureMusicSource new];
    source.tracks = @[track(@"missing", @"Fixture Fallback"), track(@"invalid", @"Fixture Fallback"), track(@"valid", @"Fixture Fallback")];
    source.images = @{@"invalid": [@"not-an-image" dataUsingEncoding:NSUTF8StringEncoding], @"valid": validImage};
    __block BOOL progressMain = YES; __block NSUInteger progressCalls = 0, lastCompleted = 0, lastTotal = 0;
    AppleMusicLibrary *library = provider(settings(6), source);
    __block BOOL done = NO; __block NSArray *result; __block NSError *error;
    [library fetchArtworkWithProgress:^(NSUInteger completed, NSUInteger total) {
        progressMain &= NSThread.isMainThread; progressCalls++; lastCompleted = completed; lastTotal = total;
    } completion:^(NSArray *artworks, NSError *failure) { result = artworks; error = failure; done = YES; }];
    check(await(^BOOL { return done; }), @"Artwork fallback reaches completion");
    check(!error && result.count == 1 && [source.requestedArtworkIDs isEqualToArray:@[@"missing", @"invalid", @"valid"]],
        @"Missing and malformed first artwork try other tracks in the same album");
    check(progressMain && progressCalls >= 2 && lastCompleted == 1 && lastTotal == 1, @"Progress is main-thread and reaches all selected albums");
    FixtureMusicSource *empty = [FixtureMusicSource new];
    NSError *emptyError; NSArray *emptyResult = fetch(provider(settings(6), empty), &emptyError);
    check(!emptyError && emptyResult != nil && emptyResult.count == 0, @"Valid empty library succeeds with an empty result");
    FixtureMusicSource *missing = [FixtureMusicSource new]; missing.tracks = @[track(@"unreadable", @"Fixture Missing")];
    AppleMusicLibrary *missingLibrary = provider(settings(6), missing);
    NSError *missingError; NSArray *missingResult = fetch(missingLibrary, &missingError);
    check(!missingResult && missingError.code == AppleMusicLibraryErrorArtworkUnavailable,
        @"Albums with no readable art produce a distinct artwork-unavailable error");
    check(missingLibrary.libraryIdentifier == nil, @"Failed artwork import does not publish a new library identity");
    FixtureMusicSource *denied = [FixtureMusicSource new]; denied.trackError = [NSError errorWithDomain:AppleMusicLibraryErrorDomain
        code:AppleMusicLibraryErrorPermissionDenied userInfo:nil];
    NSError *deniedError; fetch(provider(settings(6), denied), &deniedError);
    check(deniedError.code == AppleMusicLibraryErrorPermissionDenied, @"Permission denial remains distinct from an empty library");
    FixtureMusicSource *changed = [FixtureMusicSource new]; changed.changeLibraryOnVerification = YES;
    changed.tracks = @[track(@"changed", @"Fixture Changed")]; changed.images = @{@"changed": validImage};
    AppleMusicLibrary *changedLibrary = provider(settings(6), changed);
    NSError *changedError; fetch(changedLibrary, &changedError);
    check(changedError.code == AppleMusicLibraryErrorLibraryChanged && changedLibrary.libraryIdentifier == nil,
        @"A library switch during export rejects the result before exposing new provenance");
    FixtureMusicSource *retained = [FixtureMusicSource new];
    retained.tracks = @[track(@"retained", @"Fixture Retained")]; retained.images = @{@"retained": validImage};
    Preferences *retainedPreferences = settings(6);
    AppleMusicLibrary *retainedLibrary = provider(retainedPreferences, retained);
    fetch(retainedLibrary, NULL);
    NSDictionary *previousStatistics = retainedLibrary.statistics;
    retained.libraryCalls = 0; retained.libraryIdentifiers = @[@"fixture-library-B", @"fixture-library-C"];
    NSError *retainedError; fetch(retainedLibrary, &retainedError);
    check(retainedError.code == AppleMusicLibraryErrorLibraryChanged &&
        [retainedLibrary.libraryIdentifier isEqualToString:@"fixture-library-A"] &&
        [retainedLibrary.statistics isEqualToDictionary:previousStatistics],
        @"Failed later refresh preserves the previous verified identity and statistics");
    check([retainedPreferences.appleMusicLibraryID isEqualToString:@"previous-library"] &&
        [retainedPreferences.artworks isEqualToArray:@[@"previous-artwork-fixture"]],
        @"Rejected refresh never mutates persisted-library or artwork preferences");
    for (NSUInteger mode = 5; mode <= 9; mode += 4) {
        FixtureMusicSource *invalid = [FixtureMusicSource new];
        Preferences *invalidPreferences = settings(mode); invalidPreferences.appleMusicPlaylistID = @"";
        NSError *invalidError; fetch(provider(invalidPreferences, invalid), &invalidError);
        check(invalidError.code == AppleMusicLibraryErrorInvalidResponse && invalid.libraryCalls == 0,
            mode == 5 ? @"Reserved legacy source is rejected before Music access" :
                @"Missing selected-playlist identifier is rejected before Music access");
    }
}

static void testProbeAndPlaylists(void) {
    FixtureMusicSource *source = [FixtureMusicSource new];
    NSMutableArray *tracks = [NSMutableArray new]; NSMutableDictionary *images = [NSMutableDictionary new];
    for (NSUInteger index = 0; index < 8; index++) {
        NSString *identifier = [NSString stringWithFormat:@"probe-%lu", (unsigned long)index];
        NSMutableDictionary *record = track(identifier, [NSString stringWithFormat:@"Fixture Probe %lu", (unsigned long)index]);
        if (index < 6) record[@"cloudStatus"] = @(MusicEClSSubscription);
        [tracks addObject:record]; images[identifier] = validImage;
    }
    source.tracks = tracks; source.images = images;
    Preferences *preferences = settings(6); AppleMusicLibrary *library = provider(preferences, source);
    __block BOOL done = NO, main = NO; __block NSDictionary *counts; __block NSError *failure;
    [library probeLibraryWithCompletion:^(NSDictionary *result, NSError *error) { counts = result; failure = error; main = NSThread.isMainThread; done = YES; }];
    check(await(^BOOL { return done; }) && main && !failure, @"Count-only probe completes on main without a live library");
    check([counts[@"tracks"] unsignedIntegerValue] == 8 && [counts[@"albums"] unsignedIntegerValue] == 8 &&
        [counts[@"cloudTracks"] unsignedIntegerValue] == 6 && [counts[@"playlists"] unsignedIntegerValue] == 1,
        @"Probe returns sanitized track, album, playlist, and cloud counts");
    check(source.requestedArtworkIDs.count == 5 && [counts[@"artworkSamples"] unsignedIntegerValue] == 5,
        @"Quick probe requests at most five artwork samples");
    check([counts[@"audioLocationUnknownSamples"] unsignedIntegerValue] == 5 &&
        [counts[@"cloudSamplesWithoutLocalAudio"] unsignedIntegerValue] == 0,
        @"Sources without a location capability report unknown samples rather than claim cloud-only audio");
    check([[NSSet setWithArray:source.requestedArtworkIDs] isSubsetOfSet:[NSSet setWithArray:@[@"probe-0", @"probe-1", @"probe-2", @"probe-3", @"probe-4", @"probe-5"]]],
        @"Probe prioritizes cloud artwork candidates");
    NSString *directory = [fixtureRoot stringByAppendingPathComponent:[NSString stringWithFormat:@"cache-%lu", (unsigned long)caseNumber]];
    check(![NSFileManager.defaultManager fileExistsAtPath:directory], @"Count-only probe writes no artwork cache files");
    done = NO; __block NSArray *playlists;
    [library loadPlaylistsWithCompletion:^(NSArray *result, NSError *error) { playlists = result; failure = error; done = YES; main &= NSThread.isMainThread; }];
    check(await(^BOOL { return done; }) && main && !failure && [playlists isEqualToArray:source.playlists], @"Playlist discovery returns stable identifiers and names on main");
}

static void testCancellation(void) {
    FixtureMusicSource *source = [FixtureMusicSource new]; source.tracks = @[track(@"held", @"Fixture Held")];
    source.images = @{@"held": validImage}; source.holdNextTracks = YES;
    AppleMusicLibrary *library = provider(settings(6), source);
    __block NSUInteger firstCalls = 0, secondCalls = 0; __block NSError *firstError, *secondError;
    [library fetchArtworkWithProgress:nil completion:^(NSArray *result, NSError *error) { firstCalls++; firstError = error; }];
    check(await(^BOOL { return source.enteredHeldTracks; }), @"Cancellation fixture holds the first background read");
    [library fetchArtworkWithProgress:nil completion:^(NSArray *result, NSError *error) { secondCalls++; secondError = error; }];
    check(await(^BOOL { return firstCalls == 1; }) && firstError.code == AppleMusicLibraryErrorCancelled,
        @"Superseding a held refresh delivers one cancellation completion");
    dispatch_semaphore_signal(source.releaseTracks);
    check(await(^BOOL { return secondCalls == 1; }) && !secondError, @"New refresh succeeds after superseded work exits");
    drain();
    check(firstCalls == 1 && secondCalls == 1, @"Late superseded work cannot deliver a second terminal callback");
    source.enteredHeldTracks = NO; source.holdNextTracks = YES;
    __block NSUInteger stoppedCalls = 0; __block NSError *stoppedError;
    [library fetchArtworkWithProgress:nil completion:^(NSArray *result, NSError *error) { stoppedCalls++; stoppedError = error; }];
    check(await(^BOOL { return source.enteredHeldTracks; }), @"Stop fixture holds a background read");
    [library cancel]; [library cancel];
    check(await(^BOOL { return stoppedCalls == 1; }) && stoppedError.code == AppleMusicLibraryErrorCancelled,
        @"Repeated cancel calls deliver only one cancellation completion");
    dispatch_semaphore_signal(source.releaseTracks);
    drain();
    check(stoppedCalls == 1, @"Released stopped work cannot publish a late success");
}

static FixtureScriptItem *scriptItem(NSString *identifier, OSType kind, BOOL source) {
    FixtureScriptItem *item = [FixtureScriptItem new];
    item.persistentID = identifier; item.name = @"PRIVATE_FIXTURE_TITLE_DO_NOT_LOG";
    if (source) item.kind = [NSAppleEventDescriptor descriptorWithEnumCode:kind];
    else item.specialKind = [NSAppleEventDescriptor descriptorWithEnumCode:kind];
    return item;
}
static id<AppleMusicLibraryDataSource> scriptAdapter(NSArray *playlists, NSArray *sources) {
    FixtureScriptApplication *application = [FixtureScriptApplication new];
    application.playlists = [FixtureScriptCollection collection:playlists];
    application.sources = [FixtureScriptCollection collection:sources];
    id adapter = [NSClassFromString(@"AMMusicSource") new];
    [adapter setValue:application forKey:@"application"];
    return adapter;
}

static void testScriptingDescriptorAdapter(void) {
    FixtureScriptItem *primary = scriptItem(@"PRIVATE_FIXTURE_LIBRARY_ID", MusicESpKLibrary, NO);
    id<AppleMusicLibraryDataSource> adapter = scriptAdapter(@[primary], @[]);
    NSError *error;
    NSString *primaryID = [adapter libraryIdentifierWithError:&error];
    check(!error && primaryID.length == 64 && ![primaryID containsString:@"PRIVATE_FIXTURE"],
        @"Scripting adapter decodes a primary-playlist enum descriptor and hashes its identifier");
    FixtureScriptItem *music = scriptItem(@"PRIVATE_FIXTURE_MUSIC_ID", MusicESpKMusic, NO);
    NSError *musicError;
    NSString *musicID = [scriptAdapter(@[music], @[]) libraryIdentifierWithError:&musicError];
    check(!musicError && musicID.length == 64, @"Scripting adapter recognizes the Music-playlist enum descriptor fallback");
    FixtureScriptItem *ordinary = scriptItem(@"PRIVATE_FIXTURE_PLAYLIST_ID", MusicESpKNone, NO);
    FixtureScriptItem *source = scriptItem(@"PRIVATE_FIXTURE_SOURCE_ID", MusicESrcLibrary, YES);
    source.libraryPlaylists = [FixtureScriptCollection collection:@[primary]];
    NSError *nestedError;
    NSString *nestedID = [scriptAdapter(@[ordinary], @[source]) libraryIdentifierWithError:&nestedError];
    check(!nestedError && [nestedID isEqualToString:primaryID],
        @"Scripting adapter finds a source-nested library playlist when app playlists have no primary");
    FixtureScriptItem *nonLibrarySource = scriptItem(@"PRIVATE_FIXTURE_OTHER_SOURCE_ID", 'kUnk', YES);
    NSError *missingError;
    NSString *missing = [scriptAdapter(@[ordinary], @[nonLibrarySource]) libraryIdentifierWithError:&missingError];
    NSDictionary *diagnostics = missingError.userInfo[@"diagnostics"];
    check(!missing && missingError.code == AppleMusicLibraryErrorInvalidResponse &&
        [missingError.userInfo[@"stage"] isEqualToString:@"library.noPrimaryPlaylist"],
        @"Missing primary library returns an explicit static diagnostic stage");
    check([diagnostics[@"sourceCount"] unsignedIntegerValue] == 1 &&
        [diagnostics[@"playlistKinds"][@"count"] unsignedIntegerValue] == 1 &&
        [diagnostics[@"playlistKinds"][@"enumCodes"] containsObject:@(MusicESpKNone)],
        @"Library-discovery diagnostics contain class/count/enum-code information");
    NSString *diagnosticText = missingError.userInfo.description;
    check(![diagnosticText containsString:@"PRIVATE_FIXTURE"] &&
        [[NSSet setWithArray:[diagnostics allKeys]] isEqualToSet:
            [NSSet setWithArray:@[@"playlistKinds", @"sourceKinds", @"sourceCount"]]],
        @"Discovery errors do not contain playlist names, library identifiers, or paths");

    NSMutableDictionary *descriptorTrack = track(@"descriptor-track", @"Fixture Descriptor Album");
    descriptorTrack[@"album"] = [NSAppleEventDescriptor descriptorWithString:@"Fixture Descriptor Album"];
    descriptorTrack[@"albumArtist"] = [NSAppleEventDescriptor descriptorWithString:@""];
    descriptorTrack[@"artist"] = [NSAppleEventDescriptor descriptorWithString:@"Fixture Descriptor Performer"];
    descriptorTrack[@"compilation"] = [NSAppleEventDescriptor descriptorWithBoolean:YES];
    descriptorTrack[@"year"] = [NSAppleEventDescriptor descriptorWithInt32:2026];
    descriptorTrack[@"favorited"] = [NSAppleEventDescriptor descriptorWithBoolean:YES];
    descriptorTrack[@"albumFavorited"] = [NSAppleEventDescriptor descriptorWithBoolean:YES];
    descriptorTrack[@"cloudStatus"] = [NSAppleEventDescriptor descriptorWithEnumCode:MusicEClSSubscription];
    descriptorTrack[@"mediaKind"] = [NSAppleEventDescriptor descriptorWithTypeCode:MusicEMdKSong];
    descriptorTrack[@"dateAdded"] = [NSAppleEventDescriptor descriptorWithDate:[NSDate dateWithTimeIntervalSinceNow:-86400]];
    descriptorTrack[@"playedDate"] = [NSAppleEventDescriptor descriptorWithDate:[NSDate dateWithTimeIntervalSinceNow:-86400]];
    for (NSNumber *mode in @[@6, @7, @8, @10, @11]) {
        FixtureMusicSource *fixture = [FixtureMusicSource new]; fixture.tracks = @[descriptorTrack];
        fixture.images = @{@"descriptor-track": validImage};
        NSError *descriptorError;
        NSArray<Artwork *> *artworks = fetch(provider(settings(mode.unsignedIntegerValue), fixture), &descriptorError);
        check(!descriptorError && artworks.count == 1 &&
            [artworks.firstObject.album isEqualToString:@"Fixture Descriptor Album"] &&
            [artworks.firstObject.artist isEqualToString:@"Various Artists"],
            [NSString stringWithFormat:@"Mode %@ accepts scripting string/enum/type/bool/integer/date descriptors", mode]);
    }
    FixtureMusicSource *fixture = [FixtureMusicSource new]; fixture.tracks = @[descriptorTrack];
    fixture.images = @{@"descriptor-track": validImage};
    AppleMusicLibrary *library = provider(settings(6), fixture);
    __block BOOL done = NO; __block NSDictionary *counts; __block NSError *probeError;
    [library probeLibraryWithCompletion:^(NSDictionary *result, NSError *failure) { counts = result; probeError = failure; done = YES; }];
    check(await(^BOOL { return done; }) && !probeError && [counts[@"cloudTracks"] unsignedIntegerValue] == 1 &&
        [counts[@"albums"] unsignedIntegerValue] == 1, @"Quick probe counts descriptor-valued cloud tracks and album metadata");
}

static void testSparsePlayedDates(void) {
    const NSUInteger trackCount = 3425, playedCount = 1193;
    NSMutableArray<FixtureScriptTrack *> *tracks = [NSMutableArray arrayWithCapacity:trackCount];
    FixtureScriptArtwork *artwork = [FixtureScriptArtwork new]; artwork.rawData = validImage;
    NSDate *recent = [NSDate dateWithTimeIntervalSinceNow:-86400];
    for (NSUInteger index = 0; index < trackCount; index++) {
        FixtureScriptTrack *fixture = [FixtureScriptTrack new];
        fixture.metadata = track([NSString stringWithFormat:@"sparse-fixture-%lu", (unsigned long)index],
            [NSString stringWithFormat:@"Fixture Sparse Album %lu", (unsigned long)index]);
        fixture.metadata[@"playedCount"] = index < playedCount ? @1 : @0;
        if (index < playedCount) fixture.metadata[@"playedDate"] = [NSAppleEventDescriptor descriptorWithDate:[recent dateByAddingTimeInterval:-(NSTimeInterval)index]];
        else [fixture.metadata removeObjectForKey:@"playedDate"];
        fixture.artworks = [FixtureScriptCollection collection:@[artwork]];
        [tracks addObject:fixture];
    }
    FixtureScriptCollection *collection = [FixtureScriptCollection collection:tracks];
    collection.omitMissingPlayedDates = YES;
    FixtureScriptItem *primary = scriptItem(@"SPARSE_FIXTURE_LIBRARY", MusicESpKLibrary, NO);
    id<AppleMusicLibraryDataSource> adapter = scriptAdapter(@[primary], @[]);
    FixtureScriptApplication *application = [(id)adapter valueForKey:@"application"];
    application.tracks = collection;
    [adapter setQueryMode:6];
    NSError *allError;
    NSArray<NSDictionary *> *all = [adapter tracksForPlaylistIdentifier:nil error:&allError];
    check(!allError && all.count == trackCount, @"All-album adapter accepts the 3425-track sparse-date library fixture");
    check(collection.playedDateBulkReads == 0 &&
        [[[tracks valueForKey:@"individualPlayedDateReads"] valueForKeyPath:@"@sum.self"] unsignedIntegerValue] == 0,
        @"All-album mode never requests optional played dates");
    check(collection.getterBatchCalls <= 20, @"All-album metadata uses bounded batched getters for 3425 tracks");

    // A probe for all-album preferences must reset a stale source query mode
    // and avoid fetching the optional column altogether.
    [adapter setQueryMode:11];
    AppleMusicLibrary *library = provider(settings(6), adapter);
    __block BOOL done = NO; __block NSError *probeError; __block NSDictionary *counts;
    [library probeLibraryWithCompletion:^(NSDictionary *result, NSError *error) { counts = result; probeError = error; done = YES; }];
    check(await(^BOOL { return done; }) && !probeError && [counts[@"tracks"] unsignedIntegerValue] == trackCount,
        @"Quick probe succeeds with 3425 tracks and only 1193 available play dates");
    check(collection.playedDateBulkReads == 0 && collection.lastFilteredCollection == nil,
        @"Quick probe resets query mode and never invokes a played-date getter");

    [adapter setQueryMode:11];
    NSError *playedError;
    NSArray<NSDictionary *> *played = [adapter tracksForPlaylistIdentifier:nil error:&playedError];
    NSUInteger mapped = 0;
    for (NSDictionary *record in played) if ([record[@"playedDate"] isKindOfClass:NSDate.class]) mapped++;
    check(!playedError && played.count == trackCount && mapped == playedCount,
        @"Recent-playback adapter maps only the 1193 played candidates by persistent identifier");
    check(collection.playedDateBulkReads == 0 && collection.lastFilteredCollection.objects.count == playedCount &&
        collection.lastFilteredCollection.playedDateBulkReads == 1,
        @"Played-date batching is restricted to the playedCount > 0 candidate collection");
    NSDate *expected = [tracks[100].metadata[@"playedDate"] dateValue];
    check([played[100][@"id"] isEqualToString:@"sparse-fixture-100"] &&
        [played[100][@"playedDate"] isEqualToDate:expected] && !played[playedCount][@"playedDate"],
        @"Aligned candidate dates remain attached to the correct track and never-played tracks stay undated");

    // Even played candidates can omit a date; the remaining vector must never
    // be zipped to IDs after its cardinality changes.
    [tracks[100].metadata removeObjectForKey:@"playedDate"];
    NSError *sparseError;
    NSArray<NSDictionary *> *sparse = [adapter tracksForPlaylistIdentifier:nil error:&sparseError];
    NSUInteger sparseMapped = 0, individualReads = 0;
    for (NSDictionary *record in sparse) if ([record[@"playedDate"] isKindOfClass:NSDate.class]) sparseMapped++;
    for (FixtureScriptTrack *fixture in tracks) individualReads += fixture.individualPlayedDateReads;
    check(!sparseError && sparseMapped == playedCount - 1 && !sparse[100][@"playedDate"],
        @"Sparse candidate fallback excludes the missing date instead of shifting the rest of the vector");
    check(individualReads == playedCount &&
        [sparse[101][@"playedDate"] isEqualToDate:[tracks[101].metadata[@"playedDate"] dateValue]] &&
        [sparse[playedCount - 1][@"playedDate"] isEqualToDate:[tracks[playedCount - 1].metadata[@"playedDate"] dateValue]],
        @"Sparse fallback uses identity-checked individual getters only for played candidates");
    check(collection.lastFilteredCollection.canonicalGetCalls == 1 && collection.lastFilteredCollection.indexedReads == 0,
        @"Sparse played-date fallback resolves the candidate collection once instead of reevaluating indexed filters");
}

static void testProbeAudioLocationCounts(void) {
    FixtureLocationMusicSource *source = [FixtureLocationMusicSource new];
    NSMutableArray *tracks = [NSMutableArray new]; NSMutableDictionary *images = [NSMutableDictionary new];
    for (NSUInteger index = 0; index < 6; index++) {
        NSString *identifier = [NSString stringWithFormat:@"audio-fixture-%lu", (unsigned long)index];
        NSMutableDictionary *record = track(identifier, [NSString stringWithFormat:@"Fixture Audio %lu", (unsigned long)index]);
        if (index < 3) record[@"cloudStatus"] = @(MusicEClSSubscription);
        [tracks addObject:record]; images[identifier] = validImage;
    }
    source.tracks = tracks; source.images = images;
    source.locationStates = @{@"audio-fixture-0": @NO, @"audio-fixture-1": @YES, @"audio-fixture-2": NSNull.null,
        @"audio-fixture-3": @NO, @"audio-fixture-4": NSNull.null, @"audio-fixture-5": @YES};
    AppleMusicLibrary *library = provider(settings(6), source);
    __block BOOL done = NO; __block NSDictionary *counts; __block NSError *error;
    [library probeLibraryWithCompletion:^(NSDictionary *result, NSError *failure) { counts = result; error = failure; done = YES; }];
    check(await(^BOOL { return done; }) && !error && [counts[@"artworkSamples"] unsignedIntegerValue] == 5,
        @"Mixed audio-location probe stays within its five-sample bound");
    check([counts[@"cloudSamplesWithoutLocalAudio"] unsignedIntegerValue] == 1 &&
        [counts[@"readableArtworkWithoutLocalAudio"] unsignedIntegerValue] == 1 &&
        [counts[@"audioLocationUnknownSamples"] unsignedIntegerValue] == 2,
        @"Probe distinguishes cloud absent/present/unknown locations without counting non-cloud missing audio");
    check([source.locationQueries isEqualToArray:@[@"audio-fixture-0", @"audio-fixture-1", @"audio-fixture-2", @"audio-fixture-3", @"audio-fixture-4"]],
        @"Audio-location existence is queried only for the sampled artwork candidates");
    NSMutableDictionary *missingImage = images.mutableCopy; [missingImage removeObjectForKey:@"audio-fixture-0"]; source.images = missingImage;
    done = NO;
    [library probeLibraryWithCompletion:^(NSDictionary *result, NSError *failure) { counts = result; error = failure; done = YES; }];
    check(await(^BOOL { return done; }) && !error && [counts[@"cloudSamplesWithoutLocalAudio"] unsignedIntegerValue] == 1 &&
        [counts[@"readableArtworkWithoutLocalAudio"] unsignedIntegerValue] == 0,
        @"Cloud-without-local-audio evidence claims readable artwork only when artwork bytes exist");

    id<AppleMusicLibraryDataSource> adapter = scriptAdapter(@[], @[]);
    NSMutableDictionary *proxies = [NSMutableDictionary new];
    NSArray *locations = @[NSNull.null, [NSAppleEventDescriptor nullDescriptor],
        [NSAppleEventDescriptor descriptorWithTypeCode:'msng'],
        [NSURL fileURLWithPath:@"/nonexistent-musaicfm-fixture/audio-not-present.m4a"],
        [NSAppleEventDescriptor descriptorWithDescriptorType:typeAlias data:[@"fixture" dataUsingEncoding:NSUTF8StringEncoding]],
        [NSAppleEventDescriptor descriptorWithDescriptorType:typeFileURL data:[@"file:///nonexistent-fixture.m4a" dataUsingEncoding:NSUTF8StringEncoding]],
        @"unsupported-location-value"];
    for (NSUInteger index = 0; index < locations.count; index++) {
        NSString *identifier = [NSString stringWithFormat:@"location-fixture-%lu", (unsigned long)index];
        FixtureScriptFileTrack *proxy = [FixtureScriptFileTrack new]; proxy.metadata = track(identifier, @"Fixture Location");
        proxy.location = locations[index]; proxies[identifier] = proxy;
    }
    FixtureScriptFileTrack *nilLocation = [FixtureScriptFileTrack new]; nilLocation.metadata = track(@"nil-location", @"Fixture Nil");
    proxies[@"nil-location"] = nilLocation;
    FixtureScriptTrack *unsupportedGetter = [FixtureScriptTrack new]; unsupportedGetter.metadata = track(@"no-location-getter", @"Fixture No Getter");
    proxies[@"no-location-getter"] = unsupportedGetter;
    [(id)adapter setValue:proxies forKey:@"tracksByID"];
    for (NSUInteger index = 0; index < locations.count; index++) {
        BOOL known = NO;
        BOOL local = [adapter trackHasLocalLocation:[NSString stringWithFormat:@"location-fixture-%lu", (unsigned long)index] known:&known];
        BOOL expectedKnown = index < 6, expectedLocal = index >= 3 && index < 6;
        check(known == expectedKnown && local == expectedLocal,
            [NSString stringWithFormat:@"Location adapter safely classifies fixture value %lu without resolving audio files", (unsigned long)index]);
    }
    BOOL known = NO;
    check(![adapter trackHasLocalLocation:@"nil-location" known:&known] && known,
        @"Nil public location getter is known absent");
    known = YES;
    check(![adapter trackHasLocalLocation:@"no-location-getter" known:&known] && !known,
        @"Unsupported public location getter stays unknown");
}

static void testOptionalAdditionDates(void) {
    FixtureScriptArtwork *image = [FixtureScriptArtwork new]; image.rawData = validImage;
    NSMutableArray<FixtureScriptTrack *> *subscriptionTracks = [NSMutableArray new];
    for (NSUInteger index = 0; index < 3; index++) {
        FixtureScriptTrack *fixture = [FixtureScriptTrack new];
        fixture.metadata = track([NSString stringWithFormat:@"subscription-outsider-%lu", (unsigned long)index],
            [NSString stringWithFormat:@"Fixture Subscription Album %lu", (unsigned long)index]);
        fixture.metadata[@"cloudStatus"] = @(MusicEClSSubscription);
        [fixture.metadata removeObjectForKey:@"dateAdded"];
        [fixture.metadata removeObjectForKey:@"playedDate"];
        fixture.artworks = [FixtureScriptCollection collection:@[image]];
        [subscriptionTracks addObject:fixture];
    }
    FixtureScriptCollection *subscription = [FixtureScriptCollection collection:subscriptionTracks];
    subscription.omitMissingDateAdded = YES; subscription.omitMissingPlayedDates = YES;
    FixtureScriptItem *primary = scriptItem(@"OPTIONAL_DATE_FIXTURE_LIBRARY", MusicESpKLibrary, NO);
    FixtureScriptItem *playlist = scriptItem(@"fixture-subscription-playlist", MusicESpKNone, NO);
    playlist.tracks = subscription;
    id<AppleMusicLibraryDataSource> adapter = scriptAdapter(@[primary, playlist], @[]);
    // These playlist tracks deliberately do not appear in the app's library
    // collection, just as a subscription playlist can include outside songs.
    FixtureScriptApplication *application = [(id)adapter valueForKey:@"application"];
    application.tracks = [FixtureScriptCollection collection:@[]];
    [adapter setQueryMode:9];
    NSError *playlistError;
    NSArray *playlistRecords = [adapter tracksForPlaylistIdentifier:@"fixture-subscription-playlist" error:&playlistError];
    check(!playlistError && playlistRecords.count == 3,
        @"Subscription playlist retains outside-library tracks with no addition or play dates");
    check(subscription.dateAddedBulkReads == 0 && subscription.playedDateBulkReads == 0,
        @"Selected-playlist metadata skips both optional date columns");
    Preferences *playlistPreferences = settings(9); playlistPreferences.appleMusicPlaylistID = @"fixture-subscription-playlist";
    NSError *fetchError;
    NSArray *playlistArtwork = fetch(provider(playlistPreferences, adapter), &fetchError);
    NSUInteger individualReads = 0;
    for (FixtureScriptTrack *fixture in subscriptionTracks)
        individualReads += fixture.individualDateAddedReads + fixture.individualPlayedDateReads;
    check(!fetchError && playlistArtwork.count == 3 && individualReads == 0 && subscription.dateAddedBulkReads == 0,
        @"Playlist artwork export succeeds without any optional-date getters on outside-library songs");

    NSMutableArray<FixtureScriptTrack *> *additionTracks = [NSMutableArray new];
    NSDate *now = NSDate.date;
    for (NSUInteger index = 0; index < 4; index++) {
        FixtureScriptTrack *fixture = [FixtureScriptTrack new];
        fixture.metadata = track([NSString stringWithFormat:@"addition-fixture-%lu", (unsigned long)index],
            [NSString stringWithFormat:@"Fixture Added Album %lu", (unsigned long)index]);
        if (index == 1) [fixture.metadata removeObjectForKey:@"dateAdded"];
        else fixture.metadata[@"dateAdded"] = [NSAppleEventDescriptor descriptorWithDate:
            [now dateByAddingTimeInterval:-((NSTimeInterval)(index == 3 ? 91 : index + 1)) * 86400]];
        [fixture.metadata removeObjectForKey:@"playedDate"];
        fixture.artworks = [FixtureScriptCollection collection:@[image]];
        [additionTracks addObject:fixture];
    }
    FixtureScriptCollection *additions = [FixtureScriptCollection collection:additionTracks];
    additions.omitMissingDateAdded = YES; additions.omitMissingPlayedDates = YES;
    application.tracks = additions;
    // The previous temporary provider has completed and released its weak
    // cancellation owner. Direct adapter calls install their own live check.
    [adapter setCancellationCheck:^BOOL { return NO; }];
    [adapter setQueryMode:10];
    NSError *additionError;
    NSArray<NSDictionary *> *records = [adapter tracksForPlaylistIdentifier:nil error:&additionError];
    check(!additionError && records.count == 4 && !records[1][@"dateAdded"] &&
        [records[2][@"dateAdded"] isEqualToDate:[additionTracks[2].metadata[@"dateAdded"] dateValue]] &&
        [records[3][@"dateAdded"] isEqualToDate:[additionTracks[3].metadata[@"dateAdded"] dateValue]],
        @"Sparse addition dates are joined by identity; the missing date never shifts neighboring records");
    individualReads = 0;
    for (FixtureScriptTrack *fixture in additionTracks) individualReads += fixture.individualDateAddedReads;
    check(additions.dateAddedBulkReads == 1 && individualReads == 4 && additions.playedDateBulkReads == 0,
        @"Recently-added sparse fallback uses only addition-date getters after one sparse batch");
    NSError *recentError;
    NSArray<Artwork *> *recent = fetch(provider(settings(10), adapter), &recentError);
    check(!recentError && [[recent valueForKey:@"album"] isEqualToArray:@[@"Fixture Added Album 0", @"Fixture Added Album 2"]],
        @"Recently-added albums exclude missing and old dates while keeping true recency order");
}

static void testProbeSelectedMode(void) {
    for (NSNumber *requested in @[@6, @7, @8, @9, @10, @11, @0, @5, @99]) {
        FixtureMusicSource *source = [FixtureMusicSource new];
        NSMutableDictionary *record = track(@"query-mode-fixture", @"Fixture Query Mode");
        record[@"albumFavorited"] = @YES; record[@"favorited"] = @YES;
        record[@"dateAdded"] = NSDate.date; record[@"playedDate"] = NSDate.date;
        source.tracks = @[record]; source.images = @{@"query-mode-fixture": validImage};
        source.queryMode = -1;
        AppleMusicLibrary *library = provider(settings(requested.unsignedIntegerValue), source);
        __block BOOL done = NO; __block NSError *error; __block NSDictionary *probeCounts;
        [library probeLibraryWithCompletion:^(NSDictionary *counts, NSError *failure) { probeCounts = counts; error = failure; done = YES; }];
        NSUInteger expected = requested.unsignedIntegerValue >= 6 && requested.unsignedIntegerValue <= 11 ? requested.unsignedIntegerValue : 6;
        check(await(^BOOL { return done; }) && !error && source.queryMode == (NSInteger)expected,
            [NSString stringWithFormat:@"Probe mode %@ uses selected Apple Music query or safe all-album legacy fallback", requested]);
        check([probeCounts[@"queryMode"] unsignedIntegerValue] == expected &&
            [probeCounts[@"selectedTracks"] unsignedIntegerValue] == 1,
            @"Probe result reports the exercised query mode and selected track count");
        if (expected == 9) check([source.lastPlaylistID isEqualToString:@"fixture-playlist"],
            @"Selected-playlist probe forwards the saved playlist identifier");
        check(safeQueryDiagnostics(library.debugInfo), @"Provider debug information contains only static query stages and count/timing fields");
    }
    FixtureMusicSource *source = [FixtureMusicSource new];
    NSMutableDictionary *recent = track(@"probe-recent", @"Fixture Probe Recent"); recent[@"playedDate"] = NSDate.date;
    NSMutableDictionary *old = track(@"probe-old", @"Fixture Probe Old"); old[@"playedDate"] = [NSDate dateWithTimeIntervalSinceNow:-91 * 86400];
    NSMutableDictionary *unplayed = track(@"probe-unplayed", @"Fixture Probe Unplayed"); unplayed[@"cloudStatus"] = @(MusicEClSSubscription);
    source.tracks = @[unplayed, old, recent]; source.images = @{@"probe-recent": validImage, @"probe-old": validImage, @"probe-unplayed": validImage};
    AppleMusicLibrary *library = provider(settings(11), source);
    __block BOOL done = NO; __block NSDictionary *counts; __block NSError *error;
    [library probeLibraryWithCompletion:^(NSDictionary *result, NSError *failure) { counts = result; error = failure; done = YES; }];
    check(await(^BOOL { return done; }) && !error && [counts[@"selectedTracks"] unsignedIntegerValue] == 1 &&
        [counts[@"albums"] unsignedIntegerValue] == 1, @"Recent-playback probe reports only albums inside its selected recency window");
    check([source.requestedArtworkIDs isEqualToArray:@[@"probe-recent"]],
        @"Recent-playback probe samples selected artwork and excludes old or never-played cloud tracks");
}

static void testPlainArrayPlayedCandidates(void) {
    NSMutableArray<FixtureScriptTrack *> *tracks = [NSMutableArray new];
    NSDate *date = [NSDate dateWithTimeIntervalSinceNow:-86400];
    for (NSUInteger index = 0; index < 3; index++) {
        FixtureScriptTrack *fixture = [FixtureScriptTrack new];
        fixture.metadata = track([NSString stringWithFormat:@"plain-played-%lu", (unsigned long)index],
            [NSString stringWithFormat:@"Fixture Plain Played %lu", (unsigned long)index]);
        fixture.metadata[@"playedCount"] = index < 2 ? @1 : @0;
        if (!index) fixture.metadata[@"playedDate"] = date;
        else [fixture.metadata removeObjectForKey:@"playedDate"];
        [tracks addObject:fixture];
    }
    FixtureScriptCollection *collection = [FixtureScriptCollection collection:tracks];
    collection.omitMissingPlayedDates = YES; collection.returnPlainFilteredArray = YES;
    FixtureScriptItem *primary = scriptItem(@"PLAIN_FILTERED_ARRAY_LIBRARY", MusicESpKLibrary, NO);
    id<AppleMusicLibraryDataSource> adapter = scriptAdapter(@[primary], @[]);
    FixtureScriptApplication *application = [(id)adapter valueForKey:@"application"];
    application.tracks = collection;
    [adapter setQueryMode:11];
    NSError *error;
    NSArray<NSDictionary *> *records = [adapter tracksForPlaylistIdentifier:nil error:&error];
    check(!error && records.count == 3 && [records[0][@"playedDate"] isEqualToDate:date] &&
        !records[1][@"playedDate"] && !records[2][@"playedDate"],
        @"Recent-playback filtering supports an ordinary NSArray of candidates with a missing optional date");
    check(tracks[0].individualPlayedDateReads > 0 && tracks[1].individualPlayedDateReads > 0 &&
        tracks[2].individualPlayedDateReads == 0,
        @"Plain-array fallback reads only played candidate dates and leaves never-played tracks untouched");
    NSDictionary *diagnostics = [adapter diagnosticInfo];
    check(safeQueryDiagnostics(diagnostics),
        @"Scripting adapter diagnostics exclude library identifiers, track identifiers, titles, and paths");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) return 2;
        fixtureRoot = [NSString stringWithUTF8String:argv[1]];
        validImage = imageData();
        check(validImage.length > 0, @"Generated a synthetic fixture image in memory");
        testGroupingAndModes(); testRecency(); testFallbacksAndFailures(); testProbeAndPlaylists(); testCancellation();
        testScriptingDescriptorAdapter();
        testSparsePlayedDates();
        testProbeAudioLocationCounts();
        testOptionalAdditionDates();
        testProbeSelectedMode();
        testPlainArrayPlayedCandidates();
        printf("\nApple Music provider assertions: %lu; failures: %lu\n", (unsigned long)assertions, (unsigned long)failures);
        puts("All sources were injected fixtures. No Music Apple Events, authorization, personal defaults, or network access occurred.");
        return failures ? 1 : 0;
    }
}
