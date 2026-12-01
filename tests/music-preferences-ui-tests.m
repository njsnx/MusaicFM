#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import "../MusaicFM/PreferencesViewController.h"
#import "../MusaicFM/Preferences.h"
#import "../MusaicFM/Artwork.h"
#import "../MusaicFM/AppleMusicArtworkStore.h"

@interface NSObject (MusicPreferencesTestAPI)
- (void)didSelectService:(id)sender;
- (void)serviceSourceChanged:(id)sender;
- (void)refreshSelectedService:(id)sender;
- (void)cancelSelectedService:(id)sender;
- (void)artworkChangesChanged:(id)sender;
- (void)artworkTransitionChanged:(id)sender;
- (void)chooseArtworkTransitions:(id)sender;
- (void)applyArtworkTransitions:(id)sender;
- (void)cancelArtworkTransitions:(id)sender;
- (void)transitionMixChanged:(id)sender;
- (void)noteArtworkSuccess:(NSArray *)artworks forSourceIdentifier:(NSString *)source atDate:(NSDate *)date;
- (void)noteArtworkFailure:(NSError *)error forSourceIdentifier:(NSString *)source atDate:(NSDate *)date;
- (NSArray *)freshArtworkForSourceIdentifier:(NSString *)source now:(NSDate *)date;
- (NSDate *)artworkLastSuccessForSourceIdentifier:(NSString *)source;
- (NSDate *)retryAfterForSourceIdentifier:(NSString *)source now:(NSDate *)date;
- (void)dismissViewController:(id)sender;
- (void)prepareData:(NSArray *)items;
- (BOOL)applySnapshot:(NSData *)data;
@end

@interface HeldRefresh : NSObject
@property (nonatomic, weak) id view;
@property (nonatomic, copy) void (^completion)(NSArray *, NSError *);
@property (nonatomic, copy) NSString *sourceIdentifier;
@property (nonatomic) BOOL forced;
@property (nonatomic) BOOL cancelled;
@property (nonatomic) BOOL finished;
@end
@implementation HeldRefresh
@end

static NSUInteger unexpectedNetworkRequests;
static IMP originalSessionConfiguration;
@interface BlockedFixtureURLProtocol : NSURLProtocol
@end
@implementation BlockedFixtureURLProtocol
+ (BOOL)canInitWithRequest:(NSURLRequest *)request { return [@[@"http", @"https"] containsObject:request.URL.scheme.lowercaseString]; }
+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request { return request; }
- (void)startLoading {
    @synchronized (BlockedFixtureURLProtocol.class) { unexpectedNetworkRequests++; }
    [self.client URLProtocol:self didFailWithError:[NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorNotConnectedToInternet
        userInfo:@{NSLocalizedDescriptionKey:@"Network access is disabled in this native UI fixture."}]];
}
- (void)stopLoading {}
@end
static NSURLSessionConfiguration *isolatedSessionConfiguration(id cls, SEL selector) {
    NSURLSessionConfiguration *configuration = ((id (*)(id, SEL))originalSessionConfiguration)(cls, selector);
    configuration.protocolClasses = [@[BlockedFixtureURLProtocol.class] arrayByAddingObjectsFromArray:configuration.protocolClasses ?: @[]];
    return configuration;
}

static NSMutableArray<HeldRefresh *> *refreshes;
static IMP originalCancelRefresh;
static NSUInteger assertions;
static NSUInteger failures;
static NSUInteger playlistQueries;

static void check(BOOL condition, NSString *message) {
    assertions++;
    printf("%s %s\n", condition ? "PASS" : "FAIL", message.UTF8String);
    if (!condition) failures++;
}

static void pump(NSTimeInterval duration) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:duration];
    while (end.timeIntervalSinceNow > 0) [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
        beforeDate:[NSDate dateWithTimeIntervalSinceNow:MIN(0.02, end.timeIntervalSinceNow)]];
}

static void recordRefresh(id view, void (^completion)(NSArray *, NSError *), BOOL force) {
    HeldRefresh *operation = [HeldRefresh new];
    operation.view = view; operation.completion = completion; operation.forced = force;
    operation.sourceIdentifier = [[Preferences preferences].selectedSourceIdentifier copy];
    [refreshes addObject:operation];
}
static void holdRefresh(id view, SEL selector, void (^completion)(NSArray *, NSError *)) {
    recordRefresh(view, completion, NO);
}
static void holdForcedRefresh(id view, SEL selector, void (^completion)(NSArray *, NSError *), BOOL force) {
    recordRefresh(view, completion, force);
}

static void cancelRefresh(id view, SEL selector) {
    ((void (*)(id, SEL))originalCancelRefresh)(view, selector);
    for (HeldRefresh *operation in refreshes.copy) {
        if (operation.view != view || operation.finished) continue;
        operation.finished = YES; operation.cancelled = YES;
        if (operation.completion) operation.completion(nil, [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled
            userInfo:@{NSLocalizedDescriptionKey:@"The fixture refresh was cancelled."}]);
    }
}

static void fixturePlaylists(id provider, SEL selector, void (^completion)(NSArray *, NSError *)) {
    playlistQueries++;
    completion(@[@{@"id":@"FIXTURE-PLAYLIST", @"name":@"Fixture playlist"}], nil);
}
static void rejectProviderFetch(id provider, SEL selector, void (^progress)(NSUInteger, NSUInteger), void (^completion)(NSArray *, NSError *)) {
    completion(nil, [NSError errorWithDomain:@"MusaicFMFixture" code:1
        userInfo:@{NSLocalizedDescriptionKey:@"Provider access is disabled in this native UI fixture."}]);
}
static void ignoreProviderCancel(id provider, SEL selector) {}

static HeldRefresh *pendingRefresh(void) {
    for (HeldRefresh *operation in refreshes.reverseObjectEnumerator) if (!operation.finished) return operation;
    return nil;
}

static void deliver(HeldRefresh *operation, NSArray *artworks, NSError *error) {
    if (!operation) return;
    operation.finished = YES;
    // Held renderer callbacks stand in for the renderer's normal bookkeeping.
    // Public cache APIs keep the fixture independent of cache implementation details.
    if (!operation.cancelled) {
        if (error) [(id)[Preferences preferences] noteArtworkFailure:error forSourceIdentifier:operation.sourceIdentifier atDate:NSDate.date];
        else [(id)[Preferences preferences] noteArtworkSuccess:artworks ?: @[] forSourceIdentifier:operation.sourceIdentifier atDate:NSDate.date];
    }
    if (operation.completion) operation.completion(artworks, error);
    pump(0.05);
}

static BOOL fitsWindow(NSView *view, NSWindow *window) {
    if (!view || !view.superview || NSWidth(view.bounds) <= 0 || NSHeight(view.bounds) <= 0) return NO;
    NSRect frame = [view convertRect:view.bounds toView:window.contentView];
    return NSContainsRect(NSInsetRect(window.contentView.bounds, -1, -1), frame);
}

static NSSet *popupTags(NSPopUpButton *popup) {
    NSMutableSet *tags = [NSMutableSet new];
    for (NSMenuItem *item in popup.itemArray) if (!item.isSeparatorItem) [tags addObject:@(item.tag)];
    return tags;
}

static NSUInteger visiblePaneCount(NSArray<NSView *> *panes) {
    NSUInteger visible = 0;
    for (NSView *pane in panes) if (!pane.isHiddenOrHasHiddenAncestor) visible++;
    return visible;
}

static NSUInteger selectedButtonCount(NSArray<NSButton *> *buttons) {
    NSUInteger selected = 0;
    for (NSButton *button in buttons) if (button.state == NSControlStateValueOn) selected++;
    return selected;
}

static NSInteger integerProperty(id object, NSString *key) { return [[object valueForKey:key] integerValue]; }

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 4) {
            fprintf(stderr, "usage: music-preferences-ui-tests settings-directory artwork-fixtures-directory evidence-directory\n");
            return 2;
        }
        NSString *settings = [NSString stringWithUTF8String:argv[1]];
        NSString *fixtureDirectory = [NSString stringWithUTF8String:argv[2]];
        NSString *evidence = [NSString stringWithUTF8String:argv[3]];
        setenv("MUSAICFM_SETTINGS_ROOT", settings.fileSystemRepresentation, 1);
        setenv("MUSAICFM_FIXTURE_IMAGES", fixtureDirectory.fileSystemRepresentation, 1);
        [[NSFileManager defaultManager] createDirectoryAtPath:evidence withIntermediateDirectories:YES attributes:nil error:NULL];
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        refreshes = [NSMutableArray new];
        Method sessionConfiguration = class_getClassMethod(NSURLSessionConfiguration.class, @selector(defaultSessionConfiguration));
        originalSessionConfiguration = method_setImplementation(sessionConfiguration, (IMP)isolatedSessionConfiguration);
        Class rendererClass = NSClassFromString(@"MusaicFMView");
        Method refreshMethod = class_getInstanceMethod(rendererClass, NSSelectorFromString(@"refreshArtworkWithCompletion:"));
        Method forcedRefreshMethod = class_getInstanceMethod(rendererClass, NSSelectorFromString(@"refreshArtworkWithCompletion:forceReload:"));
        Method cancelMethod = class_getInstanceMethod(rendererClass, NSSelectorFromString(@"cancelArtworkRefresh"));
        check(rendererClass && refreshMethod && forcedRefreshMethod && cancelMethod, @"Automatic, forced, and cancelled refreshes are intercepted before native UI construction");
        if (!rendererClass || !refreshMethod || !forcedRefreshMethod || !cancelMethod) return 1;
        IMP originalRefresh = method_setImplementation(refreshMethod, (IMP)holdRefresh);
        IMP originalForcedRefresh = method_setImplementation(forcedRefreshMethod, (IMP)holdForcedRefresh);
        originalCancelRefresh = method_setImplementation(cancelMethod, (IMP)cancelRefresh);
        Class musicClass = NSClassFromString(@"AppleMusicLibrary");
        Method playlistMethod = class_getInstanceMethod(musicClass, NSSelectorFromString(@"loadPlaylistsWithCompletion:"));
        Method musicFetchMethod = class_getInstanceMethod(musicClass, NSSelectorFromString(@"fetchArtworkWithProgress:completion:"));
        Method musicCancelMethod = class_getInstanceMethod(musicClass, @selector(cancel));
        IMP originalPlaylists = playlistMethod ? method_setImplementation(playlistMethod, (IMP)fixturePlaylists) : NULL;
        IMP originalMusicFetch = musicFetchMethod ? method_setImplementation(musicFetchMethod, (IMP)rejectProviderFetch) : NULL;
        IMP originalMusicCancel = musicCancelMethod ? method_setImplementation(musicCancelMethod, (IMP)ignoreProviderCancel) : NULL;

        Preferences *defaults = [Preferences new];
        check(integerProperty(defaults, @"artworkTransitionStyles") == 63, @"Fresh preferences enable the random mix of all six artwork transitions");
        check(integerProperty(defaults, @"artworkChangesMinimum") == 5 && integerProperty(defaults, @"artworkChangesMaximum") == 10,
              @"Fresh preferences default to five through ten artwork changes each interval");
        Preferences *preferences = [Preferences preferences];
        preferences.mode = PreferencesModeLastFmUser;
        preferences.rows = 4; preferences.delays = 6;
        [preferences setValue:@5 forKey:@"artworkChangesMinimum"];
        [preferences setValue:@10 forKey:@"artworkChangesMaximum"];
        preferences.spotifyToken = @"fixture-access-token";
        preferences.spotifyRefresh = @"fixture-refresh-token";
        preferences.spotifyUsesPKCE = YES;
        preferences.appleMusicPlaylistID = @"FIXTURE-PLAYLIST";
        preferences.appleMusicPlaylistName = @"Fixture playlist";
        preferences.appleMusicLibraryID = @"FIXTURE-LIBRARY";
        preferences.artworks = @[]; preferences.artworkSourceIdentifier = nil;
        check([preferences save:NULL], @"Initial preferences are written only to isolated test storage");
        AppleMusicArtworkStore *store = [AppleMusicArtworkStore new];
        NSMutableArray<Artwork *> *artworks = [NSMutableArray new];
        for (NSUInteger index = 1; index <= 3; index++) {
            NSString *name = [NSString stringWithFormat:@"fixture-%02lu.png", (unsigned long)index];
            NSData *data = [NSData dataWithContentsOfFile:[fixtureDirectory stringByAppendingPathComponent:name]];
            NSURL *url = [store storeArtworkData:data error:NULL];
            if (!url) continue;
            Artwork *artwork = [Artwork new]; artwork.artworkUrl = url;
            artwork.album = [NSString stringWithFormat:@"Fixture album %lu", (unsigned long)index];
            artwork.artist = @"Fixture artist"; [artworks addObject:artwork];
        }
        check(artworks.count == 3, @"Real private artwork storage accepts the synthetic artwork fixture");
        preferences.mode = PreferencesModeLastFmUser;
        NSString *sourceA = [preferences.selectedSourceIdentifier copy];
        preferences.mode = PreferencesModeSpotifyUser;
        NSString *sourceB = [preferences.selectedSourceIdentifier copy];
        preferences.mode = PreferencesModeAppleMusicPlaylist;
        NSString *playlistSource = [preferences.selectedSourceIdentifier copy];
        NSArray *artworksA = artworks.copy;
        NSArray *artworksB = artworks.count ? @[artworks.lastObject] : @[];
        preferences.mode = PreferencesModeLastFmUser;
        [(id)preferences noteArtworkSuccess:artworksA forSourceIdentifier:sourceA atDate:NSDate.date];
        preferences.mode = PreferencesModeSpotifyUser;
        [(id)preferences noteArtworkSuccess:artworksB forSourceIdentifier:sourceB atDate:NSDate.date];
        preferences.mode = PreferencesModeAppleMusicPlaylist;
        [(id)preferences noteArtworkSuccess:artworksA forSourceIdentifier:playlistSource atDate:NSDate.date];
        preferences.mode = PreferencesModeLastFmUser;
        preferences.artworks = artworksA; preferences.artworkSourceIdentifier = sourceA;
        [preferences save:NULL];
        PreferencesViewController *controller = [PreferencesViewController new];
        [controller loadWindow]; [controller.window makeKeyAndOrderFront:nil]; pump(0.15);
        NSWindow *window = controller.window;
        NSView *preview = [controller valueForKey:@"previewView"];
        [(id)preview prepareData:artworks]; pump(0.1);
        NSView *previewContainer = [controller valueForKey:@"previewContainer"];
        NSButton *lastfm = [controller valueForKey:@"serviceLastfmButton"];
        NSButton *spotify = [controller valueForKey:@"serviceSpotifyButton"];
        NSButton *music = [controller valueForKey:@"serviceAppleMusicButton"];
        NSArray *serviceButtons = @[lastfm, spotify, music];
        NSPopUpButton *source = [controller valueForKey:@"serviceSourcePopup"];
        NSView *lastfmPane = [controller valueForKey:@"lastfmDetailsPane"];
        NSView *spotifyPane = [controller valueForKey:@"spotifyDetailsPane"];
        NSView *musicPane = [controller valueForKey:@"appleMusicDetailsPane"];
        NSArray *panes = @[lastfmPane, spotifyPane, musicPane];
        NSButton *refresh = [controller valueForKey:@"sharedRefreshButton"];
        NSButton *cancel = [controller valueForKey:@"sharedCancelButton"];
        NSTextField *status = [controller valueForKey:@"sharedStatusLabel"];
        NSProgressIndicator *progress = [controller valueForKey:@"sharedProgress"];
        NSButton *save = [controller valueForKey:@"doneButton"];
        [window.contentView layoutSubtreeIfNeeded];
        NSBundle *uiBundle = [NSBundle bundleForClass:PreferencesViewController.class];
        check([uiBundle imageForResource:@"lastfm-symbol"] != nil && [uiBundle imageForResource:@"spotify-symbol"] != nil,
              @"Complete Last.fm and Spotify logo resources are bundled independently of fallback symbols");
        check(lastfm.image && spotify.image && music.image && [lastfm.title isEqual:@"Last.fm"] &&
              [spotify.title isEqual:@"Spotify"] && [music.title isEqual:@"Apple Music"],
              @"Each music service has a logo and a concise native title");
        check(fabs(NSHeight(lastfm.bounds) - NSHeight(spotify.bounds)) < 1 &&
              fabs(NSHeight(lastfm.bounds) - NSHeight(music.bounds)) < 1 &&
              fabs(NSWidth(lastfm.bounds) - NSWidth(spotify.bounds)) < 1 &&
              fabs(NSWidth(lastfm.bounds) - NSWidth(music.bounds)) < 1,
              @"The three service choices have matching native dimensions");
        check(selectedButtonCount(serviceButtons) == 1 && lastfm.state == NSControlStateValueOn,
              @"A fresh Last.fm selection highlights exactly one service");
        check(visiblePaneCount(panes) == 1 && !lastfmPane.isHiddenOrHasHiddenAncestor,
              @"Only the active service form is visible");
        check([popupTags(source) isEqual:[NSSet setWithArray:@[@0,@1]]], @"Last.fm source choices map to profile and tag modes");
        [(id)controller didSelectService:spotify]; pump(0.4);
        check(selectedButtonCount(serviceButtons) == 1 && spotify.state == NSControlStateValueOn &&
              visiblePaneCount(panes) == 1 && !spotifyPane.isHiddenOrHasHiddenAncestor,
              @"Selecting Spotify switches both service emphasis and the single visible form");
        check([popupTags(source) isEqual:[NSSet setWithArray:@[@2,@3,@4]]], @"Spotify uses the same source control for saved albums, releases, and liked songs");
        [(id)controller didSelectService:music]; pump(0.4);
        check(selectedButtonCount(serviceButtons) == 1 && music.state == NSControlStateValueOn &&
              visiblePaneCount(panes) == 1 && !musicPane.isHiddenOrHasHiddenAncestor,
              @"Selecting Apple Music uses the same service and form interaction");
        check([popupTags(source) isEqual:[NSSet setWithArray:@[@6,@7,@8,@9,@10,@11]]], @"Apple Music exposes all six library sources through the shared source control");
        check(refresh == [controller valueForKey:@"sharedRefreshButton"] && cancel == [controller valueForKey:@"sharedCancelButton"] &&
              status == [controller valueForKey:@"sharedStatusLabel"] && progress == [controller valueForKey:@"sharedProgress"],
              @"Service changes retain one shared refresh, cancellation, and status surface");
        [(id)controller cancelSelectedService:cancel]; pump(0.05);
        NSSize originalSize = window.contentView.bounds.size;
        [window setContentSize:NSMakeSize(920, 700)]; [window.contentView layoutSubtreeIfNeeded];
        check(fitsWindow(previewContainer, window) && fitsWindow(lastfm, window) && fitsWindow(spotify, window) && fitsWindow(music, window) &&
              fitsWindow(source, window) && fitsWindow(refresh, window) && fitsWindow(save, window) &&
              fitsWindow([controller valueForKey:@"artworkChangesMinimumField"], window) &&
              fitsWindow([controller valueForKey:@"artworkChangesMaximumField"], window) &&
              fitsWindow([controller valueForKey:@"artworkChangesMinimumStepper"], window) &&
              fitsWindow([controller valueForKey:@"artworkChangesMaximumStepper"], window) &&
              fitsWindow([controller valueForKey:@"artworkTransitionPopup"], window),
              @"Preview, service form, animation range, transition choice, and footer fit at 920 × 700");
        NSSize smallPreview = previewContainer.bounds.size;
        [window setContentSize:NSMakeSize(1240, 860)]; [window.contentView layoutSubtreeIfNeeded];
        check(NSWidth(previewContainer.bounds) > smallPreview.width && NSHeight(previewContainer.bounds) >= smallPreview.height,
              @"The artwork preview grows when the preferences window expands");
        check(NSWidth(previewContainer.bounds) >= NSWidth(window.contentView.bounds) * 0.55 && NSHeight(previewContainer.bounds) >= 200,
              @"The artwork preview remains the primary workspace");
        [window setContentSize:originalSize]; [window.contentView layoutSubtreeIfNeeded];

        NSTextField *minimum = [controller valueForKey:@"artworkChangesMinimumField"];
        NSTextField *maximum = [controller valueForKey:@"artworkChangesMaximumField"];
        NSStepper *minimumStepper = [controller valueForKey:@"artworkChangesMinimumStepper"];
        NSStepper *maximumStepper = [controller valueForKey:@"artworkChangesMaximumStepper"];
        check(minimum.integerValue == 5 && maximum.integerValue == 10 && minimumStepper.integerValue == 5 && maximumStepper.integerValue == 10,
              @"Animation range fields and steppers display the five-to-ten defaults");
        NSUInteger beforeRange = refreshes.count;
        NSString *sourceIdentity = preferences.selectedSourceIdentifier;
        minimum.integerValue = 12; [(id)controller artworkChangesChanged:minimum];
        check(integerProperty(preferences, @"artworkChangesMinimum") == 12 && integerProperty(preferences, @"artworkChangesMaximum") == 12 && maximum.integerValue == 12,
              @"Raising the minimum above the maximum raises the maximum coherently");
        maximum.integerValue = 7; [(id)controller artworkChangesChanged:maximum];
        check(integerProperty(preferences, @"artworkChangesMinimum") == 7 && integerProperty(preferences, @"artworkChangesMaximum") == 7 && minimum.integerValue == 7,
              @"Lowering the maximum below the minimum lowers the minimum coherently");
        minimumStepper.integerValue = 4; [(id)controller artworkChangesChanged:minimumStepper];
        maximumStepper.integerValue = 10; [(id)controller artworkChangesChanged:maximumStepper];
        check(minimum.integerValue == 4 && maximum.integerValue == 10 && integerProperty(preferences, @"artworkChangesMinimum") == 4 &&
              integerProperty(preferences, @"artworkChangesMaximum") == 10,
              @"Native steppers update both displayed fields and the animation preferences");
        minimum.integerValue = -2; [(id)controller artworkChangesChanged:minimum];
        maximum.integerValue = 99; [(id)controller artworkChangesChanged:maximum];
        check(minimum.integerValue == 1 && maximum.integerValue == 50 && minimumStepper.integerValue == 1 && maximumStepper.integerValue == 50,
              @"Animation range input is bounded to one through fifty changes");
        check(refreshes.count == beforeRange && [preferences.selectedSourceIdentifier isEqual:sourceIdentity],
              @"Animation range changes do not rescan the music source or alter artwork provenance");
        check(((NSTimer *)[preview valueForKey:@"timer"]).valid, @"Changing the range keeps the live preview animation scheduler active");
        minimum.integerValue = 6; [(id)controller artworkChangesChanged:minimum];
        maximum.integerValue = 9; [(id)controller artworkChangesChanged:maximum];

        // Source caches are independent: a quick A→B→A trip must display A again
        // without calling either renderer refresh entry point or touching providers.
        [(id)controller didSelectService:lastfm]; pump(0.4);
        NSUInteger beforeCachedSwitches = refreshes.count;
        [(id)controller didSelectService:spotify]; pump(0.4);
        [(id)controller didSelectService:lastfm]; pump(0.4);
        check(refreshes.count == beforeCachedSwitches && preferences.mode == PreferencesModeLastFmUser &&
              [[preview valueForKey:@"totalItems"] isEqualToArray:artworksA],
              @"Fresh per-source caches restore A after A→B→A with zero extra renderer or provider loads");
        check([(id)preferences artworkLastSuccessForSourceIdentifier:sourceA] != nil,
              @"Successful source artwork retains a freshness timestamp");
        NSUInteger beforePlaylistCache = refreshes.count;
        NSUInteger queriesBeforePlaylistCache = playlistQueries;
        [(id)controller didSelectService:music]; pump(0.05);
        [source selectItemWithTag:9]; [(id)controller serviceSourceChanged:source]; pump(0.4);
        check(refreshes.count == beforePlaylistCache && playlistQueries == queriesBeforePlaylistCache &&
              preferences.mode == PreferencesModeAppleMusicPlaylist && [[preview valueForKey:@"totalItems"] isEqualToArray:artworksA],
              @"A fresh playlist artwork cache restores without constructing or querying a Music playlist provider");
        [(id)controller refreshSelectedService:refresh]; pump(0.05);
        HeldRefresh *firstPlaylistRefresh = pendingRefresh();
        check(playlistQueries == queriesBeforePlaylistCache + 1 && firstPlaylistRefresh.forced,
              @"Explicit playlist Refresh queries Music once and forces the artwork refresh");
        deliver(firstPlaylistRefresh, artworksA, nil);
        NSUInteger beforeFreshPlaylistQuery = playlistQueries;
        NSUInteger beforeFreshPlaylistArtwork = refreshes.count;
        [(id)controller refreshSelectedService:refresh]; pump(0.05);
        check(playlistQueries == beforeFreshPlaylistQuery + 1 && refreshes.count == beforeFreshPlaylistArtwork + 1 && pendingRefresh().forced,
              @"Explicit Music Refresh re-reads a fresh playlist catalog exactly once");
        deliver(pendingRefresh(), artworksA, nil);
        [(id)controller didSelectService:lastfm]; pump(0.4);
        preferences.mode = PreferencesModeTag;
        NSString *expiredSource = [preferences.selectedSourceIdentifier copy];
        [(id)preferences noteArtworkSuccess:artworksA forSourceIdentifier:expiredSource atDate:[NSDate dateWithTimeIntervalSinceNow:-901]];
        preferences.mode = PreferencesModeLastFmUser;
        NSUInteger beforeExpired = refreshes.count;
        [source selectItemWithTag:1]; [(id)controller serviceSourceChanged:source];
        pump(0.1);
        check(refreshes.count == beforeExpired, @"A cold or expired source waits for the 300 ms selection debounce");
        pump(0.3);
        HeldRefresh *expiredRefresh = pendingRefresh();
        check(refreshes.count == beforeExpired + 1 && expiredRefresh != nil && !expiredRefresh.forced,
              @"An expired source starts exactly one automatic refresh after the debounce");
        NSUInteger beforeBusyClick = refreshes.count;
        [lastfm performClick:nil]; pump(0.4);
        check(refreshes.count == beforeBusyClick && !expiredRefresh.cancelled && lastfm.state == NSControlStateValueOn &&
              selectedButtonCount(serviceButtons) == 1,
              @"Clicking the already busy service preserves its refresh and single selected highlight");
        NSError *temporaryFailure = [NSError errorWithDomain:@"MusaicFMFixture" code:503
            userInfo:@{NSLocalizedDescriptionKey:@"The fixture provider is temporarily unavailable."}];
        deliver(expiredRefresh, nil, temporaryFailure);
        check([[(id)preferences retryAfterForSourceIdentifier:expiredSource now:NSDate.date] timeIntervalSinceNow] > 0,
              @"A failed automatic refresh records the source retry cooldown");
        NSUInteger beforeCooldownSwitches = refreshes.count;
        [(id)controller didSelectService:spotify]; pump(0.4);
        [(id)controller didSelectService:lastfm]; pump(0.4);
        check(refreshes.count == beforeCooldownSwitches && refresh.enabled,
              @"Automatic source selection respects the cooldown while leaving explicit Refresh available");
        [(id)controller refreshSelectedService:refresh]; pump(0.05);
        HeldRefresh *forcedRetry = pendingRefresh();
        check(refreshes.count == beforeCooldownSwitches + 1 && forcedRetry != nil && forcedRetry.forced,
              @"Explicit Refresh bypasses the failure cooldown through the forced renderer API");
        deliver(forcedRetry, artworksA, nil);
        NSUInteger beforeFreshForce = refreshes.count;
        [(id)controller refreshSelectedService:refresh]; pump(0.05);
        check(refreshes.count == beforeFreshForce + 1 && pendingRefresh().forced,
              @"Explicit Refresh also bypasses a fresh successful cache");
        [(id)controller cancelSelectedService:cancel]; pump(0.05);
        NSUInteger beforeRapidSelection = refreshes.count;
        [(id)controller didSelectService:music]; pump(0.1);
        [source selectItemWithTag:7]; [(id)controller serviceSourceChanged:source]; pump(0.1);
        [source selectItemWithTag:8]; [(id)controller serviceSourceChanged:source]; pump(0.4);
        check(refreshes.count == beforeRapidSelection + 1 && preferences.mode == PreferencesModeAppleMusicFavouriteSongs,
              @"Rapid cold source choices coalesce into one refresh for the final selection");
        [(id)controller cancelSelectedService:cancel]; pump(0.05);

        NSPopUpButton *transition = [controller valueForKey:@"artworkTransitionPopup"];
        check([[NSSet setWithArray:@[@63,@1,@2,@4,@8,@16,@32,@0]] isSubsetOfSet:popupTags(transition)],
              @"Transition choices offer random mix, crossfade, flip, four slide directions, and a custom chooser");
        NSUInteger beforeTransitions = refreshes.count;
        [transition selectItemWithTag:1]; [(id)controller artworkTransitionChanged:transition];
        check(integerProperty(preferences, @"artworkTransitionStyles") == 1,
              @"Selecting Crossfade immediately applies the single-transition filter");
        [transition selectItemWithTag:0]; [(id)controller artworkTransitionChanged:transition]; pump(0.05);
        NSWindow *transitionSheet = [controller valueForKey:@"transitionSheet"];
        NSArray<NSButton *> *styleButtons = [controller valueForKey:@"transitionStyleButtons"];
        NSMutableSet *styleTags = [NSMutableSet new];
        for (NSButton *button in styleButtons) [styleTags addObject:@(button.tag)];
        check(window.attachedSheet == transitionSheet && [styleTags isEqual:[NSSet setWithArray:@[@1,@2,@4,@8,@16,@32]]],
              @"The native transition sheet exposes exactly six independently selectable animations");
        for (NSButton *button in styleButtons) button.state = NSControlStateValueOff;
        [(id)controller transitionMixChanged:nil];
        check(!((NSButton *)[controller valueForKey:@"transitionApplyButton"]).enabled,
              @"The custom transition sheet prevents applying an empty animation set");
        for (NSButton *button in styleButtons) if (button.tag == 1 || button.tag == 4) button.state = NSControlStateValueOn;
        [(id)controller transitionMixChanged:nil];
        [(id)controller cancelArtworkTransitions:nil]; pump(0.05);
        check(integerProperty(preferences, @"artworkTransitionStyles") == 1 && window.attachedSheet == nil,
              @"Cancelling a custom transition edit leaves the active filter unchanged");
        [(id)controller chooseArtworkTransitions:transition]; pump(0.05);
        styleButtons = [controller valueForKey:@"transitionStyleButtons"];
        for (NSButton *button in styleButtons) button.state = button.tag == 1 || button.tag == 16 || button.tag == 32 ? NSControlStateValueOn : NSControlStateValueOff;
        [(id)controller transitionMixChanged:nil];
        check(((NSButton *)[controller valueForKey:@"transitionApplyButton"]).enabled,
              @"A nonempty custom animation mix enables Apply");
        [(id)controller applyArtworkTransitions:nil]; pump(0.05);
        check(integerProperty(preferences, @"artworkTransitionStyles") == 49 && transition.selectedItem.tag == 49 &&
              [transition.selectedItem.title containsString:@"Custom mix"],
              @"Applying a custom mix selects its combined mask and descriptive popup label");
        check(refreshes.count == beforeTransitions,
              @"Live transition filter changes do not rescan or refresh artwork sources");

        [(id)controller refreshSelectedService:refresh]; pump(0.05);
        HeldRefresh *busy = pendingRefresh();
        check(busy != nil && !refresh.enabled && cancel.enabled && !save.enabled && status.stringValue.length,
              @"Shared refresh consistently presents a cancellable busy state");
        NSData *beforeCancel = [NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL];
        [source selectItemWithTag:7]; [(id)controller serviceSourceChanged:source]; pump(0.4);
        check(busy.cancelled && preferences.mode == PreferencesModeAppleMusicFavouriteAlbums && source.selectedItem.tag == 7,
              @"A source chosen during refresh survives synchronous cancellation feedback");
        [(id)controller cancelSelectedService:cancel]; pump(0.05);
        check(refresh.enabled && !cancel.enabled && save.enabled && ((NSTimer *)[preview valueForKey:@"timer"]).valid,
              @"Cancelling a refresh restores controls and leaves the preview animation running");
        if (busy.completion) busy.completion(artworks, nil);
        pump(0.05);
        check([[NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL] isEqual:beforeCancel],
              @"Late completion after cancellation cannot publish a new screensaver snapshot");
        preferences.artworkSourceIdentifier = nil;
        [(id)controller dismissViewController:save]; pump(0.05);
        HeldRefresh *saving = pendingRefresh();
        check(saving != nil && window.isVisible && !save.enabled, @"Save waits for current-source artwork when its cache is not yet validated");
        deliver(saving, artworks, nil);
        Preferences *host = [Preferences new];
        BOOL imported = [(id)host applySnapshot:[NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL]];
        check(imported && integerProperty(host, @"artworkChangesMinimum") == 6 && integerProperty(host, @"artworkChangesMaximum") == 9,
              @"Saving exports the selected animation range to the system-host snapshot");
        check(integerProperty(host, @"artworkTransitionStyles") == 49,
              @"Saving exports the active custom transition filter to the system-host snapshot");
        check(!window.isVisible, @"A successful source-and-animation save closes the native preferences window");
        check(unexpectedNetworkRequests == 0, @"All native UI interactions remain isolated from live provider network requests");
        method_setImplementation(sessionConfiguration, originalSessionConfiguration);
        method_setImplementation(refreshMethod, originalRefresh);
        method_setImplementation(forcedRefreshMethod, originalForcedRefresh);
        method_setImplementation(cancelMethod, originalCancelRefresh);
        if (playlistMethod) method_setImplementation(playlistMethod, originalPlaylists);
        if (musicFetchMethod) method_setImplementation(musicFetchMethod, originalMusicFetch);
        if (musicCancelMethod) method_setImplementation(musicCancelMethod, originalMusicCancel);
        printf("\nMusic preferences UI assertions: %lu; failures: %lu\n", (unsigned long)assertions, (unsigned long)failures);
        puts("Uses the real native controller and snapshot storage with synthetic artwork and held refreshes. No live Music events, provider requests, personal settings, or Keychain are used.");
        return failures ? 1 : 0;
    }
}
