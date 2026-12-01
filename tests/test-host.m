#import <AppKit/AppKit.h>
#import <ScreenSaver/ScreenSaver.h>
#import <objc/runtime.h>
#import <math.h>
#import "../MusaicFM/Preferences.h"

@interface NSObject (MusaicFMTestAPI)
- (void)prepareLayout;
- (void)fetchData;
- (void)cancelArtworkRefresh;
- (void)animate;
- (void)refreshArtworkWithCompletion:(void (^)(NSArray *, NSError *))completion;
- (void)configure:(id)item forUrl:(NSURL *)url andType:(NSInteger)type;
@end

typedef void (^TestImageCompletion)(NSImage *, NSData *, NSError *, NSInteger, BOOL, NSURL *);
@interface PendingImageOperation : NSObject
@property (nonatomic) BOOL cancelled;
@property (nonatomic, copy) TestImageCompletion completion;
@property (nonatomic, copy) NSURL *url;
- (void)cancel;
@end
@implementation PendingImageOperation
- (void)cancel { self.cancelled = YES; }
@end

static NSMutableArray<PendingImageOperation *> *pendingImages;
static id holdImageRequest(id object, SEL selector, NSURL *url, NSUInteger options,
                           id progress, TestImageCompletion completion) {
    PendingImageOperation *operation = [PendingImageOperation new];
    operation.completion = completion;
    operation.url = url;
    [pendingImages addObject:operation];
    return operation;
}

@interface HeldArtworkRequest : NSObject
@property (nonatomic, copy) void (^done)(NSArray *);
@property (nonatomic, copy) void (^failure)(NSError *);
@property (nonatomic) BOOL createdOnMainThread;
@property (nonatomic, copy) void (^progress)(NSUInteger, NSUInteger);
@end
@implementation HeldArtworkRequest
@end

@interface HeldArtworkManager : NSObject
@property (nonatomic, strong) NSMutableArray<HeldArtworkRequest *> *requests;
@property (nonatomic) NSUInteger cancellations;
- (void)cancelAllRequests;
- (void)performLastfmWeekly:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
- (void)performLastfmTag:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
- (void)performSpotifyUserAlbums:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
- (void)performSpotifyReleases:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
- (void)performSpotifyLikedSongs:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
- (void)performAppleMusicLibraryWithProgress:(void (^)(NSUInteger, NSUInteger))progress completion:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure;
@end
@implementation HeldArtworkManager
- (instancetype)init { self = [super init]; if (self) self.requests = [NSMutableArray new]; return self; }
- (void)cancelAllRequests { self.cancellations++; }
- (void)performLastfmWeekly:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure {
    HeldArtworkRequest *request = [HeldArtworkRequest new];
    request.done = done; request.failure = failure;
    request.createdOnMainThread = NSThread.isMainThread;
    [self.requests addObject:request];
}
- (void)performLastfmTag:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure { [self performLastfmWeekly:done andFailure:failure]; }
- (void)performSpotifyUserAlbums:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure { [self performLastfmWeekly:done andFailure:failure]; }
- (void)performSpotifyReleases:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure { [self performLastfmWeekly:done andFailure:failure]; }
- (void)performSpotifyLikedSongs:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure { [self performLastfmWeekly:done andFailure:failure]; }
- (void)performAppleMusicLibraryWithProgress:(void (^)(NSUInteger, NSUInteger))progress completion:(void (^)(NSArray *))done andFailure:(void (^)(NSError *))failure {
    [self performLastfmWeekly:done andFailure:failure];
    self.requests.lastObject.progress = progress;
}
@end
static id noFixtureImages(id object, SEL selector) { return nil; }
static BOOL notUsingFixtureImages(id object, SEL selector) { return NO; }

static NSUInteger assertions;
static NSUInteger failures;
static NSUInteger reloadCount;
static IMP originalReload;
static __weak NSCollectionView *observedCollection;

static void check(BOOL condition, NSString *message) {
    assertions++;
    printf("%s %s\n", condition ? "PASS" : "FAIL", message.UTF8String);
    if (!condition) failures++;
}

static void countReload(id object, SEL selector) {
    if (object == observedCollection) reloadCount++;
    ((void (*)(id, SEL))originalReload)(object, selector);
}

static void pump(NSTimeInterval duration) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:duration];
    while (end.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:MIN(0.02, end.timeIntervalSinceNow)]];
    }
}

static BOOL capture(NSView *view, NSString *path) {
    [view layoutSubtreeIfNeeded];
    [view displayIfNeeded];
    NSBitmapImageRep *rep = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:rep];
    NSData *data = [rep representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return [data writeToFile:path atomically:YES];
}

static BOOL finiteGeometry(NSView *view) {
    NSCollectionView *collection = [view valueForKey:@"collectionView"];
    NSCollectionViewFlowLayout *layout = (id)collection.collectionViewLayout;
    NSRect frame = collection.frame;
    return isfinite(frame.origin.x) && isfinite(frame.origin.y) &&
           isfinite(frame.size.width) && isfinite(frame.size.height) &&
           isfinite(layout.itemSize.width) && isfinite(layout.itemSize.height);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 5) {
            fprintf(stderr, "usage: test-host saver-path fixture-directory isolated-settings-directory evidence-directory\n");
            return 2;
        }
        NSString *saverPath = [NSString stringWithUTF8String:argv[1]];
        NSString *fixturePath = [NSString stringWithUTF8String:argv[2]];
        NSString *settingsPath = [NSString stringWithUTF8String:argv[3]];
        NSString *evidencePath = [NSString stringWithUTF8String:argv[4]];
        setenv("MUSAICFM_FIXTURE_IMAGES", fixturePath.fileSystemRepresentation, 1);
        setenv("MUSAICFM_SETTINGS_ROOT", settingsPath.fileSystemRepresentation, 1);
        [[NSFileManager defaultManager] createDirectoryAtPath:evidencePath withIntermediateDirectories:YES attributes:nil error:nil];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSError *loadError;
        NSBundle *bundle = [NSBundle bundleWithPath:saverPath];
        if (![bundle loadAndReturnError:&loadError]) {
            NSLog(@"Cannot load saver: %@", loadError); return 3;
        }
        Class viewClass = NSClassFromString(@"MusaicFMView");
        Class preferencesClass = NSClassFromString(@"Preferences");
        Preferences *preferences = [preferencesClass preferences];
        [preferences setValue:@4 forKey:@"rows"];
        [preferences setValue:@30 forKey:@"delays"];
        [preferences synchronize];
        ScreenSaverView *view = [[viewClass alloc] initWithFrame:NSMakeRect(0, 0, 1200, 720) isPreview:YES];
        view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        NSWindow *window = [[NSWindow alloc] initWithContentRect:view.frame
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
            backing:NSBackingStoreBuffered defer:NO];
        window.title = @"MusaicFM — macOS 27 local fixture verification";
        window.contentView = view;
        [window makeKeyAndOrderFront:nil];
        [view startAnimation];
        pump(0.7);
        check([[view valueForKey:@"totalItems"] count] == 96, @"Loads 96 local fixture artworks without provider calls");
        check([[view valueForKey:@"currentItems"] count] > 0, @"Populates the visible artwork wall");
        check(finiteGeometry(view), @"Initial layout has finite geometry");

        NSCollectionView *collection = [view valueForKey:@"collectionView"];
        observedCollection = collection;
        Method reload = class_getInstanceMethod(NSCollectionView.class, @selector(reloadData));
        originalReload = method_setImplementation(reload, (IMP)countReload);
        [view layoutSubtreeIfNeeded];
        NSArray *assignments = [[view valueForKey:@"currentItems"] copy];
        NSUInteger reloadBaseline = reloadCount;
        for (NSUInteger index = 0; index < 10; index++) [view layout];
        check(reloadCount == reloadBaseline, @"Ten unchanged layouts cause zero collection reloads");
        check([assignments isEqualToArray:[view valueForKey:@"currentItems"]], @"Ten unchanged layouts preserve artwork assignments");
        method_setImplementation(reload, originalReload);

        NSTimer *timer = [view valueForKey:@"timer"];
        check(timer.valid, @"Active view owns a valid independent animation timer");
        [view startAnimation];
        check([view valueForKey:@"timer"] == timer, @"Repeated start reuses the active timer");
        NSCollectionViewItem *first = [collection itemAtIndex:0];
        NSImage *previousImage = first.imageView.image;
        check(previousImage != nil, @"Fixture tile has a rendered image before failure test");
        [(id)view configure:first forUrl:[NSURL fileURLWithPath:[fixturePath stringByAppendingPathComponent:@"missing-fixture.png"]] andType:0];
        pump(0.1);
        check(first.imageView.image == previousImage, @"Failed replacement preserves the previous tile image");
        check(((NSTimer *)[view valueForKey:@"timer"]).valid, @"Failed replacement leaves the animation scheduler running");

        // Deliver deliberately stale image callbacks after replacement and after stop.
        // The real renderer and item identity guards run; only the downloader is held.
        Class imageManager = NSClassFromString(@"SDWebImageManager");
        Method loadImage = class_getInstanceMethod(imageManager,
            NSSelectorFromString(@"loadImageWithURL:options:progress:completed:"));
        check(loadImage != NULL, @"Can intercept the image downloader for delayed-completion fixtures");
        if (loadImage) {
            pendingImages = [NSMutableArray new];
            IMP originalLoad = method_setImplementation(loadImage, (IMP)holdImageRequest);
            [(id)view configure:first forUrl:[NSURL URLWithString:@"https://example.invalid/delayed-a.jpg"] andType:0];
            [(id)view configure:first forUrl:[NSURL URLWithString:@"https://example.invalid/delayed-b.jpg"] andType:0];
            check(pendingImages.count == 2 && pendingImages[0].cancelled,
                  @"Replacing a tile cancels the previous image operation");
            NSImage *imageA = [[NSImage alloc] initWithContentsOfFile:[fixturePath stringByAppendingPathComponent:@"fixture-95.png"]];
            NSImage *imageB = [[NSImage alloc] initWithContentsOfFile:[fixturePath stringByAppendingPathComponent:@"fixture-94.png"]];
            pendingImages[0].completion(imageA, nil, nil, 0, YES, pendingImages[0].url);
            check(first.imageView.image == previousImage, @"Late completion from replaced request cannot overwrite the tile");
            pendingImages[1].completion(imageB, nil, nil, 0, YES, pendingImages[1].url);
            check(first.imageView.image == imageB, @"Current request completion still updates the tile");
            [(id)view configure:first forUrl:[NSURL URLWithString:@"https://example.invalid/delayed-c.jpg"] andType:0];
            PendingImageOperation *stoppedOperation = pendingImages.lastObject;
            [view stopAnimation];
            stoppedOperation.completion(imageA, nil, nil, 0, YES, stoppedOperation.url);
            check(stoppedOperation.cancelled && first.imageView.image == imageB,
                  @"Stopping cancels image work and rejects its late completion");
            method_setImplementation(loadImage, originalLoad);
            pendingImages = nil;
            [view startAnimation];
        }

        // Verify the public refresh completion contract separately from UI Save.
        // A held fake provider exercises cancellation/races without network traffic.
        Method fixtureMethod = class_getInstanceMethod(viewClass, NSSelectorFromString(@"fixtureArtworks"));
        Method fixtureFlagMethod = class_getInstanceMethod(viewClass, NSSelectorFromString(@"usesFixtureImages"));
        IMP originalFixture = method_setImplementation(fixtureMethod, (IMP)noFixtureImages);
        IMP originalFixtureFlag = method_setImplementation(fixtureFlagMethod, (IMP)notUsingFixtureImages);
        id originalManager = [view valueForKey:@"manager"];
        HeldArtworkManager *provider = [HeldArtworkManager new];
        [view setValue:provider forKey:@"manager"];
        PreferencesMode previousMode = preferences.mode;
        preferences.mode = PreferencesModeLastFmUser;
        NSArray *fixtureArtworks = [[view valueForKey:@"totalItems"] copy];
        __block NSUInteger completionA = 0, completionB = 0;
        __block NSError *errorA, *errorB;
        [(id)view refreshArtworkWithCompletion:^(NSArray *items, NSError *error) { completionA++; errorA = error; }];
        HeldArtworkRequest *requestA = provider.requests.lastObject;
        [(id)view refreshArtworkWithCompletion:^(NSArray *items, NSError *error) { completionB++; errorB = error; }];
        HeldArtworkRequest *requestB = provider.requests.lastObject;
        check(completionA == 1 && errorA.code == NSURLErrorCancelled && completionB == 0,
              @"Superseding a held refresh completes the previous caller exactly once with cancellation");
        [view stopAnimation];
        check(completionB == 1 && errorB.code == NSURLErrorCancelled,
              @"Stopping completes a pending refresh exactly once with cancellation");
        requestA.done(fixtureArtworks);
        requestB.failure([NSError errorWithDomain:@"MusaicFMFixture" code:503 userInfo:nil]);
        check(completionA == 1 && completionB == 1,
              @"Late provider success and failure after cancellation cannot complete callers twice");
        __block NSUInteger inactiveCompletions = 0;
        [(id)view refreshArtworkWithCompletion:^(NSArray *items, NSError *error) {
            if (error.code == NSURLErrorCancelled) inactiveCompletions++;
        }];
        check(inactiveCompletions == 1, @"Refreshing an inactive view completes immediately with cancellation");
        [view startAnimation];
        __block NSUInteger successCompletions = 0;
        [(id)view refreshArtworkWithCompletion:^(NSArray *items, NSError *error) {
            if (!error && items.count == fixtureArtworks.count && NSThread.isMainThread) successCompletions++;
        }];
        HeldArtworkRequest *successfulRequest = provider.requests.lastObject;
        successfulRequest.done(fixtureArtworks);
        successfulRequest.done(fixtureArtworks);
        check(successCompletions == 1, @"Successful provider refresh completes on main exactly once even with duplicate provider callbacks");
        __block NSUInteger failureCompletions = 0;
        [(id)view refreshArtworkWithCompletion:^(NSArray *items, NSError *error) {
            if (error.code == 503 && NSThread.isMainThread) failureCompletions++;
        }];
        HeldArtworkRequest *failedRequest = provider.requests.lastObject;
        NSError *providerError = [NSError errorWithDomain:@"MusaicFMFixture" code:503 userInfo:nil];
        failedRequest.failure(providerError);
        failedRequest.failure(providerError);
        check(failureCompletions == 1, @"Failed provider refresh completes on main exactly once");
        __block NSUInteger backgroundCompletions = 0;
        NSUInteger requestsBeforeBackground = provider.requests.count;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            [(id)view refreshArtworkWithCompletion:^(NSArray *items, NSError *error) {
                if (error.code == NSURLErrorCancelled && NSThread.isMainThread) backgroundCompletions++;
            }];
        });
        pump(0.1);
        check(provider.requests.count == requestsBeforeBackground + 1 && provider.requests.lastObject.createdOnMainThread,
              @"A background refresh request is marshalled to the main thread before touching provider/UI state");
        [view stopAnimation];
        check(backgroundCompletions == 1, @"Background-requested refresh cancellation is delivered once on the main thread");

        // Music refresh progress must follow the current metadata generation;
        // cancelling a scan must leave an already-rendered wall running.
        [view startAnimation];
        // Generic progress now also covers the startup Last.fm request. End
        // that independent request before observing each Music dispatch below.
        [(id)view cancelArtworkRefresh];
        NSMutableArray<NSDictionary *> *musicEvents = [NSMutableArray new];
        id musicObserver = [NSNotificationCenter.defaultCenter addObserverForName:@"com.obrhoff.MusaicFM.artworkRefreshProgress"
            object:view queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
                [musicEvents addObject:note.userInfo.copy];
                check(NSThread.isMainThread, @"Apple Music progress notifications are posted on the main thread");
            }];
        NSArray<NSNumber *> *musicModes = @[@6, @7, @8, @9, @10, @11];
        for (NSNumber *mode in musicModes) {
            preferences.mode = mode.unsignedIntegerValue;
            [musicEvents removeAllObjects];
            __block NSUInteger musicCompletions = 0;
            [(id)view refreshArtworkWithCompletion:^(NSArray *items, NSError *error) {
                if (!error && [items isEqualToArray:fixtureArtworks]) musicCompletions++;
            }];
            HeldArtworkRequest *music = provider.requests.lastObject;
            check(music.progress != nil && musicEvents.count == 1 && ![musicEvents.lastObject[@"finished"] boolValue],
                  [NSString stringWithFormat:@"Apple Music mode %@ dispatches a helper scan and posts initial progress", mode]);
            music.progress(3, 9);
            check([musicEvents.lastObject[@"completed"] unsignedIntegerValue] == 3 &&
                  [musicEvents.lastObject[@"total"] unsignedIntegerValue] == 9,
                  @"Apple Music progress carries completed and total counts");
            music.done(fixtureArtworks);
            check(musicCompletions == 1 && [musicEvents.lastObject[@"finished"] boolValue] &&
                  ![musicEvents.lastObject[@"cancelled"] boolValue],
                  @"A successful Music scan completes once and posts terminal progress");
        }
        preferences.mode = PreferencesModeAppleMusicLibrary;
        [(id)view refreshArtworkWithCompletion:nil];
        provider.requests.lastObject.failure(providerError);
        check([musicEvents.lastObject[@"finished"] boolValue] && musicEvents.lastObject[@"error"] == providerError &&
              ![musicEvents.lastObject[@"cancelled"] boolValue],
              @"Automatic Music refresh exposes its terminal error to Settings status observers");
        __block NSUInteger scanCancellations = 0;
        [(id)view refreshArtworkWithCompletion:^(NSArray *items, NSError *error) {
            if (error.code == NSURLErrorCancelled) scanCancellations++;
        }];
        HeldArtworkRequest *cancelledMusic = provider.requests.lastObject;
        NSTimer *wallTimer = [view valueForKey:@"timer"];
        NSArray *wallAssignments = [[view valueForKey:@"currentItems"] copy];
        NSUInteger imageGenerationBeforeCancel = [[view valueForKey:@"imageGeneration"] unsignedIntegerValue];
        NSUInteger managerCancelsBefore = provider.cancellations;
        [(id)view cancelArtworkRefresh];
        check(scanCancellations == 1 && provider.cancellations == managerCancelsBefore + 1,
              @"Cancel Music scan cancels metadata and completes its caller exactly once");
        check([view valueForKey:@"timer"] == wallTimer && wallTimer.valid &&
              [[view valueForKey:@"renderingActive"] boolValue] &&
              [wallAssignments isEqualToArray:[view valueForKey:@"currentItems"]] &&
              [[view valueForKey:@"imageGeneration"] unsignedIntegerValue] == imageGenerationBeforeCancel,
              @"Cancel Music scan preserves the wall, animation timer, and image operations");
        check([musicEvents.lastObject[@"finished"] boolValue] && [musicEvents.lastObject[@"cancelled"] boolValue],
              @"Cancel Music scan posts a terminal cancellation event");
        NSUInteger eventsAfterCancel = musicEvents.count;
        cancelledMusic.progress(9, 9);
        cancelledMusic.done(@[]);
        check(musicEvents.count == eventsAfterCancel && scanCancellations == 1 &&
              [wallAssignments isEqualToArray:[view valueForKey:@"currentItems"]],
              @"Late Music progress and completion cannot change a cancelled wall or finish twice");

        // A cancelled caller can synchronously request a replacement. The old
        // terminal event must not hide that replacement's progress.
        __block NSUInteger replacementCompletions = 0;
        [(id)view refreshArtworkWithCompletion:^(NSArray *items, NSError *error) {
            if (error.code != NSURLErrorCancelled) return;
            [(id)view refreshArtworkWithCompletion:^(NSArray *replacement, NSError *replacementError) {
                if (!replacementError) replacementCompletions++;
            }];
        }];
        HeldArtworkRequest *replacedMusic = provider.requests.lastObject;
        [(id)view cancelArtworkRefresh];
        HeldArtworkRequest *replacementMusic = provider.requests.lastObject;
        check(replacementMusic != replacedMusic && ![musicEvents.lastObject[@"finished"] boolValue] &&
              ![musicEvents.lastObject[@"cancelled"] boolValue],
              @"A reentrant replacement keeps its progress visible after cancellation of the prior scan");
        NSUInteger replacementEventCount = musicEvents.count;
        replacedMusic.progress(8, 9);
        replacedMusic.failure(providerError);
        check(musicEvents.count == replacementEventCount && replacementCompletions == 0,
              @"An obsolete Music scan cannot finish or hide replacement progress");
        replacementMusic.done(fixtureArtworks);
        check(replacementCompletions == 1 && [musicEvents.lastObject[@"finished"] boolValue],
              @"The replacement Music scan still finishes normally");
        [NSNotificationCenter.defaultCenter removeObserver:musicObserver];

        // All system-host sources are read-only snapshot consumers, including Last.fm.
        // Disable the debug image input and remove the key to prove no provider/key is needed.
        [view startAnimation];
        NSArray *previousArtworks = [preferences.artworks copy];
        NSString *previousLastfmKey = [preferences.lastfmAPIKey copy];
        [preferences setValue:@YES forKey:@"usesSharedSnapshot"];
        preferences.artworks = fixtureArtworks;
        preferences.lastfmAPIKey = nil;
        const char *fixtureEnvironment = getenv("MUSAICFM_FIXTURE_IMAGES");
        NSString *previousFixtureEnvironment = fixtureEnvironment ? [NSString stringWithUTF8String:fixtureEnvironment] : nil;
        unsetenv("MUSAICFM_FIXTURE_IMAGES");
        NSUInteger providerRequestsBeforeSnapshots = provider.requests.count;
        NSArray<NSString *> *modeNames = @[@"Last.fm user albums", @"Last.fm tag albums", @"Spotify saved albums", @"Spotify new releases", @"Spotify liked-song albums",
            @"Apple Music library", @"Apple Music favourite albums", @"Apple Music favourite songs", @"Apple Music playlist", @"Apple Music recently added", @"Apple Music recently played"];
        NSArray<NSNumber *> *modeValues = @[@0, @1, @2, @3, @4, @6, @7, @8, @9, @10, @11];
        for (NSUInteger mode = 0; mode < modeNames.count; mode++) {
            preferences.mode = modeValues[mode].unsignedIntegerValue;
            __block NSUInteger snapshotCompletions = 0;
            __block BOOL snapshotMatches = NO;
            [(id)view refreshArtworkWithCompletion:^(NSArray *items, NSError *error) {
                snapshotCompletions++;
                snapshotMatches = !error && [items isEqualToArray:fixtureArtworks];
            }];
            check(snapshotCompletions == 1 && snapshotMatches,
                  [NSString stringWithFormat:@"System-host %@ renders its saved snapshot without provider access", modeNames[mode]]);
        }
        check(provider.requests.count == providerRequestsBeforeSnapshots,
              @"All eleven host source modes issue zero provider requests and require no Last.fm key or Music library access");
        if (previousFixtureEnvironment) setenv("MUSAICFM_FIXTURE_IMAGES", previousFixtureEnvironment.fileSystemRepresentation, 1);
        [preferences setValue:@NO forKey:@"usesSharedSnapshot"];
        preferences.artworks = previousArtworks;
        preferences.lastfmAPIKey = previousLastfmKey;
        [view stopAnimation];
        [view setValue:originalManager forKey:@"manager"];
        method_setImplementation(fixtureMethod, originalFixture);
        method_setImplementation(fixtureFlagMethod, originalFixtureFlag);
        preferences.mode = previousMode;
        [view startAnimation];

        BOOL stoppedCleanly = YES, startedCleanly = YES, duplicateStartStable = YES;
        for (NSUInteger index = 0; index < 20; index++) {
            NSTimer *oldTimer = [view valueForKey:@"timer"];
            [view stopAnimation];
            stoppedCleanly &= !oldTimer.valid && [view valueForKey:@"timer"] == nil && ![[view valueForKey:@"renderingActive"] boolValue];
            [view startAnimation];
            NSTimer *newTimer = [view valueForKey:@"timer"];
            startedCleanly &= newTimer.valid && [[view valueForKey:@"renderingActive"] boolValue];
            [view startAnimation];
            duplicateStartStable &= [view valueForKey:@"timer"] == newTimer;
        }
        check(stoppedCleanly, @"Twenty stop cycles invalidate/release timers and mark the view inactive");
        check(startedCleanly, @"Twenty start cycles restore one active timer");
        check(duplicateStartStable, @"Repeated starts do not replace or duplicate active timers");

        [view stopAnimation];
        [view setFrameSize:NSZeroSize];
        [(id)view prepareLayout];
        check(finiteGeometry(view), @"Zero-size layout remains finite and completes");
        check([[view valueForKey:@"currentItems"] count] == 0, @"Zero-size layout does not allocate visible tiles");
        [view startAnimation];
        [preferences setValue:@1 forKey:@"rows"];
        [view setFrameSize:NSMakeSize(300, 300)];
        [(id)view prepareLayout];
        check([[view valueForKey:@"currentItems"] count] == 1, @"Square one-row viewport supports exactly one tile");
        for (NSUInteger index = 0; index < 20; index++) [(id)view animate];
        check([[view valueForKey:@"renderingActive"] boolValue] && [[view valueForKey:@"currentItems"] count] == 1 && finiteGeometry(view), @"One-tile replacement completes repeatedly without random-index loop");
        [preferences setValue:@0 forKey:@"rows"];
        [(id)view prepareLayout];
        check(finiteGeometry(view), @"Invalid zero rows cannot produce non-finite geometry");
        [preferences setValue:@4 forKey:@"rows"];
        [preferences synchronize];
        [window setContentSize:NSMakeSize(1200, 720)];
        [view setFrameSize:NSMakeSize(1200, 720)];
        [(id)view prepareLayout];
        [view startAnimation];
        [(id)view fetchData];
        pump(0.7);
        check(capture(view, [evidencePath stringByAppendingPathComponent:@"fixture-wall-1200x720.png"]), @"Captured actual AppKit wall at 1200 × 720");
        [window setContentSize:NSMakeSize(780, 860)];
        [view setFrameSize:NSMakeSize(780, 860)];
        [(id)view prepareLayout];
        pump(0.7);
        check(finiteGeometry(view), @"Portrait resize keeps tile geometry finite");
        check(capture(view, [evidencePath stringByAppendingPathComponent:@"fixture-wall-780x860.png"]), @"Captured actual AppKit wall after portrait resize");

        NSTimer *attachedTimer = [view valueForKey:@"timer"];
        window.contentView = [[NSView alloc] initWithFrame:window.contentView.frame];
        pump(0.05);
        check(!attachedTimer.valid && [view valueForKey:@"timer"] == nil, @"Detaching the view cancels its timer even without a host stop callback");
        [window orderOut:nil];
        printf("\nRenderer assertions: %lu; failures: %lu\n", (unsigned long)assertions, (unsigned long)failures);
        printf("Evidence is an AppKit test-host render using explicitly labelled local fixtures. It is not a lock-screen/legacy-host or live-provider test.\n");
        return failures ? 1 : 0;
    }
}
