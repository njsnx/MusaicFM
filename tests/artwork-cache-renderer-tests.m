#import <AppKit/AppKit.h>
#import <ScreenSaver/ScreenSaver.h>
#import <objc/runtime.h>
#import <sys/stat.h>
#import <CommonCrypto/CommonDigest.h>
#import "../MusaicFM/Preferences.h"
#import "../MusaicFM/MusaicFMView.h"

// Exercise the built renderer and actual source-history ledger. The only
// replacements are the singleton/reload boundary and held metadata provider;
// these tests cannot launch Music or make provider/image network requests.
@interface NSObject (CacheRendererTestAPI)
+ (NSString *)testDirectory;
- (NSArray *)fixtureArtworks;
- (BOOL)usesFixtureImages;
@end

@interface CacheRequest : NSObject
@property (nonatomic, copy) void (^done)(NSArray *);
@property (nonatomic, copy) void (^failure)(NSError *);
@property (nonatomic, copy) void (^progress)(NSUInteger, NSUInteger);
@property (nonatomic) BOOL startedOnMain;
@end
@implementation CacheRequest @end

@interface CacheManager : NSObject
@property (nonatomic, strong) NSMutableArray<CacheRequest *> *requests;
@property (nonatomic) NSUInteger cancellations;
- (void)cancelAllRequests;
- (void)performLastfmWeekly:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
- (void)performLastfmTag:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
- (void)performSpotifyUserAlbums:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
- (void)performSpotifyReleases:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
- (void)performSpotifyLikedSongs:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
- (void)performAppleMusicLibraryWithProgress:(void (^)(NSUInteger, NSUInteger))progress completion:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
@end
@implementation CacheManager
- (instancetype)init { if ((self = [super init])) _requests = [NSMutableArray new]; return self; }
- (void)cancelAllRequests { self.cancellations++; }
- (void)performLastfmWeekly:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure {
    CacheRequest *request = [CacheRequest new]; request.done = done; request.failure = failure;
    request.startedOnMain = NSThread.isMainThread; [self.requests addObject:request];
}
- (void)performLastfmTag:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure { [self performLastfmWeekly:done andFailure:failure]; }
- (void)performSpotifyUserAlbums:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure { [self performLastfmWeekly:done andFailure:failure]; }
- (void)performSpotifyReleases:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure { [self performLastfmWeekly:done andFailure:failure]; }
- (void)performSpotifyLikedSongs:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure { [self performLastfmWeekly:done andFailure:failure]; }
- (void)performAppleMusicLibraryWithProgress:(void (^)(NSUInteger, NSUInteger))progress completion:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure {
    [self performLastfmWeekly:done andFailure:failure]; self.requests.lastObject.progress = progress;
}
@end

static Class preferencesClass, viewClass, artworkClass;
static Preferences *fixturePreferences;
static NSUInteger assertions, failures, caseIndex;
static NSString *settingsRoot;
static NSArray *coversA, *coversB;
static NSString *const ProgressName = @"com.obrhoff.MusaicFM.artworkRefreshProgress";
static id fixedPreferences(id object, SEL selector) { return fixturePreferences; }
static void noReload(id object, SEL selector) {}
static id noFixtures(id object, SEL selector) { return nil; }
static BOOL noFixtureFlag(id object, SEL selector) { return NO; }
static id forbiddenDefaults(id object, SEL selector, NSString *module) {
    fprintf(stderr, "Unexpected real ScreenSaverDefaults access\n"); exit(70);
}
static void check(BOOL condition, NSString *message) {
    assertions++; if (!condition) failures++;
    printf("%s %s\n", condition ? "PASS" : "FAIL", message.UTF8String);
}
static void pump(NSTimeInterval duration) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:duration];
    while (end.timeIntervalSinceNow > 0) [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode
        beforeDate:[NSDate dateWithTimeIntervalSinceNow:MIN(0.01, end.timeIntervalSinceNow)]];
}

@interface CacheCase : NSObject
@property (nonatomic, strong) Preferences *preferences;
@property (nonatomic, strong) MusaicFMView *view;
@property (nonatomic, strong) CacheManager *manager;
@property (nonatomic, strong) NSWindow *window;
@property (nonatomic, strong) NSMutableArray<NSDictionary *> *events;
@property (nonatomic, strong) id observer;
@property (nonatomic, copy) void (^eventAction)(NSDictionary *);
- (void)activate;
- (void)close;
@end
@implementation CacheCase
- (void)activate { self.window.contentView = self.view; [self.view startAnimation]; }
- (void)close {
    self.eventAction = nil; [self.view stopAnimation];
    self.window.contentView = nil; [self.window close];
    if (self.observer) [NSNotificationCenter.defaultCenter removeObserver:self.observer];
    self.observer = nil;
}
@end

static CacheCase *newCase(PreferencesMode mode, NSArray *cached, NSTimeInterval age, BOOL cooldown) {
    CacheCase *test = [CacheCase new];
    test.preferences = [preferencesClass new]; fixturePreferences = test.preferences;
    test.preferences.mode = mode;
    test.preferences.lastfmUser = [NSString stringWithFormat:@"cache-fixture-%lu", (unsigned long)++caseIndex];
    test.preferences.lastfmTag = @"cache-fixture-tag";
    test.preferences.appleMusicLibraryID = @"cache-fixture-library";
    test.preferences.appleMusicPlaylistID = @"cache-fixture-playlist";
    test.preferences.appleMusicLimit = 100;
    test.preferences.rows = 4; test.preferences.delays = 60;
    NSString *source = test.preferences.selectedSourceIdentifier;
    if (cached) {
        [test.preferences noteArtworkSuccess:cached forSourceIdentifier:source atDate:[NSDate dateWithTimeIntervalSinceNow:-age]];
        test.preferences.artworks = cached; test.preferences.artworkSourceIdentifier = source;
    }
    if (cooldown) [test.preferences noteArtworkFailure:[NSError errorWithDomain:@"FixtureProvider" code:503 userInfo:nil]
        forSourceIdentifier:source atDate:NSDate.date];
    test.view = [[viewClass alloc] initWithFrame:NSMakeRect(0, 0, 640, 360) isPreview:YES];
    test.manager = [CacheManager new]; [test.view setValue:test.manager forKey:@"manager"];
    test.window = [[NSWindow alloc] initWithContentRect:test.view.frame styleMask:NSWindowStyleMaskTitled
        backing:NSBackingStoreBuffered defer:NO];
    test.window.releasedWhenClosed = NO;
    test.events = [NSMutableArray new];
    __weak CacheCase *weakTest = test;
    test.observer = [NSNotificationCenter.defaultCenter addObserverForName:ProgressName object:test.view queue:nil usingBlock:^(NSNotification *note) {
        CacheCase *strongTest = weakTest; if (!strongTest) return;
        check(NSThread.isMainThread, @"Artwork refresh notifications stay on the main thread");
        [strongTest.events addObject:note.userInfo ?: @{}];
        if (strongTest.eventAction) strongTest.eventAction(note.userInfo);
    }];
    return test;
}

static BOOL wallEquals(CacheCase *test, NSArray *artwork) { return [[test.view valueForKey:@"totalItems"] isEqualToArray:artwork]; }
static NSUInteger events(CacheCase *test, BOOL finished, BOOL cancelled) {
    NSUInteger count = 0;
    for (NSDictionary *event in test.events) if ([event[@"finished"] boolValue] == finished && [event[@"cancelled"] boolValue] == cancelled) count++;
    return count;
}
static void succeed(CacheCase *test, CacheRequest *request, NSArray *artwork) {
    [test.preferences noteArtworkSuccess:artwork forSourceIdentifier:test.preferences.selectedSourceIdentifier atDate:NSDate.date];
    test.preferences.artworks = artwork; test.preferences.artworkSourceIdentifier = test.preferences.selectedSourceIdentifier;
    request.done(artwork);
}

static void testFreshAndEmpty(void) {
    for (NSNumber *mode in @[@0, @1, @2, @3, @4, @6, @7, @8, @9, @10, @11]) {
        CacheCase *test = newCase(mode.unsignedIntegerValue, coversA, 30, NO);
        // A cache hit must select this source, not merely leave unrelated current artwork.
        test.preferences.artworks = coversB; test.preferences.artworkSourceIdentifier = @"lastfm:tag:other-source";
        [test activate];
        check(test.manager.requests.count == 0 && wallEquals(test, coversA), @"A fresh source cache draws its artwork without a provider scan");
        __block NSUInteger callbacks = 0;
        [test.view refreshArtworkWithCompletion:^(NSArray *artwork, NSError *error) {
            callbacks++; check(!error && [artwork isEqualToArray:coversA] && NSThread.isMainThread, @"Fresh cached refresh returns the selected artwork on main");
        }];
        [test.view fetchData];
        check(callbacks == 1 && test.manager.requests.count == 0 && test.events.count == 0 && !test.view.artworkRefreshInProgress,
            @"Warm automatic and explicit cache reads do not flash provider progress");
        [test close];
    }
    CacheCase *empty = newCase(PreferencesModeAppleMusicFavouriteAlbums, @[], 30, NO);
    [empty activate];
    __block NSUInteger callbacks = 0;
    [empty.view refreshArtworkWithCompletion:^(NSArray *artwork, NSError *error) {
        callbacks++; check(artwork != nil && artwork.count == 0 && !error, @"A successful empty cached result remains distinct from a cache miss");
    }];
    check(callbacks == 1 && empty.manager.requests.count == 0 && wallEquals(empty, @[]), @"Fresh empty artwork never starts a pointless scan");
    [empty close];
}

static void testStaleForceAndCoalescing(void) {
    CacheCase *test = newCase(PreferencesModeLastFmUser, coversA, 1000, NO);
    [test activate];
    check(test.manager.requests.count == 1 && wallEquals(test, coversA) && test.view.artworkRefreshInProgress,
        @"Expired artwork starts a provider refresh while preserving the current wall");
    check([test.view.artworkRefreshSourceIdentifier isEqual:test.preferences.selectedSourceIdentifier] && events(test, NO, NO) == 1,
        @"Cold or stale work exposes its active source and one start notification");
    NSUInteger cancellations = test.manager.cancellations;
    for (NSUInteger i = 0; i < 5; i++) [test.view fetchData];
    check(test.manager.requests.count == 1 && test.manager.cancellations == cancellations && events(test, NO, NO) == 1,
        @"Repeated automatic refreshes coalesce with same-source in-flight work");
    succeed(test, test.manager.requests.lastObject, coversB);
    check(wallEquals(test, coversB) && !test.view.artworkRefreshInProgress && test.view.artworkRefreshSourceIdentifier == nil && events(test, YES, NO) == 1,
        @"Provider success updates the wall and finishes progress once");
    [test.view fetchData];
    check(test.manager.requests.count == 1, @"A just-completed provider success is reused by the next automatic refresh");
    __block NSUInteger callbacks = 0;
    [test.view refreshArtworkWithCompletion:^(NSArray *artwork, NSError *error) { callbacks++; check(!error, @"Forced refresh completes successfully"); } forceReload:YES];
    check(test.manager.requests.count == 2 && test.view.artworkRefreshInProgress, @"Explicit force bypasses otherwise-fresh source artwork");
    succeed(test, test.manager.requests.lastObject, coversA);
    check(callbacks == 1 && events(test, NO, NO) == 2 && events(test, YES, NO) == 2, @"Forced work has one start and terminal event");
    [test close];
}

static void testCooldownAndHost(void) {
    for (NSNumber *hasCache in @[@NO, @YES]) {
        CacheCase *test = newCase(PreferencesModeSpotifyUser, hasCache.boolValue ? coversA : nil, 1000, YES);
        [test activate]; __block NSUInteger callbacks = 0;
        [test.view refreshArtworkWithCompletion:^(NSArray *artwork, NSError *error) {
            callbacks++;
            check(hasCache.boolValue ? (!error && [artwork isEqualToArray:coversA]) : (artwork == nil && error != nil),
                @"Cooldown returns existing artwork or an actionable error without a provider call");
        }];
        check(callbacks == 1 && test.manager.requests.count == 0 && test.events.count == 0, @"Automatic cooldown avoids repeat provider calls and progress flashes");
        [test.view refreshArtworkWithCompletion:nil forceReload:YES];
        check(test.manager.requests.count == 1 && test.view.artworkRefreshInProgress, @"Explicit force bypasses failure cooldown");
        NSError *error = [NSError errorWithDomain:@"FixtureProvider" code:503 userInfo:nil];
        test.manager.requests.lastObject.failure(error);
        check(!test.view.artworkRefreshInProgress && events(test, YES, NO) == 1 && test.events.lastObject[@"error"] == error,
            @"Provider failure terminates generic progress with its error");
        if (hasCache.boolValue) check(wallEquals(test, coversA), @"A failed forced refresh preserves cached visible artwork");
        [test close];
    }
    CacheCase *host = newCase(PreferencesModeAppleMusicLibrary, nil, 0, NO);
    host.preferences.artworks = coversB; [host.preferences setValue:@YES forKey:@"usesSharedSnapshot"];
    [host activate]; [host.view refreshArtworkWithCompletion:nil forceReload:YES];
    check(host.manager.requests.count == 0 && wallEquals(host, coversB) && host.events.count == 0,
        @"Read-only screensaver snapshots never invoke providers, including forced refresh");
    [host close];
}

static void testAllProviderNotifications(void) {
    for (NSNumber *mode in @[@0, @1, @2, @3, @4, @6, @7, @8, @9, @10, @11]) {
        CacheCase *test = newCase(mode.unsignedIntegerValue, nil, 0, NO); [test activate];
        check(test.manager.requests.count == 1 && test.manager.requests.lastObject.startedOnMain && events(test, NO, NO) == 1,
            @"Every provider route starts one main-thread metadata operation and generic progress event");
        CacheRequest *request = test.manager.requests.lastObject;
        if (request.progress) {
            request.progress(2, 5);
            check([test.events.lastObject[@"completed"] unsignedIntegerValue] == 2 && [test.events.lastObject[@"total"] unsignedIntegerValue] == 5,
                @"Apple Music provider counts flow through the generic progress notification");
        }
        succeed(test, request, coversA);
        check(events(test, YES, NO) == 1 && !test.view.artworkRefreshInProgress && test.events.lastObject[@"error"] == nil,
            @"Every provider route has one successful terminal event");
        [test close];
    }
}

static void testCancellationAndCachedDisplay(void) {
    CacheCase *test = newCase(PreferencesModeLastFmUser, coversA, 30, NO); [test activate];
    __block NSUInteger callbacks = 0;
    [test.view refreshArtworkWithCompletion:^(NSArray *artwork, NSError *error) {
        callbacks++; check(error.code == NSURLErrorCancelled && artwork == nil, @"Cancelling metadata finishes its caller with cancellation");
    } forceReload:YES];
    CacheRequest *old = test.manager.requests.lastObject;
    NSTimer *timer = [test.view valueForKey:@"timer"];
    [test.view displayCachedArtwork:coversB];
    check(callbacks == 1 && events(test, YES, YES) == 1 && !test.view.artworkRefreshInProgress && wallEquals(test, coversB),
        @"Direct cached display cancels pending metadata once and draws without scanning");
    check(test.manager.requests.count == 1 && timer.valid && [test.view valueForKey:@"timer"] == timer,
        @"Selecting cached artwork preserves the animation scheduler");
    old.done(coversA); old.failure([NSError errorWithDomain:@"FixtureProvider" code:503 userInfo:nil]);
    check(callbacks == 1 && wallEquals(test, coversB) && events(test, YES, YES) == 1,
        @"Late metadata callbacks after cached display cannot redraw or complete twice");
    [test close];
}

static void testReentry(void) {
    CacheCase *cancelAtStart = newCase(PreferencesModeLastFmUser, nil, 0, NO);
    __weak CacheCase *weakStart = cancelAtStart;
    cancelAtStart.eventAction = ^(NSDictionary *info) {
        if (![info[@"finished"] boolValue]) {
            weakStart.eventAction = nil; [weakStart.view cancelArtworkRefresh];
        }
    };
    [cancelAtStart activate];
    check(cancelAtStart.manager.requests.count == 0 && !cancelAtStart.view.artworkRefreshInProgress && events(cancelAtStart, YES, YES) == 1,
        @"A start observer can cancel before any provider is contacted");
    [cancelAtStart close];

    CacheCase *test = newCase(PreferencesModeLastFmUser, coversA, 30, NO); [test activate];
    __weak CacheCase *weakTest = test;
    __block NSUInteger a = 0, b = 0;
    [test.view refreshArtworkWithCompletion:^(NSArray *artwork, NSError *error) {
        a++; check(error.code == NSURLErrorCancelled, @"Superseded caller sees cancellation during cached-display reentry");
        [weakTest.view refreshArtworkWithCompletion:^(NSArray *replacement, NSError *replacementError) { b++; } forceReload:YES];
    } forceReload:YES];
    CacheRequest *old = test.manager.requests.lastObject;
    [test.view displayCachedArtwork:coversB];
    check(a == 1 && b == 0 && test.manager.requests.count == 2 && test.view.artworkRefreshInProgress && wallEquals(test, coversA),
        @"A replacement started by cancellation wins over the older direct cached display");
    check(![test.events.lastObject[@"finished"] boolValue], @"Older cancellation cannot publish a terminal event over replacement progress");
    old.done(coversB);
    succeed(test, test.manager.requests.lastObject, coversB);
    check(a == 1 && b == 1 && wallEquals(test, coversB) && !test.view.artworkRefreshInProgress,
        @"Reentrant replacement completes once and controls the final wall");
    [test close];

    CacheCase *terminal = newCase(PreferencesModeLastFmUser, coversA, 30, NO); [terminal activate];
    __weak CacheCase *weakTerminal = terminal;
    __block NSUInteger first = 0, second = 0;
    terminal.eventAction = ^(NSDictionary *info) {
        if ([info[@"finished"] boolValue] && ![info[@"cancelled"] boolValue]) {
            weakTerminal.eventAction = nil;
            [weakTerminal.view refreshArtworkWithCompletion:^(NSArray *artwork, NSError *error) { second++; } forceReload:YES];
        }
    };
    [terminal.view refreshArtworkWithCompletion:^(NSArray *artwork, NSError *error) { first++; } forceReload:YES];
    succeed(terminal, terminal.manager.requests.lastObject, coversA);
    check(first == 1 && second == 0 && terminal.manager.requests.count == 2 && terminal.view.artworkRefreshInProgress,
        @"A terminal observer may start a replacement without the old completion clearing its state");
    succeed(terminal, terminal.manager.requests.lastObject, coversB);
    check(first == 1 && second == 1 && !terminal.view.artworkRefreshInProgress, @"Terminal-observer replacement has its own exact-once completion");
    [terminal close];
}

static NSArray *createCovers(void) {
    NSString *directory = [settingsRoot stringByAppendingPathComponent:@"artwork"];
    if (mkdir(directory.fileSystemRepresentation, 0700) != 0) return nil;
    NSMutableArray *artwork = [NSMutableArray new];
    for (NSUInteger index = 0; index < 3; index++) {
        NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:64 pixelsHigh:64
            bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
        [NSGraphicsContext saveGraphicsState]; [NSGraphicsContext setCurrentContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:bitmap]];
        [[NSColor colorWithCalibratedHue:(CGFloat)index / 3 saturation:0.7 brightness:0.8 alpha:1] setFill]; NSRectFill(NSMakeRect(0, 0, 64, 64));
        [NSGraphicsContext restoreGraphicsState];
        NSData *data = [bitmap representationUsingType:NSBitmapImageFileTypeJPEG properties:@{NSImageCompressionFactor: @0.8}];
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
        NSMutableString *name = [NSMutableString new];
        for (NSUInteger byte = 0; byte < sizeof(digest); byte++) [name appendFormat:@"%02x", digest[byte]];
        [name appendString:@".jpg"];
        NSString *path = [directory stringByAppendingPathComponent:name];
        if (![data writeToFile:path atomically:YES] || chmod(path.fileSystemRepresentation, 0600) != 0) return nil;
        id cover = [artworkClass new]; [cover setValue:[NSURL fileURLWithPath:path] forKey:@"artworkUrl"];
        [cover setValue:@"Fixture cache artwork" forKey:@"album"]; [artwork addObject:cover];
    }
    return artwork;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 3) { fprintf(stderr, "usage: artwork-cache-renderer-tests Debug-saver-bundle isolated-settings-directory\n"); return 2; }
        settingsRoot = [NSString stringWithUTF8String:argv[2]];
        setenv("MUSAICFM_SETTINGS_ROOT", settingsRoot.fileSystemRepresentation, 1);
        unsetenv("MUSAICFM_FIXTURE_IMAGES"); unsetenv("MUSAICFM_READ_SHARED_SNAPSHOT");
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSError *error;
        if (![[NSBundle bundleWithPath:[NSString stringWithUTF8String:argv[1]]] loadAndReturnError:&error]) {
            fprintf(stderr, "Cannot load Debug saver: %s\n", error.localizedDescription.UTF8String); return 3;
        }
        preferencesClass = NSClassFromString(@"Preferences"); viewClass = NSClassFromString(@"MusaicFMView"); artworkClass = NSClassFromString(@"Artwork");
        if (![[preferencesClass testDirectory] isEqualToString:settingsRoot]) { fprintf(stderr, "Refusing to run without isolated Debug settings.\n"); return 4; }
        if (![viewClass instancesRespondToSelector:@selector(refreshArtworkWithCompletion:forceReload:)] ||
            ![viewClass instancesRespondToSelector:@selector(displayCachedArtwork:)] ||
            ![preferencesClass instancesRespondToSelector:@selector(freshArtworkForSourceIdentifier:now:)]) {
            fprintf(stderr, "Rebuild the Debug saver with source artwork caching before running.\n"); return 5;
        }
        Method singleton = class_getClassMethod(preferencesClass, @selector(preferences));
        Method reload = class_getInstanceMethod(preferencesClass, @selector(reload));
        Method fixture = class_getInstanceMethod(viewClass, @selector(fixtureArtworks));
        Method fixtureFlag = class_getInstanceMethod(viewClass, @selector(usesFixtureImages));
        Method defaults = class_getClassMethod(NSClassFromString(@"ScreenSaverDefaults"), @selector(defaultsForModuleWithName:));
        IMP singletonIMP = method_setImplementation(singleton, (IMP)fixedPreferences);
        IMP reloadIMP = method_setImplementation(reload, (IMP)noReload);
        IMP fixtureIMP = method_setImplementation(fixture, (IMP)noFixtures);
        IMP fixtureFlagIMP = method_setImplementation(fixtureFlag, (IMP)noFixtureFlag);
        IMP defaultsIMP = method_setImplementation(defaults, (IMP)forbiddenDefaults);
        NSArray *covers = createCovers();
        if (covers.count != 3) { fprintf(stderr, "Could not create private local image fixtures.\n"); return 6; }
        coversA = @[covers[0]]; coversB = @[covers[1], covers[2]];
        testFreshAndEmpty(); testStaleForceAndCoalescing(); testCooldownAndHost();
        testAllProviderNotifications(); testCancellationAndCachedDisplay(); testReentry();
        fixturePreferences = nil;
        method_setImplementation(singleton, singletonIMP); method_setImplementation(reload, reloadIMP);
        method_setImplementation(fixture, fixtureIMP); method_setImplementation(fixtureFlag, fixtureFlagIMP);
        method_setImplementation(defaults, defaultsIMP);
        printf("Artwork cache renderer assertions: %lu; failures: %lu\n", (unsigned long)assertions, (unsigned long)failures);
        return failures ? 1 : 0;
    }
}
