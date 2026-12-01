#import <Foundation/Foundation.h>
#import "Manager.h"
#import "Parser.h"
#import "Artwork.h"
#import "Factory.h"
#import <objc/runtime.h>

// Deliberately do not link Constants.m or Preferences.m: fixtures must never use
// upstream credentials, local user defaults or the network.
NSString *const spotifyClientId = @"fixture-client";
NSString *const spotifySecretId = @"fixture-secret";
NSString *const spotifyRedirectUrl = @"fixture://spotify";
NSString *const lastFmId = @"fixture-lastfm";

static Preferences *fixturePreferences;
static NSUInteger saveCount;
static NSUInteger clearCount;
static NSError *fixturePersistenceError;
static void (^fixtureSaveInspector)(Preferences *);
static BOOL fixtureScreenSaverHost;
static BOOL fixtureUsesSharedSnapshot;
// This transport fixture intentionally omits the helper cache API. Manager's
// optional-selector guards preserve the focused legacy transport seam.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wincomplete-implementation"
@implementation Preferences
+ (BOOL)supportsSecureCoding { return YES; }
+ (Preferences *)preferences { return fixturePreferences; }
+ (NSURL *)sharedSnapshotURL { return nil; }
+ (BOOL)isScreenSaverHost { return fixtureScreenSaverHost; }
- (BOOL)usesSharedSnapshot { return fixtureUsesSharedSnapshot; }
- (NSError *)lastPersistenceError { return fixturePersistenceError; }
- (void)synchronize { [self save:nil]; }
- (BOOL)save:(NSError **)error {
    saveCount++;
    if (fixtureSaveInspector) fixtureSaveInspector(self);
    if (fixturePersistenceError) {
        if (error) *error = fixturePersistenceError;
        return NO;
    }
    return YES;
}
- (void)reload { }
- (void)validate { }
- (BOOL)saveLastfmAPIKey:(NSString *)apiKey error:(NSError **)error {
    if (fixturePersistenceError) {
        if (error) *error = fixturePersistenceError;
        return NO;
    }
    self.lastfmAPIKey = apiKey;
    return YES;
}
- (NSString *)selectedSourceIdentifier {
    if (self.mode == PreferencesModeLastFmUser) return [NSString stringWithFormat:@"lastfm:user:%@:%ld", self.lastfmUser, (long)self.lastfmWeekly];
    if (self.mode == PreferencesModeTag) return [NSString stringWithFormat:@"lastfm:tag:%@", self.lastfmTag];
    if (self.mode >= PreferencesModeAppleMusicLibrary && self.mode <= PreferencesModeAppleMusicRecentlyPlayed) {
        NSString *playlist = self.mode == PreferencesModeAppleMusicPlaylist ? self.appleMusicPlaylistID ?: @"" : @"";
        return [NSString stringWithFormat:@"applemusic:%lu:%@:%@:%ld", (unsigned long)self.mode,
                self.appleMusicLibraryID ?: @"", playlist, (long)self.appleMusicLimit];
    }
    return [NSString stringWithFormat:@"spotify:%lu", (unsigned long)self.mode];
}
- (BOOL)importLegacySettingsFromURL:(NSURL *)url error:(NSError **)error {
    if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFeatureUnsupportedError userInfo:nil];
    return NO;
}
- (void)clearSpotifyCredentials {
    clearCount++;
    self.spotifyCode = nil;
    self.spotifyToken = nil;
    self.spotifyRefresh = nil;
    self.spotifyUsesPKCE = NO;
}
- (void)clear {
    BOOL spotifyMode = self.mode >= PreferencesModeSpotifyUser && self.mode <= PreferencesModeSpotifyLikedSongs;
    if (spotifyMode || [self.artworkSourceIdentifier hasPrefix:@"spotify:"]) {
        self.artworks = @[];
        self.artworkSourceIdentifier = nil;
    }
    [self clearSpotifyCredentials];
    if (spotifyMode) self.mode = PreferencesModeLastFmUser;
}
- (instancetype)initWithCoder:(NSCoder *)coder { return [self init]; }
- (void)encodeWithCoder:(NSCoder *)coder { }
@end
#pragma clang diagnostic pop

// Opt-in double for Manager's helper-cache seam. The real cache/persistence
// implementation is exercised separately by source-artwork-cache-tests.
@interface CacheHookPreferences : Preferences
@property (nonatomic) NSUInteger cacheTransactions;
@property (nonatomic) NSUInteger successStamps;
@property (nonatomic) NSUInteger failureStamps;
@property (nonatomic, copy) NSString *lastSuccessSource;
@property (nonatomic, strong) NSDate *lastSuccessDate;
@property (nonatomic, copy) NSString *lastFailureSource;
@property (nonatomic, strong) NSError *lastFailureError;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDate *> *history;
@property (nonatomic, strong) NSMutableArray<NSString *> *invalidations;
@end
@implementation CacheHookPreferences
- (instancetype)init {
    if ((self = [super init])) { _history = [NSMutableDictionary dictionary]; _invalidations = [NSMutableArray array]; }
    return self;
}
- (BOOL)saveRefreshedArtworks:(NSArray *)artworks forSourceIdentifier:(NSString *)source atDate:(NSDate *)date error:(NSError **)error {
    self.cacheTransactions++;
    NSArray *previous = self.artworks;
    NSString *previousSource = self.artworkSourceIdentifier;
    self.artworks = artworks; self.artworkSourceIdentifier = source;
    if (![self save:error]) { self.artworks = previous; self.artworkSourceIdentifier = previousSource; return NO; }
    self.successStamps++;
    self.lastSuccessSource = source; self.lastSuccessDate = date;
    self.history[source] = date;
    return YES;
}
- (void)noteArtworkFailure:(NSError *)error forSourceIdentifier:(NSString *)source atDate:(NSDate *)date {
    self.failureStamps++;
    self.lastFailureSource = source; self.lastFailureError = error;
}
- (void)invalidateArtworkCacheForSourcePrefix:(NSString *)prefix {
    [self.invalidations addObject:prefix];
    for (NSString *source in self.history.allKeys.copy) if ([source hasPrefix:prefix]) [self.history removeObjectForKey:source];
}
@end

// This class intentionally shares the helper provider's runtime name. The real
// Apple Music implementation is not linked, so no Music framework, events,
// library, image cache or authorization can be touched by these fixtures.
@interface AppleMusicLibrary : NSObject
@property (nonatomic, strong) Preferences *preferences;
@property (nonatomic, copy) NSString *libraryIdentifier;
@property (nonatomic, copy) void (^fixtureProgress)(NSUInteger, NSUInteger);
@property (nonatomic, copy) void (^fixtureCompletion)(NSArray *, NSError *);
@property (nonatomic) BOOL cancelled;
- (instancetype)initWithPreferences:(Preferences *)preferences;
- (void)fetchArtworkWithProgress:(void (^)(NSUInteger, NSUInteger))progress completion:(void (^)(NSArray *, NSError *))completion;
- (void)cancel;
@end

static AppleMusicLibrary *lastMusicProvider;
static NSUInteger musicInitializations;
static NSUInteger musicFetches;
static NSUInteger musicCancellations;

@implementation AppleMusicLibrary
- (instancetype)initWithPreferences:(Preferences *)preferences {
    if ((self = [super init])) {
        self.preferences = preferences;
        self.libraryIdentifier = @"actual-fixture-library";
        musicInitializations++;
        lastMusicProvider = self;
    }
    return self;
}
- (void)fetchArtworkWithProgress:(void (^)(NSUInteger, NSUInteger))progress completion:(void (^)(NSArray *, NSError *))completion {
    self.fixtureProgress = progress;
    self.fixtureCompletion = completion;
    musicFetches++;
}
- (void)cancel { self.cancelled = YES; musicCancellations++; }
@end

@interface Manager (FixtureAccess)
+ (Class)appleMusicLibraryClass;
- (instancetype)initWithSession:(NSURLSession *)session preferences:(Preferences *)preferences;
- (void)performSpotifyToken:(NSString *)code codeVerifier:(NSString *)verifier completionHandler:(dispatch_block_t)completion andFailure:(void (^)(NSError *error))failure;
- (void)performSpotifyTokenRequest:(NSArray *)requests withCompletionHandler:(void (^)(NSArray *responses))completion andFailure:(void (^)(NSError *error))failure;
@end

@interface FixtureResponse : NSObject
@property NSInteger status;
@property NSData *data;
@property (nonatomic, strong) NSError *error;
@property NSTimeInterval delay;
+ (instancetype)status:(NSInteger)status object:(id)object;
@end
@implementation FixtureResponse
+ (instancetype)status:(NSInteger)status object:(id)object {
    FixtureResponse *result = [FixtureResponse new];
    result.status = status;
    result.data = [object isKindOfClass:NSData.class] ? object : [NSJSONSerialization dataWithJSONObject:object options:NSJSONWritingFragmentsAllowed error:nil];
    return result;
}
@end

// Encode the legacy field spelling and Spotify's former string URL type, while
// keeping the archived class name that existing preference archives contain.
@interface LegacyArtworkFixture : NSObject <NSCoding>
@end
@implementation LegacyArtworkFixture
- (Class)classForKeyedArchiver { return Artwork.class; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:@"Legacy album" forKey:@"name"];
    [coder encodeObject:@"Legacy artist" forKey:@"artist"];
    [coder encodeObject:@"https://api.spotify.test/legacy" forKey:@"url"];
    [coder encodeObject:[NSURL URLWithString:@"https://images.test/legacy.jpg"] forKey:@"artworkUrl"];
}
- (instancetype)initWithCoder:(NSCoder *)coder { return [self init]; }
@end

static FixtureResponse *(^fixtureHandler)(NSURLRequest *);
@interface FixtureProtocol : NSURLProtocol
@property BOOL stopped;
@end
@implementation FixtureProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return YES; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    FixtureResponse *fixture = fixtureHandler(self.request);
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(fixture.delay * NSEC_PER_SEC)), dispatch_get_main_queue(), ^{
        if (self.stopped) return;
        if (fixture.error) {
            [self.client URLProtocol:self didFailWithError:fixture.error];
            return;
        }
        NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:self.request.URL statusCode:fixture.status HTTPVersion:@"HTTP/1.1" headerFields:@{@"Content-Type": @"application/json"}];
        [self.client URLProtocol:self didReceiveResponse:response cacheStoragePolicy:NSURLCacheStorageNotAllowed];
        [self.client URLProtocol:self didLoadData:fixture.data];
        [self.client URLProtocolDidFinishLoading:self];
    });
}
- (void)stopLoading { self.stopped = YES; }
@end

static NSUInteger assertions;
static NSUInteger failures;
static void Check(BOOL condition, NSString *message) {
    @synchronized(FixtureProtocol.class) {
        assertions++;
        if (!condition) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); }
    }
}
static BOOL WaitFor(BOOL (^condition)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:5];
    while (!condition() && deadline.timeIntervalSinceNow > 0) {
        [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    }
    return condition();
}
static void Drain(void) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:0.08];
    while (deadline.timeIntervalSinceNow > 0) [[NSRunLoop mainRunLoop] runMode:NSDefaultRunLoopMode beforeDate:deadline];
}
static NSDictionary *Album(NSUInteger index) {
    return @{@"id": [NSString stringWithFormat:@"album-%lu", (unsigned long)index],
             @"name": [NSString stringWithFormat:@"Album %lu", (unsigned long)index],
             @"artists": @[@{@"name": @"Artist"}],
             @"href": [NSString stringWithFormat:@"https://api.spotify.test/albums/%lu", (unsigned long)index],
             @"images": @[@{@"width": @640, @"url": [NSString stringWithFormat:@"https://images.test/%lu-large.jpg", (unsigned long)index]},
                           @{@"width": @64, @"url": [NSString stringWithFormat:@"https://images.test/%lu-small.jpg", (unsigned long)index]},
                           @{@"width": @300, @"url": [NSString stringWithFormat:@"https://images.test/%lu.jpg", (unsigned long)index]}]};
}
static NSString *Query(NSURLRequest *request, NSString *key) {
    for (NSURLQueryItem *item in [NSURLComponents componentsWithURL:request.URL resolvingAgainstBaseURL:NO].queryItems) {
        if ([item.name isEqual:key]) return item.value;
    }
    return nil;
}
static NSDictionary *FormBody(NSURLRequest *request) {
    NSData *data = request.HTTPBody;
    if (!data && request.HTTPBodyStream) {
        NSInputStream *stream = request.HTTPBodyStream;
        NSMutableData *body = [NSMutableData data];
        [stream open];
        uint8_t bytes[1024];
        NSInteger length;
        while ((length = [stream read:bytes maxLength:sizeof bytes]) > 0) [body appendBytes:bytes length:(NSUInteger)length];
        [stream close];
        data = body;
    }
    NSString *body = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"";
    NSURLComponents *components = [NSURLComponents componentsWithString:[@"https://fixture.test/?" stringByAppendingString:body]];
    NSMutableDictionary *parameters = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *item in components.queryItems) if (item.value) parameters[item.name] = item.value;
    return parameters;
}
static Manager *NewManager(NSURLSession **session) {
    fixturePreferences = [Preferences new];
    fixturePreferences.spotifyToken = @"old-access";
    fixturePreferences.spotifyRefresh = @"old-refresh";
    fixturePreferences.lastfmUser = @"fixture-user";
    fixturePreferences.lastfmTag = @"fixture-tag";
    fixturePreferences.artworks = @[];
    fixturePreferences.artworkSourceIdentifier = @"fixture-old-owner";
    fixturePreferences.appleMusicLibraryID = @"requested-fixture-library";
    fixturePreferences.appleMusicPlaylistID = @"fixture-playlist";
    fixturePreferences.appleMusicPlaylistName = @"Fixture playlist";
    fixturePreferences.appleMusicLimit = 5000;
    saveCount = 0;
    clearCount = 0;
    fixturePersistenceError = nil;
    fixtureSaveInspector = nil;
    fixtureScreenSaverHost = NO;
    fixtureUsesSharedSnapshot = NO;
    lastMusicProvider = nil;
    musicInitializations = 0;
    musicFetches = 0;
    musicCancellations = 0;
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    configuration.protocolClasses = @[FixtureProtocol.class];
    *session = [NSURLSession sessionWithConfiguration:configuration delegate:nil delegateQueue:NSOperationQueue.mainQueue];
    return [[Manager alloc] initWithSession:*session preferences:fixturePreferences];
}
static NSArray *LastGood(void) {
    Artwork *artwork = [Artwork new];
    artwork.album = @"Last good album";
    artwork.artworkUrl = [NSURL URLWithString:@"https://images.test/last-good.jpg"];
    return @[artwork];
}

static Manager *NewCacheHookManager(NSURLSession **session) {
    Manager *manager = NewManager(session);
    CacheHookPreferences *cache = [CacheHookPreferences new];
    for (NSString *key in @[@"mode", @"spotifyToken", @"spotifyRefresh", @"lastfmUser", @"lastfmTag", @"lastfmWeekly",
        @"artworks", @"artworkSourceIdentifier", @"appleMusicLibraryID", @"appleMusicPlaylistID", @"appleMusicLimit"])
        [cache setValue:[fixturePreferences valueForKey:key] forKey:key];
    fixturePreferences = cache;
    [manager setValue:cache forKey:@"preferences"];
    return manager;
}

static NSError *PersistenceError(void);
static NSArray *MusicArtwork(void);
static NSURLRequest *DataRequest(NSString *suffix);

static void TestManagerCacheHooks(void) {
    NSURLSession *session;
    Manager *manager = NewCacheHookManager(&session);
    CacheHookPreferences *cache = (id)fixturePreferences;
    cache.mode = PreferencesModeLastFmUser; cache.lastfmWeekly = Weekly3Month;
    NSString *source = cache.selectedSourceIdentifier;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        return [FixtureResponse status:200 object:@{@"topalbums": @{@"album": @[]}}];
    };
    NSDate *started = NSDate.date;
    __block NSUInteger callbacks = 0;
    [manager performLastfmWeekly:^(NSArray *items) { callbacks++; Check(items.count == 0, @"cache hook accepts a successful empty source"); }
        andFailure:^(NSError *error) { callbacks++; Check(NO, @"valid empty cache-hook response succeeds"); }];
    Check(WaitFor(^BOOL{ return callbacks == 1; }), @"actual Manager cache-hook success completes");
    Check(cache.cacheTransactions == 1 && cache.successStamps == 1 && cache.failureStamps == 0,
          @"Manager delegates exactly one successful refresh transaction to the cache model");
    Check([cache.lastSuccessSource isEqual:source] && [cache.lastSuccessSource hasSuffix:@":3"],
          @"Manager success cache key retains the selected Last.fm username and period");
    Check([cache.lastSuccessDate timeIntervalSinceDate:started] >= 0 && cache.lastSuccessDate.timeIntervalSinceNow <= 0,
          @"Manager records a real fetch-completion date");
    NSDate *fetched = cache.lastSuccessDate;
    cache.rows = 7; cache.artworkTransitionStyles = MusaicArtworkTransitionSlideLeft;
    [cache save:nil];
    Check(cache.successStamps == 1 && cache.lastSuccessDate == fetched,
          @"ordinary settings save cannot warm Manager's last successful fetch date");
    [session invalidateAndCancel];

    for (NSNumber *persistence in @[@NO, @YES]) {
        manager = NewCacheHookManager(&session); cache = (id)fixturePreferences;
        cache.mode = PreferencesModeLastFmUser; source = cache.selectedSourceIdentifier;
        NSDate *oldDate = [NSDate dateWithTimeIntervalSinceNow:-1800];
        cache.history[source] = oldDate; cache.artworks = LastGood();
        NSArray *old = cache.artworks; NSString *oldOwner = cache.artworkSourceIdentifier;
        if (persistence.boolValue) fixturePersistenceError = PersistenceError();
        fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
            return persistence.boolValue ? [FixtureResponse status:200 object:@{@"topalbums": @{@"album": @[]}}] :
                [FixtureResponse status:503 object:@{@"error": @11}];
        };
        callbacks = 0;
        [manager performLastfmWeekly:^(NSArray *items) { callbacks++; Check(NO, @"failed refresh must not deliver cache success"); }
            andFailure:^(NSError *error) { callbacks++; }];
        Check(WaitFor(^BOOL{ return callbacks == 1; }), @"actual Manager failed cache-hook response completes");
        Check(cache.successStamps == 0 && cache.failureStamps == 1 && [cache.lastFailureSource isEqual:source] && cache.lastFailureError,
              @"provider and durable-save failures record one failure for the captured source");
        Check(cache.history[source] == oldDate && cache.artworks == old && [cache.artworkSourceIdentifier isEqual:oldOwner],
              @"failed forced refresh leaves old success date, artwork and ownership intact");
        Check(cache.cacheTransactions == (persistence.boolValue ? 1 : 0), @"transport failure never enters a success transaction");
        [session invalidateAndCancel];
    }

    manager = NewCacheHookManager(&session); cache = (id)fixturePreferences;
    cache.mode = PreferencesModeAppleMusicLibrary;
    callbacks = 0;
    [manager performAppleMusicLibraryWithProgress:nil completion:^(NSArray *items) { callbacks++; }
        andFailure:^(NSError *error) { callbacks++; Check(NO, @"Music success cache-hook response succeeds"); }];
    lastMusicProvider.fixtureCompletion(MusicArtwork(), nil);
    Check(callbacks == 1 && cache.successStamps == 1 && [cache.appleMusicLibraryID isEqual:@"actual-fixture-library"] &&
          [cache.lastSuccessSource isEqual:cache.selectedSourceIdentifier],
          @"Music success is cached only under the verified discovered library identity");
    [session invalidateAndCancel];

    manager = NewCacheHookManager(&session); cache = (id)fixturePreferences;
    cache.mode = PreferencesModeAppleMusicLibrary;
    [manager performAppleMusicLibraryWithProgress:nil completion:^(NSArray *items) { Check(NO, @"cancelled source cannot stamp success"); }
        andFailure:^(NSError *error) { Check(NO, @"obsolete cancellation callback cannot stamp a failure"); }];
    AppleMusicLibrary *cancelled = lastMusicProvider;
    [manager cancelAllRequests]; cancelled.fixtureCompletion(nil, PersistenceError());
    Check(cache.successStamps == 0 && cache.failureStamps == 0 && cache.cacheTransactions == 0,
          @"Manager discards cancelled late results before any positive or negative cache hook");
    [session invalidateAndCancel];

    for (NSNumber *musicSelected in @[@NO, @YES]) {
        manager = NewCacheHookManager(&session); cache = (id)fixturePreferences;
        cache.mode = musicSelected.boolValue ? PreferencesModeAppleMusicLibrary : PreferencesModeSpotifyUser;
        NSArray *owned = LastGood(); cache.artworks = owned;
        cache.artworkSourceIdentifier = musicSelected.boolValue ? @"applemusic:v1:6:owned-library::100" : @"spotify:2";
        NSDate *oldDate = [NSDate dateWithTimeIntervalSinceNow:-100];
        cache.history[@"spotify:2"] = oldDate; cache.history[@"spotify:4"] = oldDate;
        cache.history[@"lastfm:tag:fixture"] = oldDate; cache.history[@"applemusic:v1:6:owned-library::100"] = oldDate;
        fixtureSaveInspector = ^(Preferences *preferences) {
            Check(cache.history[@"spotify:2"] == nil && cache.history[@"spotify:4"] == nil &&
                  cache.history[@"lastfm:tag:fixture"] == oldDate && cache.history[@"applemusic:v1:6:owned-library::100"] == oldDate,
                  @"new Spotify grant invalidates all prior Spotify history before credential persistence");
            Check(musicSelected.boolValue ? preferences.artworks == owned : preferences.artworks.count == 0,
                  @"new grant preserves a known unrelated source but clears the previous Spotify account's active artwork");
        };
        fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
            return [FixtureResponse status:200 object:@{@"access_token": @"new-cache-account", @"refresh_token": @"new-cache-refresh"}];
        };
        callbacks = 0;
        [manager performSpotifyToken:@"new-code" codeVerifier:@"fixture-verifier" completionHandler:^{ callbacks++; }
            andFailure:^(NSError *error) { callbacks++; Check(NO, @"new grant cache-hook fixture succeeds"); }];
        Check(WaitFor(^BOOL{ return callbacks == 1; }), @"new grant with opt-in cache history completes");
        Check([cache.invalidations isEqualToArray:@[@"spotify:"]] && cache.successStamps == 0,
              @"new account grant invalidates history without inventing a fresh artwork date");
        [session invalidateAndCancel];
    }

    manager = NewCacheHookManager(&session); cache = (id)fixturePreferences;
    cache.mode = PreferencesModeSpotifyUser;
    NSDate *oldDate = [NSDate dateWithTimeIntervalSinceNow:-100]; source = cache.selectedSourceIdentifier;
    cache.history[source] = oldDate;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        if ([request.URL.path isEqual:@"/api/token"])
            return [FixtureResponse status:200 object:@{@"access_token": @"rotated-access", @"refresh_token": @"rotated-refresh"}];
        if ([[request valueForHTTPHeaderField:@"Authorization"] isEqual:@"Bearer old-access"])
            return [FixtureResponse status:401 object:@{@"error": @{@"status": @401}}];
        return [FixtureResponse status:200 object:@{@"ok": @YES}];
    };
    callbacks = 0;
    [manager performSpotifyTokenRequest:@[DataRequest(@"cache-rotation")] withCompletionHandler:^(NSArray *responses) { callbacks++; }
        andFailure:^(NSError *error) { callbacks++; Check(NO, @"token rotation fixture succeeds"); }];
    Check(WaitFor(^BOOL{ return callbacks == 1; }), @"ordinary token rotation completes with cache model enabled");
    Check(cache.history[source] == oldDate && !cache.invalidations.count && cache.successStamps == 0,
          @"ordinary token rotation preserves grant history without warming its fetch date");
    [session invalidateAndCancel];
}

static void TestPagination(NSUInteger count, BOOL releases, BOOL tracks) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.mode = releases ? PreferencesModeSpotifyReleases : tracks ? PreferencesModeSpotifyLikedSongs : PreferencesModeSpotifyUser;
    __block NSUInteger requests = 0;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        @synchronized(FixtureProtocol.class) { requests++; }
        NSString *expectedPath = releases ? @"/v1/browse/new-releases" : tracks ? @"/v1/me/tracks" : @"/v1/me/albums";
        Check([request.URL.path isEqual:expectedPath], @"pagination requests expected provider endpoint");
        NSUInteger offset = [Query(request, @"offset") integerValue];
        NSUInteger limit = [Query(request, @"limit") integerValue];
        Check(limit > 0 && limit <= 50, @"pagination uses a bounded page size");
        NSMutableArray *items = [NSMutableArray array];
        for (NSUInteger index = offset; index < MIN(offset + limit, count); index++) {
            NSDictionary *album = Album(index);
            [items addObject:releases ? album : tracks ? @{@"track": @{@"album": album}} : @{@"album": album}];
        }
        NSDictionary *page = @{@"items": items, @"total": @(count), @"limit": @(limit), @"offset": @(offset)};
        return [FixtureResponse status:200 object:releases ? @{@"albums": page} : page];
    };
    __block NSInteger callbacks = 0;
    __block NSArray *result;
    __block NSError *error;
    void (^done)(NSArray *) = ^(NSArray *items) { callbacks++; result = items; };
    void (^failed)(NSError *) = ^(NSError *failure) { callbacks++; error = failure; };
    if (releases) [manager performSpotifyReleases:done andFailure:failed];
    else if (tracks) [manager performSpotifyLikedSongs:done andFailure:failed];
    else [manager performSpotifyUserAlbums:done andFailure:failed];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"pagination completes including zero and one-page libraries");
    Drain();
    Check(error == nil, @"valid page response succeeds");
    Check(callbacks == 1, @"provider completes exactly once");
    Check(result.count == count, [NSString stringWithFormat:@"provider retains all %lu albums exactly once", (unsigned long)count]);
    Check(requests == MAX((NSUInteger)1, (count + 49) / 50), @"provider fetches each required page exactly once");
    Check([fixturePreferences.artworks isEqual:result], @"successful result becomes the cache");
    Check([fixturePreferences.artworkSourceIdentifier isEqual:fixturePreferences.selectedSourceIdentifier], @"Spotify cache records the selected source as its owner");
    [session invalidateAndCancel];
}

static void TestEmptyBatch(void) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) { Check(NO, @"empty batch never starts a request"); return [FixtureResponse status:200 object:@{}]; };
    __block NSUInteger callbacks = 0;
    [manager performSpotifyTokenRequest:@[] withCompletionHandler:^(NSArray *responses) { callbacks++; Check(responses.count == 0, @"empty batch returns no responses"); } andFailure:^(NSError *error) { callbacks++; Check(NO, @"empty batch succeeds"); }];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"empty batch completes");
    Check(callbacks == 1, @"empty batch completes once");
    [session invalidateAndCancel];
}

static void TestLastfmSuccess(BOOL tag, BOOL empty) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.mode = tag ? PreferencesModeTag : PreferencesModeLastFmUser;
    fixturePreferences.lastfmWeekly = Weekly7Days;
    fixturePreferences.lastfmAPIKey = @"fixture-custom-lastfm-api-key";
    NSDictionary *album = @{@"name": @"Last.fm album", @"artist": @{@"name": @"Artist"},
                            @"image": @[@{@"#text": @"https://images.test/lastfm-success.jpg"}]};
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        Check([Query(request, @"method").lowercaseString isEqual:tag ? @"tag.gettopalbums" : @"user.gettopalbums"], @"Last.fm selects the requested mode");
        Check([Query(request, @"api_key") isEqual:@"fixture-custom-lastfm-api-key"], @"Last.fm user and tag requests use the configured API key");
        if (!tag) Check([Query(request, @"period") isEqual:@"7day"], @"Last.fm includes the selected period");
        NSString *envelope = tag ? @"albums" : @"topalbums";
        return [FixtureResponse status:200 object:@{envelope: @{@"album": empty ? (id)@[] : album}}];
    };
    __block NSUInteger callbacks = 0;
    __block NSArray *result;
    void (^done)(NSArray *) = ^(NSArray *items) { callbacks++; result = items; };
    void (^failed)(NSError *) = ^(NSError *error) { callbacks++; Check(NO, @"valid Last.fm data succeeds"); };
    if (tag) [manager performLastfmTag:done andFailure:failed];
    else [manager performLastfmWeekly:done andFailure:failed];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"Last.fm valid response completes");
    Drain();
    Check(callbacks == 1 && result.count == (empty ? 0 : 1), @"Last.fm accepts empty arrays and single-object album responses");
    Check([fixturePreferences.artworks isEqual:result] && saveCount == 1, @"Last.fm caches valid responses once");
    Check([fixturePreferences.artworkSourceIdentifier isEqual:fixturePreferences.selectedSourceIdentifier], @"Last.fm cache records the selected source as its owner");
    [session invalidateAndCancel];
}

static void TestLastfmFactoryFallback(void) {
    NSArray *items = @[[NSURLQueryItem queryItemWithName:@"method" value:@"user.gettopalbums"]];
    Check([Query([Factory lastFmRequest:items], @"api_key") isEqual:lastFmId], @"the compatible Last.fm factory method retains the bundled fallback");
    Check([Query([Factory lastFmRequest:items apiKey:nil], @"api_key") isEqual:lastFmId], @"a missing Last.fm custom key uses the bundled fallback");
    Check([Query([Factory lastFmRequest:items apiKey:@"fixture-custom-lastfm-api-key"], @"api_key") isEqual:@"fixture-custom-lastfm-api-key"], @"the Last.fm factory accepts an explicit custom key");
}

static void TestLastfmProError(void) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.mode = PreferencesModeLastFmUser;
    NSString *customKey = @"fixture-private-lastfm-api-key";
    fixturePreferences.lastfmAPIKey = customKey;
    NSArray *cached = LastGood();
    fixturePreferences.artworks = cached;
    __block NSString *requestedURL;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        requestedURL = request.URL.absoluteString;
        Check([Query(request, @"api_key") isEqual:customKey], @"the failing Last.fm request uses the configured key");
        NSString *message = [NSString stringWithFormat:@"Pro required for key %@ at %@", customKey, requestedURL];
        return [FixtureResponse status:403 object:@{@"error": @33, @"message": message}];
    };
    __block NSUInteger callbacks = 0;
    __block NSUInteger successes = 0;
    __block NSError *failure;
    [manager performLastfmWeekly:^(NSArray *items) { callbacks++; successes++; } andFailure:^(NSError *error) { callbacks++; failure = error; }];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"Last.fm Pro requirement returns a result");
    Drain();
    NSString *expected = @"Last.fm requires the API key owner to have Pro. Add your own eligible API key in MusaicFM Preferences.";
    Check(callbacks == 1 && successes == 0 && [failure.localizedDescription isEqual:expected], @"Last.fm error 33 provides actionable guidance exactly once");
    Check(![failure.description containsString:customKey] && ![failure.description containsString:requestedURL], @"Last.fm error guidance does not expose the API key or full request URL");
    Check(fixturePreferences.artworks == cached && [fixturePreferences.artworkSourceIdentifier isEqual:@"fixture-old-owner"], @"Last.fm Pro requirement preserves cached artwork and owner");
    Check(saveCount == 0, @"Last.fm Pro requirement never saves an invalid response");
    [session invalidateAndCancel];
}

static void TestLastfmTransportErrorPrivacy(void) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.mode = PreferencesModeLastFmUser;
    NSString *customKey = @"fixture-private-timeout-api-key";
    fixturePreferences.lastfmAPIKey = customKey;
    NSArray *cached = LastGood();
    fixturePreferences.artworks = cached;
    __block NSString *requestedURL;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        requestedURL = request.URL.absoluteString;
        FixtureResponse *response = [FixtureResponse new];
        NSString *message = [NSString stringWithFormat:@"Timeout for %@ at %@", customKey, requestedURL];
        response.error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorTimedOut
                                        userInfo:@{NSLocalizedDescriptionKey: message,
                                                   NSURLErrorFailingURLErrorKey: request.URL}];
        return response;
    };
    __block NSUInteger callbacks = 0;
    __block NSUInteger successes = 0;
    __block NSError *failure;
    [manager performLastfmWeekly:^(NSArray *items) { callbacks++; successes++; } andFailure:^(NSError *error) { callbacks++; failure = error; }];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"a Last.fm transport error returns a result");
    Drain();
    Check(callbacks == 1 && successes == 0, @"a Last.fm transport error fails exactly once");
    Check([failure.domain isEqual:NSURLErrorDomain] && failure.code == NSURLErrorTimedOut, @"sanitized transport errors retain their domain and code");
    Check([failure.localizedDescription isEqual:@"The music service request timed out. Please try again."], @"a timeout has useful fixed guidance");
    Check(![failure.description containsString:customKey] && ![failure.description containsString:requestedURL], @"sanitized transport errors cannot reveal the API key or request URL");
    Check(failure.userInfo[NSURLErrorFailingURLErrorKey] == nil, @"sanitized transport errors remove failing-URL metadata");
    Check(fixturePreferences.artworks == cached && [fixturePreferences.artworkSourceIdentifier isEqual:@"fixture-old-owner"], @"a transport error preserves cached artwork and ownership");
    Check(saveCount == 0, @"a transport error never saves invalid artwork");
    [session invalidateAndCancel];
}

static void TestCancellation(void) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.mode = PreferencesModeSpotifyUser;
    NSArray *cached = LastGood();
    fixturePreferences.artworks = cached;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        FixtureResponse *response = [FixtureResponse status:200 object:@{@"items": @[@{@"album": Album(1)}], @"total": @1}];
        response.delay = 0.03;
        return response;
    };
    __block NSUInteger callbacks = 0;
    [manager performSpotifyUserAlbums:^(NSArray *items) { callbacks++; } andFailure:^(NSError *error) { callbacks++; }];
    [manager cancelAllRequests];
    Drain();
    Check(callbacks == 0, @"cancelled provider callbacks do not reach an obsolete screen");
    Check(fixturePreferences.artworks == cached && saveCount == 0, @"cancelled request cannot replace cached artwork");
    Check([fixturePreferences.artworkSourceIdentifier isEqual:@"fixture-old-owner"], @"cancelled request preserves the cached artwork owner");
    [session invalidateAndCancel];
}

static void FetchSelectedProvider(Manager *manager, void (^done)(NSArray *), void (^failed)(NSError *)) {
    switch (fixturePreferences.mode) {
        case PreferencesModeTag: [manager performLastfmTag:done andFailure:failed]; break;
        case PreferencesModeSpotifyUser: [manager performSpotifyUserAlbums:done andFailure:failed]; break;
        case PreferencesModeSpotifyLikedSongs: [manager performSpotifyLikedSongs:done andFailure:failed]; break;
        default: [manager performLastfmWeekly:done andFailure:failed]; break;
    }
}

static void TestStaleSourceResponse(BOOL spotify, NSUInteger changedField, BOOL oldRequestFails) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.mode = spotify ? PreferencesModeSpotifyUser : PreferencesModeLastFmUser;
    NSArray *cached = LastGood();
    fixturePreferences.artworks = cached;
    __block BOOL oldRequest = YES;
    __block BOOL started = NO;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        dispatch_async(dispatch_get_main_queue(), ^{ started = YES; });
        FixtureResponse *response;
        if (oldRequest && oldRequestFails) {
            response = [FixtureResponse status:503 object:@{@"error": @{@"status": @503}}];
        } else if ([request.URL.path hasPrefix:@"/v1/"]) {
            NSDictionary *album = Album(oldRequest ? 1 : 2);
            id item = [request.URL.path isEqual:@"/v1/me/tracks"] ? @{@"track": @{@"album": album}} : @{@"album": album};
            response = [FixtureResponse status:200 object:@{@"items": @[item], @"total": @1}];
        } else {
            NSString *envelope = [Query(request, @"method").lowercaseString isEqual:@"tag.gettopalbums"] ? @"albums" : @"topalbums";
            NSString *image = oldRequest ? @"https://images.test/old-user.jpg" : @"https://images.test/new-user.jpg";
            response = [FixtureResponse status:200 object:@{envelope: @{@"album": @[@{@"name": @"Album", @"image": @[@{@"#text": image}]}]}}];
        }
        response.delay = oldRequest ? 0.02 : 0;
        return response;
    };
    __block NSUInteger callbacks = 0;
    __block NSUInteger successes = 0;
    void (^done)(NSArray *) = ^(NSArray *items) { callbacks++; successes++; };
    void (^failed)(NSError *) = ^(NSError *error) { callbacks++; };
    FetchSelectedProvider(manager, done, failed);
    Check(WaitFor(^BOOL{ return started; }), @"old provider request starts before the source changes");
    switch (changedField) {
        case 0: fixturePreferences.mode = spotify ? PreferencesModeSpotifyLikedSongs : PreferencesModeTag; break;
        case 1: fixturePreferences.lastfmUser = @"new-fixture-user"; break;
        case 2: fixturePreferences.lastfmTag = @"new-fixture-tag"; break;
        default: fixturePreferences.lastfmWeekly = Weekly7Days; break;
    }
    // Deliberately do not cancel: this reproduces the UI's debounce interval.
    Drain();
    Check(callbacks == 0, @"an obsolete source's delayed success or failure is discarded");
    Check(fixturePreferences.artworks == cached && saveCount == 0, @"an obsolete source cannot publish artwork under the changed settings");
    Check([fixturePreferences.artworkSourceIdentifier isEqual:@"fixture-old-owner"], @"an obsolete response cannot relabel cached artwork");
    oldRequest = NO;
    FetchSelectedProvider(manager, done, failed);
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"a new request for the current source still completes");
    Drain();
    Check(callbacks == 1 && successes == 1 && saveCount == 1, @"current source succeeds exactly once after an obsolete response");
    Check(fixturePreferences.artworks != cached && fixturePreferences.artworks.count == 1, @"current source can replace the last-good cache");
    Check([fixturePreferences.artworkSourceIdentifier isEqual:fixturePreferences.selectedSourceIdentifier], @"current source owns its newly saved artwork");
    [session invalidateAndCancel];
}

static void TestFailurePreservesCache(FixtureResponse *response, BOOL spotify, NSString *label) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.mode = spotify ? PreferencesModeSpotifyUser : PreferencesModeLastFmUser;
    NSArray *cached = LastGood();
    fixturePreferences.artworks = cached;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) { return response; };
    __block NSUInteger callbacks = 0;
    __block BOOL failed = NO;
    void (^done)(NSArray *) = ^(NSArray *items) { callbacks++; };
    void (^failure)(NSError *) = ^(NSError *error) { callbacks++; failed = error != nil; };
    if (spotify) [manager performSpotifyUserAlbums:done andFailure:failure];
    else [manager performLastfmWeekly:done andFailure:failure];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), [label stringByAppendingString:@" completes"]);
    Drain();
    Check(failed && callbacks == 1, [label stringByAppendingString:@" fails exactly once"]);
    Check(fixturePreferences.artworks == cached, [label stringByAppendingString:@" preserves last successful cache"]);
    Check([fixturePreferences.artworkSourceIdentifier isEqual:@"fixture-old-owner"], [label stringByAppendingString:@" preserves the cached artwork owner"]);
    Check(saveCount == 0, [label stringByAppendingString:@" does not save invalid data"]);
    [session invalidateAndCancel];
}

static NSURLRequest *DataRequest(NSString *suffix) { return [NSURLRequest requestWithURL:[NSURL URLWithString:[@"https://api.spotify.test/" stringByAppendingString:suffix]]]; }
static void TestSharedRefresh(BOOL succeeds) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    NSArray *cached = LastGood();
    fixturePreferences.artworks = cached;
    __block NSUInteger refreshes = 0;
    __block NSUInteger dataRequests = 0;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        if ([request.URL.path isEqual:@"/api/token"]) {
            @synchronized(FixtureProtocol.class) { refreshes++; }
            FixtureResponse *response = [FixtureResponse status:200 object:@{@"access_token": @"new-access", @"refresh_token": @"rotated-refresh", @"token_type": @"Bearer", @"expires_in": @3600}];
            response.delay = 0.04;
            return response;
        }
        @synchronized(FixtureProtocol.class) { dataRequests++; }
        if (!succeeds || [[request valueForHTTPHeaderField:@"Authorization"] isEqual:@"Bearer old-access"]) {
            return [FixtureResponse status:401 object:@{@"error": @{@"status": @401, @"message": @"Expired"}}];
        }
        return [FixtureResponse status:200 object:@{@"items": @[], @"total": @0}];
    };
    __block NSUInteger callbacks = 0;
    __block NSUInteger errors = 0;
    for (NSUInteger index = 0; index < 2; index++) {
        [manager performSpotifyTokenRequest:@[DataRequest([NSString stringWithFormat:@"batch%lu", (unsigned long)index])]
                     withCompletionHandler:^(NSArray *responses) { callbacks++; Check(responses.count == 1, @"retry returns exactly the requested response"); }
                                andFailure:^(NSError *error) { callbacks++; errors++; }];
    }
    Check(WaitFor(^BOOL{ return callbacks == 2; }), @"concurrent unauthorized calls both finish");
    Drain();
    Check(callbacks == 2, @"concurrent calls finish once each");
    Check(refreshes == 1, @"concurrent 401 responses share a single refresh");
    Check(dataRequests == 4, @"each request retries only once");
    Check(errors == (succeeds ? 0 : 2), @"persistent authorization failure is bounded");
    Check([fixturePreferences.spotifyRefresh isEqual:@"rotated-refresh"], @"refresh-token rotation is retained");
    Check(fixturePreferences.artworks == cached, @"token recovery preserves artwork cache");
    Check([fixturePreferences.artworkSourceIdentifier isEqual:@"fixture-old-owner"], @"token recovery preserves the cached artwork owner");
    [session invalidateAndCancel];
}

static void TestInvalidRefresh(void) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    NSArray *cached = LastGood();
    fixturePreferences.artworks = cached;
    fixturePreferences.mode = PreferencesModeSpotifyLikedSongs;
    fixturePreferences.spotifyCode = @"revoked-code";
    fixturePreferences.spotifyUsesPKCE = YES;
    __block NSUInteger refreshes = 0;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        if ([request.URL.path isEqual:@"/api/token"]) { refreshes++; return [FixtureResponse status:400 object:@{@"error": @"invalid_grant"}]; }
        return [FixtureResponse status:401 object:@{@"error": @{@"status": @401}}];
    };
    __block NSUInteger callbacks = 0;
    [manager performSpotifyTokenRequest:@[DataRequest(@"expired")] withCompletionHandler:^(NSArray *responses) { callbacks++; Check(NO, @"invalid refresh must fail"); } andFailure:^(NSError *error) { callbacks++; Check(error != nil, @"invalid grant supplies an error"); }];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"invalid grant completes");
    Drain();
    Check(callbacks == 1 && refreshes == 1, @"invalid grant terminates after one refresh");
    Check(clearCount == 1, @"invalid grant uses the explicit credential-clearing API once");
    Check(fixturePreferences.spotifyToken == nil && fixturePreferences.spotifyRefresh == nil && fixturePreferences.spotifyCode == nil && !fixturePreferences.spotifyUsesPKCE, @"invalid grant removes revoked credentials and resets the authorization mode");
    Check(fixturePreferences.artworks == cached, @"invalid grant does not erase cached artwork");
    Check([fixturePreferences.artworkSourceIdentifier isEqual:@"fixture-old-owner"], @"invalid grant preserves the cached artwork owner");
    Check(fixturePreferences.mode == PreferencesModeSpotifyLikedSongs && saveCount == 1, @"invalid grant persists revoked credentials without changing the selected artwork source");
    [session invalidateAndCancel];
}

static void TestPKCE(void) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.mode = PreferencesModeSpotifyUser;
    fixturePreferences.artworks = LastGood();
    fixtureSaveInspector = ^(Preferences *preferences) {
        Check(preferences.artworks.count == 0 && preferences.artworkSourceIdentifier == nil, @"a new grant removes prior-account artwork before persistence");
    };
    __block NSUInteger exchanges = 0;
    __block NSUInteger refreshes = 0;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        if ([request.URL.path isEqual:@"/api/token"]) {
            NSDictionary *body = FormBody(request);
            Check([body[@"client_id"] isEqual:@"fixture-client"], @"PKCE sends the public client ID");
            Check(body[@"client_secret"] == nil && [request valueForHTTPHeaderField:@"Authorization"] == nil, @"PKCE never sends a client secret or Basic credentials");
            if ([body[@"grant_type"] isEqual:@"authorization_code"]) {
                exchanges++;
                Check([body[@"code_verifier"] isEqual:@"fixture-verifier-with-characters_~.12345678901234567890"], @"PKCE exchange includes the original verifier");
                Check([body[@"code"] isEqual:@"fixture-code"], @"PKCE exchange includes the callback code");
                return [FixtureResponse status:200 object:@{@"access_token": @"pkce-access", @"refresh_token": @"pkce-refresh"}];
            }
            refreshes++;
            Check([body[@"refresh_token"] isEqual:@"pkce-refresh"], @"PKCE refresh uses the stored refresh token");
            return [FixtureResponse status:200 object:@{@"access_token": @"pkce-new-access", @"refresh_token": @"pkce-rotated-refresh"}];
        }
        if ([[request valueForHTTPHeaderField:@"Authorization"] isEqual:@"Bearer pkce-access"]) return [FixtureResponse status:401 object:@{@"error": @{@"status": @401}}];
        return [FixtureResponse status:200 object:@{@"items": @[], @"total": @0}];
    };
    __block NSUInteger callbacks = 0;
    [manager performSpotifyToken:@"fixture-code" codeVerifier:@"fixture-verifier-with-characters_~.12345678901234567890" completionHandler:^{ callbacks++; } andFailure:^(NSError *error) { callbacks++; Check(NO, @"valid PKCE code exchange succeeds"); }];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"PKCE exchange completes");
    Check(exchanges == 1 && [[fixturePreferences valueForKey:@"spotifyUsesPKCE"] boolValue], @"PKCE exchange records its refresh mode");
    Check(fixturePreferences.artworks.count == 0 && fixturePreferences.artworkSourceIdentifier == nil && saveCount == 1, @"a new grant cannot expose the previous account's cache");
    NSArray *currentAccountCache = LastGood();
    fixturePreferences.artworks = currentAccountCache;
    fixturePreferences.artworkSourceIdentifier = fixturePreferences.selectedSourceIdentifier;
    NSString *currentOwner = fixturePreferences.artworkSourceIdentifier;
    fixtureSaveInspector = ^(Preferences *preferences) {
        Check(preferences.artworks == currentAccountCache && [preferences.artworkSourceIdentifier isEqual:currentOwner], @"a token refresh retains artwork and its owner before persistence");
    };
    [manager performSpotifyTokenRequest:@[DataRequest(@"pkce-data")] withCompletionHandler:^(NSArray *responses) { callbacks++; } andFailure:^(NSError *error) { callbacks++; Check(NO, @"PKCE refresh succeeds"); }];
    Check(WaitFor(^BOOL{ return callbacks == 2; }), @"PKCE refresh completes the original request");
    Drain();
    Check(callbacks == 2 && refreshes == 1, @"PKCE refresh completes once");
    Check([fixturePreferences.spotifyRefresh isEqual:@"pkce-rotated-refresh"], @"PKCE refresh stores token rotation");
    Check(fixturePreferences.artworks == currentAccountCache && [fixturePreferences.artworkSourceIdentifier isEqual:currentOwner], @"PKCE refresh preserves the current account cache and owner");
    [session invalidateAndCancel];
}

static NSError *PersistenceError(void) {
    return [NSError errorWithDomain:@"MusaicFM.Fixture.Persistence" code:1 userInfo:@{NSLocalizedDescriptionKey: @"Fixture save failure"}];
}

static void TestArtworkSaveFailure(BOOL spotify) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.mode = spotify ? PreferencesModeSpotifyUser : PreferencesModeLastFmUser;
    NSArray *cached = LastGood();
    fixturePreferences.artworks = cached;
    fixturePersistenceError = PersistenceError();
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        if (spotify) return [FixtureResponse status:200 object:@{@"items": @[@{@"album": Album(1)}], @"total": @1}];
        return [FixtureResponse status:200 object:@{@"topalbums": @{@"album": @[@{@"name": @"New album", @"image": @[@{@"#text": @"https://images.test/new-lastfm.jpg"}]}]}}];
    };
    __block NSUInteger callbacks = 0;
    __block NSUInteger successes = 0;
    __block NSError *failure;
    void (^done)(NSArray *) = ^(NSArray *items) { callbacks++; successes++; };
    void (^failed)(NSError *) = ^(NSError *error) { callbacks++; failure = error; };
    if (spotify) [manager performSpotifyUserAlbums:done andFailure:failed];
    else [manager performLastfmWeekly:done andFailure:failed];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"artwork persistence failure completes");
    Drain();
    Check(callbacks == 1 && successes == 0 && failure == fixturePersistenceError, @"artwork persistence failure reaches only the failure callback");
    Check(fixturePreferences.artworks == cached, @"artwork persistence failure restores the last-good cache");
    Check([fixturePreferences.artworkSourceIdentifier isEqual:@"fixture-old-owner"], @"artwork persistence failure restores the previous cache owner");
    Check(saveCount == 1, @"artwork persistence failure does not repeatedly save");
    [session invalidateAndCancel];
}

static void TestTokenExchangeSaveFailure(void) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.spotifyCode = @"old-code";
    fixturePreferences.spotifyUsesPKCE = NO;
    NSArray *cached = LastGood();
    fixturePreferences.artworks = cached;
    fixturePersistenceError = PersistenceError();
    fixtureSaveInspector = ^(Preferences *preferences) {
        Check(preferences.artworks.count == 0 && preferences.artworkSourceIdentifier == nil, @"a new grant clears prior artwork before a failing save");
    };
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        return [FixtureResponse status:200 object:@{@"access_token": @"unsaved-access", @"refresh_token": @"unsaved-refresh"}];
    };
    __block NSUInteger callbacks = 0;
    __block NSUInteger successes = 0;
    __block NSError *failure;
    [manager performSpotifyToken:@"fixture-code" codeVerifier:@"fixture-verifier-with-characters_~.12345678901234567890" completionHandler:^{ callbacks++; successes++; } andFailure:^(NSError *error) { callbacks++; failure = error; }];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"token exchange persistence failure completes");
    Drain();
    Check(callbacks == 1 && successes == 0 && failure == fixturePersistenceError, @"unsaved token exchange reports failure exactly once");
    Check([fixturePreferences.spotifyToken isEqual:@"unsaved-access"] && [fixturePreferences.spotifyRefresh isEqual:@"unsaved-refresh"], @"failed persistence retains newly issued tokens for a later save attempt");
    Check(fixturePreferences.spotifyCode == nil && fixturePreferences.spotifyUsesPKCE, @"failed persistence retains the new authorization mode without reusing the consumed code");
    Check(fixturePreferences.artworks.count == 0 && fixturePreferences.artworkSourceIdentifier == nil && saveCount == 1, @"a failed new-grant save does not restore prior-account artwork");
    [session invalidateAndCancel];
}

static void TestRefreshSaveFailure(void) {
    NSURLSession *session;
    Manager *manager = NewManager(&session);
    fixturePreferences.spotifyUsesPKCE = YES;
    NSArray *cached = LastGood();
    fixturePreferences.artworks = cached;
    fixturePersistenceError = PersistenceError();
    fixtureSaveInspector = ^(Preferences *preferences) {
        Check(preferences.artworks == cached && [preferences.artworkSourceIdentifier isEqual:@"fixture-old-owner"], @"a failing token refresh save retains artwork ownership");
    };
    __block NSUInteger refreshes = 0;
    __block NSUInteger dataRequests = 0;
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        if ([request.URL.path isEqual:@"/api/token"]) {
            refreshes++;
            return [FixtureResponse status:200 object:@{@"access_token": @"unsaved-access", @"refresh_token": @"unsaved-refresh"}];
        }
        dataRequests++;
        return [FixtureResponse status:401 object:@{@"error": @{@"status": @401}}];
    };
    __block NSUInteger callbacks = 0;
    __block NSUInteger successes = 0;
    __block NSError *failure;
    [manager performSpotifyTokenRequest:@[DataRequest(@"unsaved-refresh")] withCompletionHandler:^(NSArray *responses) { callbacks++; successes++; } andFailure:^(NSError *error) { callbacks++; failure = error; }];
    Check(WaitFor(^BOOL{ return callbacks > 0; }), @"refresh persistence failure completes");
    Drain();
    Check(callbacks == 1 && successes == 0 && failure == fixturePersistenceError, @"unsaved refresh reaches only the failure callback");
    Check(refreshes == 1 && dataRequests == 1 && saveCount == 1, @"unsaved refresh never retries with unpersisted credentials");
    Check([fixturePreferences.spotifyToken isEqual:@"unsaved-access"] && [fixturePreferences.spotifyRefresh isEqual:@"unsaved-refresh"] && fixturePreferences.spotifyUsesPKCE, @"failed persistence retains server-rotated tokens and authorization mode");
    Check(fixturePreferences.artworks == cached, @"unsaved refresh preserves cached artwork");
    Check([fixturePreferences.artworkSourceIdentifier isEqual:@"fixture-old-owner"], @"unsaved refresh preserves the cached artwork owner");
    [session invalidateAndCancel];
}

static NSArray *MusicArtwork(void) {
    Artwork *artwork = [Artwork new];
    artwork.album = @"Fixture Music album";
    artwork.artist = @"Fixture artist";
    artwork.artworkUrl = [NSURL URLWithString:@"file:///fixture/artwork/generation/cover.png"];
    return @[artwork];
}

static Manager *NewMusicManager(NSURLSession **session) {
    Manager *manager = NewManager(session);
    fixturePreferences.mode = PreferencesModeAppleMusicLibrary;
    fixturePreferences.artworks = LastGood();
    fixtureHandler = ^FixtureResponse *(NSURLRequest *request) {
        Check(NO, @"Apple Music integration does not issue provider HTTP requests");
        return [FixtureResponse status:500 object:@{}];
    };
    return manager;
}

static void TestMusicModesAndProgress(void) {
    for (NSNumber *mode in @[@(PreferencesModeAppleMusicLibrary), @(PreferencesModeAppleMusicFavouriteAlbums),
                            @(PreferencesModeAppleMusicFavouriteSongs), @(PreferencesModeAppleMusicPlaylist),
                            @(PreferencesModeAppleMusicRecentlyAdded), @(PreferencesModeAppleMusicRecentlyPlayed)]) {
        NSURLSession *session;
        Manager *manager = NewMusicManager(&session);
        fixturePreferences.mode = mode.unsignedIntegerValue;
        __block NSUInteger callbacks = 0, successes = 0, progressCount = 0;
        __block NSArray *result;
        fixtureSaveInspector = ^(Preferences *preferences) {
            Check([preferences.appleMusicLibraryID isEqual:@"actual-fixture-library"], @"discovered Music library identity is assigned before persistence");
            Check([preferences.artworkSourceIdentifier isEqual:preferences.selectedSourceIdentifier], @"Music cache provenance uses the discovered library and requested selection");
        };
        [manager performAppleMusicLibraryWithProgress:^(NSUInteger completed, NSUInteger total) {
            progressCount++;
            Check(NSThread.isMainThread && completed == 2 && total == 10, @"Music progress reaches the main thread with its counts preserved");
        } completion:^(NSArray *items) {
            callbacks++; successes++; result = items;
            Check(NSThread.isMainThread, @"Music success reaches the main thread");
        } andFailure:^(NSError *error) { callbacks++; Check(NO, @"valid fixture Music scan succeeds"); }];
        Check(musicInitializations == 1 && musicFetches == 1 && lastMusicProvider.preferences == fixturePreferences,
              @"every Apple Music selection dispatches one helper-only provider with current preferences");
        AppleMusicLibrary *provider = lastMusicProvider;
        NSArray *artworks = MusicArtwork();
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            provider.fixtureProgress(2, 10);
            provider.fixtureCompletion(artworks, nil);
        });
        Check(WaitFor(^BOOL{ return callbacks == 1; }), @"Music background scan completes");
        Check(successes == 1 && result == artworks && progressCount == 1 && saveCount == 1,
              @"Music success publishes one artwork snapshot and completes once");
        Check(fixturePreferences.artworks == artworks && [fixturePreferences.appleMusicLibraryID isEqual:@"actual-fixture-library"],
              @"Music success replaces the cached artwork and library identity");
        provider.fixtureProgress(2, 10);
        provider.fixtureCompletion(artworks, nil);
        provider.fixtureCompletion(nil, PersistenceError());
        Drain();
        Check(callbacks == 1 && progressCount == 1 && saveCount == 1,
              @"duplicate completion and late Music progress cannot publish or notify twice");
        [session invalidateAndCancel];
    }
}

static Class MissingMusicProvider(id self, SEL selector) { return Nil; }

static void TestMusicUnavailableAndHostGuards(void) {
    for (NSUInteger kind = 0; kind < 3; kind++) {
        NSURLSession *session;
        Manager *manager = NewMusicManager(&session);
        fixtureScreenSaverHost = kind == 0;
        fixtureUsesSharedSnapshot = kind == 1;
        Method factory = class_getClassMethod(Manager.class, @selector(appleMusicLibraryClass));
        Check(factory != NULL, @"Music runtime factory is discoverable for absent-helper testing");
        IMP original = kind == 2 && factory ? method_setImplementation(factory, (IMP)MissingMusicProvider) : NULL;
        __block NSUInteger callbacks = 0, successes = 0;
        __block NSError *failure;
        [manager performAppleMusicLibraryWithProgress:nil completion:^(NSArray *items) { callbacks++; successes++; }
            andFailure:^(NSError *error) { callbacks++; failure = error; Check(NSThread.isMainThread, @"unavailable Music failure is delivered on main"); }];
        if (original) method_setImplementation(factory, original);
        Check(callbacks == 1 && successes == 0 && failure.localizedDescription.length > 0,
              @"host, read-only snapshot and unavailable helper each fail once with an actionable error");
        Check(musicInitializations == 0 && musicFetches == 0 && saveCount == 0,
              @"host guards and absent provider never construct Music or overwrite artwork");
        [session invalidateAndCancel];
    }
    NSURLSession *session;
    Manager *manager = NewMusicManager(&session);
    fixturePreferences.mode = PreferencesModeSpotifyArtists;
    __block NSUInteger callbacks = 0;
    [manager performAppleMusicLibraryWithProgress:nil completion:^(NSArray *items) { callbacks++; Check(NO, @"reserved mode cannot scan Music"); }
        andFailure:^(NSError *error) { callbacks++; Check(error.localizedDescription.length > 0, @"reserved mode supplies an error"); }];
    Check(callbacks == 1 && musicInitializations == 0 && saveCount == 0, @"legacy reserved mode 5 is not reinterpreted as Apple Music");
    [session invalidateAndCancel];
}

static void TestMusicStaleSelection(NSUInteger field) {
    NSURLSession *session;
    Manager *manager = NewMusicManager(&session);
    fixturePreferences.mode = PreferencesModeAppleMusicPlaylist;
    NSArray *cached = fixturePreferences.artworks;
    NSString *owner = fixturePreferences.artworkSourceIdentifier;
    __block NSUInteger callbacks = 0, progress = 0;
    [manager performAppleMusicLibraryWithProgress:^(NSUInteger completed, NSUInteger total) { progress++; }
        completion:^(NSArray *items) { callbacks++; } andFailure:^(NSError *error) { callbacks++; }];
    AppleMusicLibrary *old = lastMusicProvider;
    if (field == 0) fixturePreferences.mode = PreferencesModeLastFmUser;
    if (field == 1) fixturePreferences.appleMusicLibraryID = @"different-requested-library";
    if (field == 2) fixturePreferences.appleMusicPlaylistID = @"different-playlist";
    if (field == 3) fixturePreferences.appleMusicLimit = 25;
    NSString *selectedLibrary = fixturePreferences.appleMusicLibraryID;
    old.fixtureProgress(1, 2);
    old.fixtureCompletion(MusicArtwork(), nil);
    old.fixtureCompletion(nil, PersistenceError());
    Drain();
    Check(callbacks == 0 && progress == 0 && saveCount == 0, @"obsolete Music selection cannot deliver progress, completion or persistence");
    Check(fixturePreferences.artworks == cached && [fixturePreferences.artworkSourceIdentifier isEqual:owner] &&
          [fixturePreferences.appleMusicLibraryID isEqual:selectedLibrary], @"obsolete Music scan preserves the selected library and prior cache owner");
    fixturePreferences.mode = PreferencesModeAppleMusicPlaylist;
    [manager performAppleMusicLibraryWithProgress:nil completion:^(NSArray *items) { callbacks++; }
        andFailure:^(NSError *error) { callbacks++; Check(NO, @"new Music request after a stale result succeeds"); }];
    Check(lastMusicProvider != old && old.cancelled, @"new Music scan cancels the obsolete provider instance");
    lastMusicProvider.fixtureCompletion(MusicArtwork(), nil);
    Check(callbacks == 1 && saveCount == 1, @"current Music request can publish after an obsolete result was ignored");
    [session invalidateAndCancel];
}

static void TestMusicCancellationAndReplacement(void) {
    NSURLSession *session;
    Manager *manager = NewMusicManager(&session);
    NSArray *cached = fixturePreferences.artworks;
    __block NSUInteger callbacks = 0, progress = 0;
    void (^done)(NSArray *) = ^(NSArray *items) { callbacks++; };
    void (^failed)(NSError *) = ^(NSError *error) { callbacks++; };
    [manager performAppleMusicLibraryWithProgress:^(NSUInteger completed, NSUInteger total) { progress++; }
        completion:done andFailure:failed];
    AppleMusicLibrary *cancelled = lastMusicProvider;
    [manager cancelAllRequests];
    cancelled.fixtureProgress(1, 2);
    cancelled.fixtureCompletion(MusicArtwork(), nil);
    cancelled.fixtureCompletion(nil, PersistenceError());
    Drain();
    Check(cancelled.cancelled && musicCancellations >= 1, @"Manager cancellation reaches its active Music provider");
    Check(callbacks == 0 && progress == 0 && saveCount == 0 && fixturePreferences.artworks == cached,
          @"cancelled Music work cannot deliver or persist late results");
    [manager performAppleMusicLibraryWithProgress:nil completion:done andFailure:failed];
    AppleMusicLibrary *replaced = lastMusicProvider;
    [manager performAppleMusicLibraryWithProgress:nil completion:done andFailure:failed];
    AppleMusicLibrary *current = lastMusicProvider;
    Check(current != replaced && replaced.cancelled, @"same-selection refresh replaces and cancels the previous scan");
    replaced.fixtureCompletion(MusicArtwork(), nil);
    current.fixtureCompletion(MusicArtwork(), nil);
    Check(callbacks == 1 && saveCount == 1, @"only the current same-selection Music operation can publish");
    [session invalidateAndCancel];
}

static void TestMusicFailureAndPersistence(void) {
    for (NSNumber *persistence in @[@NO, @YES]) {
        NSURLSession *session;
        Manager *manager = NewMusicManager(&session);
        NSArray *cached = fixturePreferences.artworks;
        NSString *owner = fixturePreferences.artworkSourceIdentifier;
        NSString *library = fixturePreferences.appleMusicLibraryID;
        NSError *expected = PersistenceError();
        if (persistence.boolValue) fixturePersistenceError = expected;
        __block NSUInteger callbacks = 0, successes = 0;
        __block NSError *failure;
        [manager performAppleMusicLibraryWithProgress:nil completion:^(NSArray *items) { callbacks++; successes++; }
            andFailure:^(NSError *error) { callbacks++; failure = error; }];
        lastMusicProvider.fixtureCompletion(persistence.boolValue ? MusicArtwork() : nil, persistence.boolValue ? nil : expected);
        Check(callbacks == 1 && successes == 0 && failure == expected, @"Music provider and persistence failures reach only one failure callback");
        Check(fixturePreferences.artworks == cached && [fixturePreferences.artworkSourceIdentifier isEqual:owner] &&
              [fixturePreferences.appleMusicLibraryID isEqual:library], @"Music failure restores previous artwork, library identity and provenance");
        Check(saveCount == (persistence.boolValue ? 1 : 0), @"Music failures do not repeatedly write snapshots");
        [session invalidateAndCancel];
    }
}

static void TestMusicMalformedResults(void) {
    Artwork *stringURL = [Artwork new]; stringURL.artworkUrl = (id)@"file:///fixture/bad.png";
    Artwork *remoteURL = [Artwork new]; remoteURL.artworkUrl = [NSURL URLWithString:@"https://images.test/not-local.png"];
    Artwork *missingURL = [Artwork new];
    NSMutableArray *oversized = [NSMutableArray arrayWithCapacity:5001];
    for (NSUInteger i = 0; i < 5001; i++) [oversized addObject:MusicArtwork().firstObject];
    for (id malformed in @[NSNull.null, @[@"unexpected"], @[stringURL], @[remoteURL], @[missingURL], oversized]) {
        NSURLSession *session;
        Manager *manager = NewMusicManager(&session);
        NSArray *cached = fixturePreferences.artworks;
        __block NSUInteger callbacks = 0, successes = 0;
        [manager performAppleMusicLibraryWithProgress:nil completion:^(NSArray *items) { callbacks++; successes++; }
            andFailure:^(NSError *error) { callbacks++; Check(error.localizedDescription.length > 0, @"malformed Music snapshot supplies an error"); }];
        @try { lastMusicProvider.fixtureCompletion(malformed, nil); }
        @catch (NSException *exception) { Check(NO, @"malformed Music snapshot is rejected without throwing"); }
        Check(callbacks == 1 && successes == 0 && saveCount == 0 && fixturePreferences.artworks == cached,
              @"malformed Music data cannot replace the last-good snapshot");
        [session invalidateAndCancel];
    }
    NSURLSession *session;
    Manager *manager = NewMusicManager(&session);
    __block NSUInteger callbacks = 0, successes = 0;
    [manager performAppleMusicLibraryWithProgress:nil completion:^(NSArray *items) { callbacks++; successes++; }
        andFailure:^(NSError *error) { callbacks++; Check(error != nil, @"missing Music library identity supplies an error"); }];
    lastMusicProvider.libraryIdentifier = nil;
    lastMusicProvider.fixtureCompletion(MusicArtwork(), nil);
    Check(callbacks == 1 && successes == 0 && saveCount == 0, @"Music cannot publish artwork without a discovered library identity");
    [session invalidateAndCancel];
    manager = NewMusicManager(&session);
    callbacks = 0;
    [manager performAppleMusicLibraryWithProgress:nil completion:^(NSArray *items) { callbacks++; Check(items.count == 0, @"valid empty Music library remains empty"); }
        andFailure:^(NSError *error) { callbacks++; Check(NO, @"valid empty Music scan succeeds"); }];
    lastMusicProvider.fixtureCompletion(@[], nil);
    Check(callbacks == 1 && saveCount == 1 && fixturePreferences.artworks.count == 0, @"valid empty Music library completes once and publishes intentionally empty artwork");
    [session invalidateAndCancel];
}

static void TestParsingAndArchive(void) {
    NSDictionary *album = Album(1);
    NSArray *artworks = [Parser parseSpotifyItems:@[album, album, NSNull.null, @"unexpected", @{}, @{@"images": NSNull.null}, @{@"images": @[@{@"url": NSNull.null}]}]];
    Check(artworks.count == 1, @"Spotify parser ignores malformed entries and removes duplicates");
    Artwork *artwork = artworks.firstObject;
    Check([artwork.artworkUrl.absoluteString isEqual:@"https://images.test/1.jpg"], @"Spotify parser selects image nearest 300 pixels");
    Check([artwork.url isKindOfClass:NSURL.class], @"Spotify album link has the declared URL type");
    NSDictionary *lastfm = @{@"name": @"Album", @"artist": @{@"name": @"Artist"}, @"url": @"https://last.fm/music/album", @"image": @[@{@"#text": @""}, @{@"#text": @"https://images.test/lastfm.jpg"}]};
    Check([Parser parseItems:@[lastfm, lastfm, NSNull.null, @"unexpected", @{}, @{@"image": NSNull.null}]].count == 1, @"Last.fm parser skips malformed entries and removes duplicates");
    Check([Parser parseSpotifyItems:(id)NSNull.null].count == 0, @"Spotify parser rejects malformed root data");
    Check([Parser parseItems:(id)NSNull.null].count == 0, @"Last.fm parser rejects malformed root data");
    Artwork *equalArtwork = [Artwork new];
    equalArtwork.artworkUrl = artwork.artworkUrl;
    Check([artwork isEqual:equalArtwork] && artwork.hash == equalArtwork.hash, @"equal artwork obeys the hash contract");
    NSError *error;
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:artwork requiringSecureCoding:NO error:&error];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    Artwork *decoded = [NSKeyedUnarchiver unarchiveTopLevelObjectWithData:data error:&error];
#pragma clang diagnostic pop
    Check(error == nil && [decoded.album isEqual:artwork.album], @"album title survives archive round trip");
    Check([decoded.artworkUrl isEqual:artwork.artworkUrl] && [decoded.artist isEqual:artwork.artist], @"artwork metadata survives archive round trip");
    NSData *legacyData = [NSKeyedArchiver archivedDataWithRootObject:[LegacyArtworkFixture new] requiringSecureCoding:NO error:&error];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    Artwork *legacy = [NSKeyedUnarchiver unarchiveTopLevelObjectWithData:legacyData error:&error];
#pragma clang diagnostic pop
    Check(error == nil && [legacy.album isEqual:@"Legacy album"], @"legacy archive album spelling remains readable");
    Check([legacy.url isKindOfClass:NSURL.class] && [legacy.url.absoluteString isEqual:@"https://api.spotify.test/legacy"], @"legacy archived string links migrate to URLs");
}

int main(void) {
    @autoreleasepool {
        TestParsingAndArchive();
        for (NSNumber *count in @[@0, @1, @50, @51]) {
            TestPagination(count.unsignedIntegerValue, NO, NO);
            TestPagination(count.unsignedIntegerValue, YES, NO);
            TestPagination(count.unsignedIntegerValue, NO, YES);
        }
        TestEmptyBatch();
        TestLastfmFactoryFallback();
        TestLastfmProError();
        TestLastfmTransportErrorPrivacy();
        for (NSNumber *tag in @[@NO, @YES]) {
            TestLastfmSuccess(tag.boolValue, NO);
            TestLastfmSuccess(tag.boolValue, YES);
        }
        TestCancellation();
        for (NSUInteger field = 0; field < 4; field++) {
            TestStaleSourceResponse(NO, field, NO);
            TestStaleSourceResponse(YES, field, NO);
        }
        TestStaleSourceResponse(NO, 1, YES);
        TestStaleSourceResponse(YES, 0, YES);
        TestFailurePreservesCache([FixtureResponse status:503 object:@{@"error": @{@"status": @503}}], YES, @"HTTP failure");
        TestFailurePreservesCache([FixtureResponse status:200 object:[@"{bad json" dataUsingEncoding:NSUTF8StringEncoding]], YES, @"Malformed JSON");
        TestFailurePreservesCache([FixtureResponse status:200 object:@[]], YES, @"Unexpected JSON root");
        TestFailurePreservesCache([FixtureResponse status:200 object:@{@"items": NSNull.null, @"total": @1}], YES, @"Malformed Spotify page");
        TestFailurePreservesCache([FixtureResponse status:200 object:@{@"items": @[], @"total": @1}], YES, @"Inconsistent Spotify page");
        TestFailurePreservesCache([FixtureResponse status:200 object:@{@"items": @[], @"total": @-1}], YES, @"Negative Spotify total");
        TestFailurePreservesCache([FixtureResponse status:200 object:@{@"error": @6, @"message": @"User not found"}], NO, @"Last.fm API error");
        TestFailurePreservesCache([FixtureResponse status:200 object:@{@"topalbums": NSNull.null}], NO, @"Malformed Last.fm page");
        TestSharedRefresh(YES);
        TestSharedRefresh(NO);
        TestInvalidRefresh();
        TestPKCE();
        TestArtworkSaveFailure(YES);
        TestArtworkSaveFailure(NO);
        TestTokenExchangeSaveFailure();
        TestRefreshSaveFailure();
        TestMusicModesAndProgress();
        TestMusicUnavailableAndHostGuards();
        for (NSUInteger field = 0; field < 4; field++) TestMusicStaleSelection(field);
        TestMusicCancellationAndReplacement();
        TestMusicFailureAndPersistence();
        TestMusicMalformedResults();
        TestManagerCacheHooks();
        printf("Provider fixtures: %lu assertions, %lu failures\n", (unsigned long)assertions, (unsigned long)failures);
    }
    return failures ? 1 : 0;
}
