#import <AppKit/AppKit.h>
#import <objc/runtime.h>
#import "../MusaicFM/PreferencesViewController.h"
#import "../MusaicFM/Preferences.h"
#import "../MusaicFM/Artwork.h"
#import "../MusaicFM/AppleMusicLibrary.h"
#import "../MusaicFM/AppleMusicArtworkStore.h"

@interface NSObject (AppleMusicNativeTestAPI)
- (BOOL)applySnapshot:(NSData *)data;
- (void)appleMusicSourceChanged:(id)sender;
- (void)appleMusicPlaylistChanged:(id)sender;
- (void)appleMusicLimitChanged:(id)sender;
- (void)refreshAppleMusic:(id)sender;
- (void)cancelAppleMusic:(id)sender;
- (void)dismissViewController:(id)sender;
- (void)loadAppleMusicPlaylistsThenScan:(BOOL)scan;
@end

@interface HeldMusicOperation : NSObject
@property (nonatomic, strong) id provider;
@property (nonatomic, copy) NSString *kind;
@property (nonatomic, copy) void (^progress)(NSUInteger, NSUInteger);
@property (nonatomic, copy) void (^completion)(NSArray *, NSError *);
@property (nonatomic) BOOL finished;
@property (nonatomic) BOOL cancelled;
@end
@implementation HeldMusicOperation
@end

static NSMutableArray<HeldMusicOperation *> *operations;
static NSUInteger assertions;
static NSUInteger failures;
static NSString *const FixtureLibraryID = @"FIXTURE-MUSIC-LIBRARY";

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

static void holdPlaylists(id provider, SEL selector, void (^completion)(NSArray *, NSError *)) {
    HeldMusicOperation *operation = [HeldMusicOperation new];
    operation.provider = provider; operation.kind = @"playlists"; operation.completion = completion;
    [operations addObject:operation];
}

static void holdArtwork(id provider, SEL selector, void (^progress)(NSUInteger, NSUInteger), void (^completion)(NSArray *, NSError *)) {
    HeldMusicOperation *operation = [HeldMusicOperation new];
    operation.provider = provider; operation.kind = @"artwork";
    operation.progress = progress; operation.completion = completion;
    [operations addObject:operation];
}

static void cancelLibrary(id provider, SEL selector) {
    for (HeldMusicOperation *operation in operations.copy) {
        if (operation.provider != provider || operation.finished) continue;
        operation.finished = YES; operation.cancelled = YES;
        if (operation.completion) operation.completion(nil, [NSError errorWithDomain:AppleMusicLibraryErrorDomain
            code:AppleMusicLibraryErrorCancelled userInfo:@{NSLocalizedDescriptionKey:@"The Apple Music fixture scan was cancelled."}]);
    }
}

static NSString *fixtureLibraryIdentifier(id provider, SEL selector) { return FixtureLibraryID; }

static HeldMusicOperation *pending(NSString *kind) {
    for (HeldMusicOperation *operation in operations.reverseObjectEnumerator)
        if (!operation.finished && [operation.kind isEqual:kind]) return operation;
    return nil;
}

static void deliver(HeldMusicOperation *operation, NSArray *items, NSError *error) {
    if (!operation) return;
    operation.finished = YES;
    if (operation.completion) operation.completion(items, error);
    pump(0.05);
}

static NSArray *playlistFixture(void) {
    return @[@{@"id":@"FIXTURE-PLAYLIST-A", @"name":@"Focus Fixture"},
             @{@"id":@"FIXTURE-PLAYLIST-B", @"name":@"Weekend Fixture"}];
}

static void finishPlaylistRequests(void) {
    for (NSUInteger attempt = 0; attempt < 8 && pending(@"playlists"); attempt++)
        deliver(pending(@"playlists"), playlistFixture(), nil);
}

static NSUInteger countOperations(NSString *kind) {
    NSUInteger count = 0;
    for (HeldMusicOperation *operation in operations) if ([operation.kind isEqual:kind]) count++;
    return count;
}

static BOOL fitsWindow(NSView *view, NSWindow *window) {
    if (!view || !view.superview || NSWidth(view.bounds) <= 0 || NSHeight(view.bounds) <= 0) return NO;
    NSRect converted = [view convertRect:view.bounds toView:window.contentView];
    return NSContainsRect(NSInsetRect(window.contentView.bounds, -1, -1), converted);
}

static void dismissSheet(NSWindow *window) {
    if (window.attachedSheet) {
        NSWindow *sheet = window.attachedSheet;
        [window endSheet:sheet]; [sheet orderOut:nil]; pump(0.05);
    }
}

static NSMenuItem *playlistItem(NSPopUpButton *popup, NSString *identifier) {
    for (NSMenuItem *item in popup.itemArray)
        if ([item.representedObject isEqual:identifier]) return item;
    return nil;
}

static PreferencesViewController *openController(void) {
    PreferencesViewController *controller = [PreferencesViewController new];
    [controller loadWindow];
    controller.window.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable;
    [controller.window makeKeyAndOrderFront:nil]; pump(0.2);
    return controller;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 4) {
            fprintf(stderr, "usage: apple-music-ui-tests isolated-settings-directory fixture-image-directory evidence-directory\n");
            return 2;
        }
        NSString *settingsRoot = [NSString stringWithUTF8String:argv[1]];
        NSString *fixtures = [NSString stringWithUTF8String:argv[2]];
        NSString *evidence = [NSString stringWithUTF8String:argv[3]];
        setenv("MUSAICFM_SETTINGS_ROOT", settingsRoot.fileSystemRepresentation, 1);
        unsetenv("MUSAICFM_FIXTURE_IMAGES");
        [[NSFileManager defaultManager] createDirectoryAtPath:evidence withIntermediateDirectories:YES attributes:nil error:NULL];
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        operations = [NSMutableArray new];
        Class providerClass = NSClassFromString(@"AppleMusicLibrary");
        Method playlists = class_getInstanceMethod(providerClass, @selector(loadPlaylistsWithCompletion:));
        Method artwork = class_getInstanceMethod(providerClass, @selector(fetchArtworkWithProgress:completion:));
        Method cancel = class_getInstanceMethod(providerClass, @selector(cancel));
        Method identifier = class_getInstanceMethod(providerClass, @selector(libraryIdentifier));
        check(providerClass && playlists && artwork && cancel && identifier,
              @"Apple Music provider exposes interceptable helper APIs before any controller or Music request is created");
        if (!providerClass || !playlists || !artwork || !cancel || !identifier) return 1;
        IMP originalPlaylists = method_setImplementation(playlists, (IMP)holdPlaylists);
        IMP originalArtwork = method_setImplementation(artwork, (IMP)holdArtwork);
        IMP originalCancel = method_setImplementation(cancel, (IMP)cancelLibrary);
        IMP originalIdentifier = method_setImplementation(identifier, (IMP)fixtureLibraryIdentifier);

        Preferences *preferences = [Preferences preferences];
        preferences.appleMusicPlaylistID = @"FIXTURE-PLAYLIST-A";
        preferences.appleMusicPlaylistName = @"Focus Fixture";
        preferences.appleMusicLibraryID = FixtureLibraryID;
        preferences.appleMusicLimit = 100;
        preferences.artworks = @[];
        preferences.artworkSourceIdentifier = nil;
        NSMutableSet *sourceIdentifiers = [NSMutableSet new];
        BOOL modeValidation = YES, archiveRoundTrips = YES, snapshots = YES;
        for (NSUInteger mode = 6; mode <= 11; mode++) {
            preferences.mode = (PreferencesMode)mode; [preferences validate];
            modeValidation &= preferences.mode == mode;
            [sourceIdentifiers addObject:preferences.selectedSourceIdentifier];
            NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:preferences requiringSecureCoding:YES error:NULL];
            NSSet *classes = [NSSet setWithObjects:Preferences.class, Artwork.class, NSArray.class, NSString.class, NSURL.class, NSNumber.class, nil];
            Preferences *decoded = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:archive error:NULL];
            archiveRoundTrips &= decoded.mode == mode && [decoded.appleMusicPlaylistID isEqual:@"FIXTURE-PLAYLIST-A"] &&
                [decoded.appleMusicLibraryID isEqual:FixtureLibraryID] && decoded.appleMusicLimit == 100;
            NSError *error;
            BOOL saved = [preferences save:&error];
            NSData *snapshot = [NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL];
            Preferences *host = [Preferences new];
            snapshots &= saved && [(id)host applySnapshot:snapshot] && host.mode == mode && host.usesSharedSnapshot &&
                [host.appleMusicPlaylistID isEqual:@"FIXTURE-PLAYLIST-A"] && host.appleMusicLimit == 100;
        }
        check(modeValidation, @"All six Apple Music modes preserve their numeric identities through validation");
        check(archiveRoundTrips, @"All six Apple Music modes and selection fields survive secure archive round trips");
        check(snapshots, @"All six Apple Music modes survive the nonsecret helper-to-host snapshot round trip");
        check(sourceIdentifiers.count == 6, @"Apple Music modes have distinct cache provenance identifiers");
        preferences.mode = PreferencesModeSpotifyArtists; [preferences validate];
        check(preferences.mode == PreferencesModeLastFmUser, @"Reserved legacy mode 5 falls back safely instead of becoming Apple Music");
        preferences.mode = PreferencesModeAppleMusicPlaylist;
        NSString *firstPlaylistSource = preferences.selectedSourceIdentifier;
        preferences.appleMusicPlaylistID = @"FIXTURE-PLAYLIST-B";
        check(![firstPlaylistSource isEqual:preferences.selectedSourceIdentifier], @"Changing a playlist changes cached-artwork provenance");
        preferences.appleMusicPlaylistID = @"FIXTURE-PLAYLIST-A";
        preferences.appleMusicLimit = 0; [preferences validate]; BOOL lowerBound = preferences.appleMusicLimit == 1;
        preferences.appleMusicLimit = 9000; [preferences validate];
        check(lowerBound && preferences.appleMusicLimit == 5000, @"Apple Music artwork limits are bounded to 1–5000");
        preferences.appleMusicLimit = 100; preferences.mode = PreferencesModeAppleMusicRecentlyPlayed;
        check([preferences save:NULL], @"Stored recent-played Apple Music selection is saved in isolated settings before native UI loading");

        AppleMusicArtworkStore *store = [AppleMusicArtworkStore new];
        NSMutableArray<Artwork *> *cachedArtworks = [NSMutableArray new];
        for (NSUInteger index = 1; index <= 3; index++) {
            NSString *name = [NSString stringWithFormat:@"fixture-%02lu.png", (unsigned long)index];
            NSData *data = [NSData dataWithContentsOfFile:[fixtures stringByAppendingPathComponent:name]];
            NSURL *url = [store storeArtworkData:data error:NULL];
            if (!url) continue;
            Artwork *item = [Artwork new]; item.album = [NSString stringWithFormat:@"Local Fixture Album %lu", (unsigned long)index];
            item.artist = @"Local Fixture Artist"; item.artworkUrl = url; [cachedArtworks addObject:item];
        }
        check(cachedArtworks.count == 3, @"Synthetic fixture images enter the real private content-addressed artwork cache");
        PreferencesViewController *controller = openController();
        NSWindow *window = controller.window;
        NSButton *musicRadio = [controller valueForKey:@"appleMusicRadio"];
        NSPopUpButton *sourcePopup = [controller valueForKey:@"appleMusicSourcePopup"];
        NSPopUpButton *playlistPopup = [controller valueForKey:@"appleMusicPlaylistPopup"];
        NSPopUpButton *limitPopup = [controller valueForKey:@"appleMusicLimitPopup"];
        NSButton *refreshButton = [controller valueForKey:@"appleMusicRefreshButton"];
        NSButton *cancelButton = [controller valueForKey:@"appleMusicCancelButton"];
        NSProgressIndicator *progress = [controller valueForKey:@"appleMusicProgress"];
        NSTextField *status = [controller valueForKey:@"appleMusicStatusLabel"];
        NSButton *saveButton = [controller valueForKey:@"doneButton"];
        check(window && musicRadio && sourcePopup && playlistPopup && limitPopup && progress && status,
              @"Native preferences load a stored Apple Music mode without legacy radio-array indexing");
        check(musicRadio.state == NSControlStateValueOn && sourcePopup.selectedItem.tag == 11,
              @"Stored recent-played selection maps to the Apple Music radio and source popup");
        NSMutableSet *popupModes = [NSMutableSet new];
        for (NSMenuItem *item in sourcePopup.itemArray) if (!item.isSeparatorItem) [popupModes addObject:@(item.tag)];
        check([popupModes isEqual:[NSSet setWithArray:@[@6,@7,@8,@9,@10,@11]]],
              @"Apple Music source popup maps exactly to modes 6–11 with no reserved mode 5");
        [window.contentView layoutSubtreeIfNeeded];
        check(fitsWindow(musicRadio, window) && fitsWindow(sourcePopup, window) && fitsWindow(playlistPopup, window) &&
              fitsWindow(limitPopup, window) && fitsWindow(refreshButton, window) && fitsWindow(status, window),
              @"Apple Music controls fit inside the expanded native preferences window");
        NSSize originalContentSize = window.contentView.bounds.size;
        [window setContentSize:NSMakeSize(920, 700)];
        [window.contentView layoutSubtreeIfNeeded];
        check(fitsWindow(sourcePopup, window) && fitsWindow(playlistPopup, window) && fitsWindow(limitPopup, window) &&
              fitsWindow(refreshButton, window) && fitsWindow(status, window) && fitsWindow(saveButton, window),
              @"Apple Music controls and Save remain inside the minimum supported window size");
        [window setContentSize:originalContentSize]; [window.contentView layoutSubtreeIfNeeded];
        HeldMusicOperation *initialScan = pending(@"artwork");
        check(initialScan != nil, @"Opening a stored Apple Music source starts an intercepted helper-only artwork scan");
        NSData *beforeCancellation = [NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL];
        if (initialScan.progress) initialScan.progress(2, 4);
        pump(0.05);
        check(!progress.hidden && progress.doubleValue > 0 && status.stringValue.length > 0,
              @"Scan progress updates the native progress indicator and status text");
        check(!saveButton.enabled && cancelButton.enabled && sourcePopup.enabled,
              @"An active scan disables Save, enables Cancel, and keeps source changes available");
        [(id)controller cancelAppleMusic:cancelButton]; pump(0.05);
        check(initialScan.cancelled && ![[controller valueForKey:@"appleMusicScanning"] boolValue],
              @"Cancel stops an active artwork scan and clears the native scanning state");
        if (initialScan.completion) initialScan.completion(cachedArtworks, nil);
        pump(0.05);
        check([[NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL] isEqual:beforeCancellation],
              @"Late completion from a cancelled Music scan cannot publish a snapshot");
        [(id)controller refreshAppleMusic:refreshButton]; finishPlaylistRequests();
        HeldMusicOperation *refreshScan = pending(@"artwork");
        check(refreshScan != nil, @"Refresh Library starts a new intercepted scan after cancellation");
        deliver(refreshScan, cachedArtworks, nil); finishPlaylistRequests();
        check(preferences.artworks.count == 3 && [preferences.artworkSourceIdentifier isEqual:preferences.selectedSourceIdentifier],
              @"Successful Music scan publishes private artwork with matching source provenance");
        check(![[controller valueForKey:@"appleMusicScanning"] boolValue] && saveButton.enabled,
              @"Successful scan clears busy state and restores Save Settings");
        NSUInteger scansBeforeLists = countOperations(@"artwork");
        finishPlaylistRequests();
        check(countOperations(@"artwork") == scansBeforeLists, @"Completing playlist discovery does not trigger a redundant artwork scan");
        [controller setValue:[NSDate dateWithTimeIntervalSinceNow:-901] forKey:@"appleMusicPlaylistsLoadedAt"];
        [(id)controller loadAppleMusicPlaylistsThenScan:NO];
        BOOL backgroundCatalogWasLoading = pending(@"playlists") && [[controller valueForKey:@"appleMusicConnecting"] boolValue] &&
            [status.stringValue containsString:@"Reading playlists"];
        finishPlaylistRequests();
        check(backgroundCatalogWasLoading && ![[controller valueForKey:@"appleMusicConnecting"] boolValue] &&
              [status.stringValue containsString:@"Saved artwork"] && ![status.stringValue containsString:@"Reading playlists"] &&
              saveButton.enabled && !cancelButton.enabled && countOperations(@"artwork") == scansBeforeLists,
              @"Successful background playlist discovery restores the current source artwork status without another scan");
        // Cancellation publishes a synchronous terminal notification that redraws
        // popups from saved preferences. The requested value must survive that redraw.
        [(id)controller refreshAppleMusic:refreshButton]; finishPlaylistRequests();
        HeldMusicOperation *sourceBeingCancelled = pending(@"artwork");
        NSUInteger scansBeforeActiveSource = countOperations(@"artwork");
        [sourcePopup selectItemWithTag:6]; [(id)controller appleMusicSourceChanged:sourcePopup]; pump(0.4);
        check(sourceBeingCancelled != nil && sourceBeingCancelled.cancelled && preferences.mode == PreferencesModeAppleMusicLibrary &&
              sourcePopup.selectedItem.tag == 6 && countOperations(@"artwork") == scansBeforeActiveSource + 1,
              @"Source selection during an active artwork scan survives its synchronous cancellation redraw");
        HeldMusicOperation *limitBeingCancelled = pending(@"artwork");
        NSUInteger scansBeforeActiveLimit = countOperations(@"artwork");
        [limitPopup selectItemWithTag:500]; [(id)controller appleMusicLimitChanged:limitPopup]; pump(0.4);
        check(limitBeingCancelled != nil && limitBeingCancelled.cancelled && preferences.appleMusicLimit == 500 &&
              limitPopup.selectedItem.tag == 500 && countOperations(@"artwork") == scansBeforeActiveLimit + 1,
              @"Album-limit selection during an active artwork scan survives its synchronous cancellation redraw");
        deliver(pending(@"artwork"), cachedArtworks, nil); finishPlaylistRequests();
        [sourcePopup selectItemWithTag:11]; [(id)controller appleMusicSourceChanged:sourcePopup]; pump(0.4);
        deliver(pending(@"artwork"), cachedArtworks, nil); finishPlaylistRequests();
        NSUInteger scansBeforeLimit = countOperations(@"artwork");
        [limitPopup selectItemWithTag:250]; [(id)controller appleMusicLimitChanged:limitPopup]; pump(0.4);
        check(preferences.appleMusicLimit == 250 && countOperations(@"artwork") == scansBeforeLimit + 1,
              @"Changing the album limit updates settings and starts one replacement scan");
        deliver(pending(@"artwork"), cachedArtworks, nil); finishPlaylistRequests();
        [sourcePopup selectItemWithTag:9]; [(id)controller appleMusicSourceChanged:sourcePopup]; pump(0.4); finishPlaylistRequests();
        check(preferences.mode == PreferencesModeAppleMusicPlaylist && playlistPopup.enabled,
              @"Playlist source enables the playlist selector and selects mode 9");
        NSMenuItem *secondPlaylist = playlistItem(playlistPopup, @"FIXTURE-PLAYLIST-B");
        check(secondPlaylist != nil, @"Playlist discovery retains persistent identifiers alongside display names");
        if (secondPlaylist) [playlistPopup selectItem:secondPlaylist];
        NSData *beforePlaylistChange = [NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL];
        [(id)controller appleMusicPlaylistChanged:playlistPopup]; pump(0.4);
        check([preferences.appleMusicPlaylistID isEqual:@"FIXTURE-PLAYLIST-B"] &&
              [preferences.appleMusicPlaylistName isEqual:@"Weekend Fixture"],
              @"Changing a playlist updates its persistent ID and remembered display name");
        HeldMusicOperation *deniedScan = pending(@"artwork");
        NSError *denied = [NSError errorWithDomain:AppleMusicLibraryErrorDomain code:AppleMusicLibraryErrorPermissionDenied
            userInfo:@{NSLocalizedDescriptionKey:@"Allow MusaicFM to access Music in Privacy & Security → Automation."}];
        deliver(deniedScan, nil, denied);
        check(![[controller valueForKey:@"appleMusicScanning"] boolValue] && window.isVisible,
              @"Music permission failure restores editable native UI without closing the window");
        check([status.stringValue containsString:@"Automation"],
              @"A denied Music scan retains actionable Automation permission guidance");
        check([[NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL] isEqual:beforePlaylistChange] && preferences.artworks.count == 3,
              @"Failed changed-playlist scan preserves the last successful artwork snapshot");
        dismissSheet(window);
        // Expire only the playlist catalog to exercise cancellation of a genuinely
        // necessary query; ordinary Refresh reuses a fresh catalog for 15 minutes.
        [controller setValue:[NSDate dateWithTimeIntervalSinceNow:-901] forKey:@"appleMusicPlaylistsLoadedAt"];
        [(id)controller refreshAppleMusic:refreshButton];
        HeldMusicOperation *obsoletePlaylists = pending(@"playlists");
        NSUInteger scansBeforeSwitch = countOperations(@"artwork");
        [sourcePopup selectItemWithTag:10]; [(id)controller appleMusicSourceChanged:sourcePopup]; pump(0.4);
        if (obsoletePlaylists.completion) obsoletePlaylists.completion(playlistFixture(), nil);
        pump(0.05);
        check(obsoletePlaylists != nil && obsoletePlaylists.cancelled && preferences.mode == PreferencesModeAppleMusicRecentlyAdded &&
              countOperations(@"artwork") == scansBeforeSwitch + 1,
              @"Changing source cancels pending playlist discovery and rejects its late completion without an extra scan");
        deliver(pending(@"artwork"), cachedArtworks, nil); finishPlaylistRequests();
        [sourcePopup selectItemWithTag:9]; [(id)controller appleMusicSourceChanged:sourcePopup]; pump(0.4); finishPlaylistRequests();
        // The denied playlist now has a 60-second automatic retry cooldown.
        // An explicit human Refresh deliberately retries before saving it.
        [(id)controller refreshAppleMusic:refreshButton]; finishPlaylistRequests();
        deliver(pending(@"artwork"), cachedArtworks, nil); finishPlaylistRequests();
        NSUInteger scansBeforeSave = countOperations(@"artwork");
        [(id)controller dismissViewController:saveButton]; pump(0.05);
        NSDictionary *saved = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL]
            options:0 format:NULL error:NULL];
        check(!window.isVisible && countOperations(@"artwork") == scansBeforeSave,
              @"Saving a known current Apple Music cache closes without starting another Music scan");
        check([saved[@"mode"] integerValue] == 9 && [saved[@"appleMusicPlaylistID"] isEqual:@"FIXTURE-PLAYLIST-B"] &&
              [saved[@"appleMusicLibraryID"] isEqual:FixtureLibraryID] && [saved[@"appleMusicLimit"] integerValue] == 250 && [saved[@"artworks"] count] == 3,
              @"Saved host snapshot contains the selected playlist/library and private artwork metadata");
        PreferencesViewController *closing = openController();
        HeldMusicOperation *closingScan = pending(@"artwork");
        NSData *beforeClose = [NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL];
        [closing.window close]; pump(0.05);
        if (closingScan.completion) closingScan.completion(cachedArtworks, nil);
        pump(0.05);
        check((!closingScan || closingScan.cancelled) && !closing.window.isVisible &&
              [[NSData dataWithContentsOfURL:Preferences.sharedSnapshotURL] isEqual:beforeClose],
              @"Closing preferences cancels Music work and rejects late snapshot writes");

        method_setImplementation(identifier, originalIdentifier);
        method_setImplementation(cancel, originalCancel);
        method_setImplementation(artwork, originalArtwork);
        method_setImplementation(playlists, originalPlaylists);
        printf("\nApple Music native UI assertions: %lu; failures: %lu\n", (unsigned long)assertions, (unsigned long)failures);
        puts("Uses the real native controller, preferences archive/snapshot, and private artwork store with synthetic images. Every Music provider operation is intercepted; no Music Apple Events, live library, personal settings, or Keychain are used.");
        return failures ? 1 : 0;
    }
}
