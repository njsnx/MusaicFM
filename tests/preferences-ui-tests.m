#import <AppKit/AppKit.h>
#import <ScreenSaver/ScreenSaver.h>
#import <objc/runtime.h>
#import <AuthenticationServices/AuthenticationServices.h>
#import "../MusaicFM/Constants.h"
#import "../MusaicFM/PreferencesViewController.h"
#import "../MusaicFM/Preferences.h"
#import "../MusaicFM/Artwork.h"

@interface NSObject (MusaicFMPreferencesTestAPI)
- (void)didChangeRowSlider:(id)sender;
- (void)didChangeDelaySlider:(id)sender;
- (void)didSelectRadio:(id)sender;
- (void)controlTextDidChange:(NSNotification *)notification;
- (void)dismissViewController:(id)sender;
- (void)loginSpotify:(id)sender;
- (void)changeLastfmAPIKey:(id)sender;
@end

typedef void (^RefreshCompletion)(NSArray *, NSError *);
static ASWebAuthenticationSessionCompletionHandler heldAuthenticationCallback;
static NSUInteger interceptedAuthenticationStarts;
static NSUInteger tokenExchanges;
static dispatch_block_t heldTokenSuccess;
static NSString *heldTokenVerifier;
static NSError *heldAuthenticationError;

// Real session construction, but its start method is intercepted so no browser
// or external authentication session is opened by this fixture.
@interface ASWebAuthenticationSession (MusaicFMTestSession)
- (instancetype)musaic_test_initWithURL:(NSURL *)url callbackURLScheme:(NSString *)scheme
    completionHandler:(ASWebAuthenticationSessionCompletionHandler)completion __attribute__((objc_method_family(init)));
- (BOOL)musaic_test_start;
@end
@implementation ASWebAuthenticationSession (MusaicFMTestSession)
- (instancetype)musaic_test_initWithURL:(NSURL *)url callbackURLScheme:(NSString *)scheme
    completionHandler:(ASWebAuthenticationSessionCompletionHandler)completion {
    heldAuthenticationCallback = [completion copy];
    return [self musaic_test_initWithURL:url callbackURLScheme:scheme completionHandler:completion];
}
- (BOOL)musaic_test_start { interceptedAuthenticationStarts++; return YES; }
@end

static void holdTokenExchange(id object, SEL selector, NSString *code, NSString *verifier,
                              dispatch_block_t completion, void (^failure)(NSError *)) {
    tokenExchanges++;
    heldTokenSuccess = [completion copy];
    heldTokenVerifier = [verifier copy];
}

static void holdAuthenticationError(id object, SEL selector, NSError *error) {
    heldAuthenticationError = error;
}

static RefreshCompletion heldRefresh;
static NSUInteger refreshCalls;
static NSUInteger assertions;
static NSUInteger failures;
static IMP originalCancel;
static __weak id observedManager;
static NSUInteger managerCancellations;

@interface TestAuthenticationSession : NSObject
@property (nonatomic) BOOL cancelled;
- (void)cancel;
@end
@implementation TestAuthenticationSession
- (void)cancel { self.cancelled = YES; }
@end

static void holdRefresh(id object, SEL selector, RefreshCompletion completion) {
    refreshCalls++;
    heldRefresh = [completion copy];
}

static void countCancellation(id object, SEL selector) {
    if (object == observedManager) managerCancellations++;
    ((void (*)(id, SEL))originalCancel)(object, selector);
}

static void check(BOOL condition, NSString *message) {
    assertions++;
    printf("%s %s\n", condition ? "PASS" : "FAIL", message.UTF8String);
    if (!condition) failures++;
}

static void pump(NSTimeInterval duration) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:duration];
    while (end.timeIntervalSinceNow > 0) {
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
                             beforeDate:[NSDate dateWithTimeIntervalSinceNow:MIN(0.02, end.timeIntervalSinceNow)]];
    }
}

static BOOL capture(NSView *view, NSString *path) {
    [view layoutSubtreeIfNeeded]; [view displayIfNeeded];
    NSBitmapImageRep *bitmap = [view bitmapImageRepForCachingDisplayInRect:view.bounds];
    [view cacheDisplayInRect:view.bounds toBitmapImageRep:bitmap];
    NSData *png = [bitmap representationUsingType:NSBitmapImageFileTypePNG properties:@{}];
    return [png writeToFile:path atomically:YES];
}

static BOOL containsText(NSView *view, NSString *text) {
    if ([view isKindOfClass:NSTextField.class] && [[(NSTextField *)view stringValue] containsString:text]) return YES;
    for (NSView *child in view.subviews) if (containsText(child, text)) return YES;
    return NO;
}

static NSSecureTextField *secureFieldInView(NSView *view) {
    if ([view isKindOfClass:NSSecureTextField.class]) return (NSSecureTextField *)view;
    for (NSView *child in view.subviews) {
        NSSecureTextField *field = secureFieldInView(child);
        if (field) return field;
    }
    return nil;
}

static NSButton *buttonInView(NSView *view, NSString *title) {
    if ([view isKindOfClass:NSButton.class] && [[(NSButton *)view title] isEqualToString:title]) return (NSButton *)view;
    for (NSView *child in view.subviews) {
        NSButton *button = buttonInView(child, title);
        if (button) return button;
    }
    return nil;
}

static BOOL containsPlaintextOutsideSecureField(NSView *view, NSString *text) {
    if ([view isKindOfClass:NSSecureTextField.class]) return NO;
    if ([view isKindOfClass:NSTextField.class] && [[(NSTextField *)view stringValue] containsString:text]) return YES;
    for (NSView *child in view.subviews) if (containsPlaintextOutsideSecureField(child, text)) return YES;
    return NO;
}

static BOOL containsCredentialKeys(id object) {
    if ([object isKindOfClass:NSDictionary.class]) {
        for (id key in object) {
            NSString *name = [[key description] lowercaseString];
            if ([name containsString:@"token"] || [name containsString:@"secret"] ||
                [name containsString:@"verifier"] || [name containsString:@"apikey"] || [name isEqual:@"spotifycode"]) return YES;
            if (containsCredentialKeys(object[key])) return YES;
        }
    } else if ([object isKindOfClass:NSArray.class]) {
        for (id value in object) if (containsCredentialKeys(value)) return YES;
    }
    return NO;
}

static PreferencesViewController *openController(void) {
    PreferencesViewController *controller = [PreferencesViewController new];
    [controller loadWindow];
    controller.window.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable;
    controller.window.title = @"MusaicFM Preferences — local fixture verification";
    [controller.window makeKeyAndOrderFront:nil];
    pump(0.4);
    return controller;
}

static void checkRejectedCallback(NSInteger expectedCode, NSString *label,
                                 void (^configure)(NSURLComponents *, NSString *)) {
    Preferences *preferences = [Preferences preferences];
    PreferencesViewController *controller = openController();
    // Opening the preview starts its renderer, which reloads the fixture store.
    // Set the signed-out precondition afterwards so this action starts sign-in
    // rather than taking the existing-account sign-out branch.
    preferences.spotifyToken = nil; preferences.spotifyRefresh = nil;
    heldAuthenticationError = nil;
    heldAuthenticationCallback = nil;
    NSUInteger exchangesBefore = tokenExchanges;
    NSUInteger startsBefore = interceptedAuthenticationStarts;
    NSURL *credentialURL = [Preferences.sharedSnapshotURL.URLByDeletingLastPathComponent
        URLByAppendingPathComponent:@"test-credentials.plist"];
    NSData *credentialsBefore = [NSData dataWithContentsOfURL:credentialURL];
    [(id)controller loginSpotify:[controller valueForKey:@"spotifySignIn"]];
    NSString *state = [controller valueForKey:@"authenticationState"];
    BOOL started = interceptedAuthenticationStarts == startsBefore + 1 && state.length > 0 && heldAuthenticationCallback != nil;
    check(started, [label stringByAppendingString:@" starts a fresh isolated sign-in attempt"]);
    if (!started) { [controller.window close]; return; }
    NSURLComponents *callback = [NSURLComponents componentsWithString:spotifyRedirectUrl];
    callback.queryItems = @[[NSURLQueryItem queryItemWithName:@"state" value:state],
                            [NSURLQueryItem queryItemWithName:@"code" value:@"fixture-auth-code"]];
    configure(callback, state);
    heldAuthenticationCallback(callback.URL, nil);
    pump(0.05);
    check([heldAuthenticationError.domain isEqual:@"com.obrhoff.MusaicFM.Auth"] && heldAuthenticationError.code == expectedCode,
          [label stringByAppendingString:@" reports its specific authentication error"]);
    NSData *credentialsAfter = [NSData dataWithContentsOfURL:credentialURL];
    BOOL storageUnchanged = (!credentialsBefore && !credentialsAfter) || [credentialsAfter isEqual:credentialsBefore];
    check(tokenExchanges == exchangesBefore && !preferences.spotifyToken.length && !preferences.spotifyRefresh.length && storageUnchanged,
          [label stringByAppendingString:@" never exchanges or stores credentials"]);
    check(![[controller valueForKey:@"authenticationInProgress"] boolValue] &&
          [controller valueForKey:@"authenticationState"] == nil && [controller valueForKey:@"codeVerifier"] == nil &&
          [[controller valueForKey:@"spotifySignIn"] isEnabled],
          [label stringByAppendingString:@" clears the attempt and enables retry"]);
    NSString *description = heldAuthenticationError.localizedDescription;
    check(description.length > 0 && ![description containsString:@"fixture-auth-code"] &&
          !(state.length && [description containsString:state]) && ![description containsString:@"fixture-untrusted-provider-text"],
          [label stringByAppendingString:@" does not expose callback credentials or untrusted provider text"]);
    [controller.window close];
}

static void deliverRefresh(NSArray *items, NSError *error) {
    RefreshCompletion completion = heldRefresh;
    heldRefresh = nil;
    if (completion) completion(items, error);
    pump(0.15);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 4) {
            fprintf(stderr, "usage: preferences-ui-tests fixture-directory isolated-settings-directory evidence-directory\n");
            return 2;
        }
        NSString *fixtures = [NSString stringWithUTF8String:argv[1]];
        NSString *settings = [NSString stringWithUTF8String:argv[2]];
        NSString *evidence = [NSString stringWithUTF8String:argv[3]];
        // cacheDisplay cannot reproduce every system-composited control while the
        // desktop is locked. Keep these diagnostic bitmaps out of review evidence.
        NSString *snapshots = [settings.stringByDeletingLastPathComponent stringByAppendingPathComponent:@"snapshots"];
        setenv("MUSAICFM_FIXTURE_IMAGES", fixtures.fileSystemRepresentation, 1);
        setenv("MUSAICFM_SETTINGS_ROOT", settings.fileSystemRepresentation, 1);
        [[NSFileManager defaultManager] createDirectoryAtPath:evidence withIntermediateDirectories:YES attributes:nil error:NULL];
        [[NSFileManager defaultManager] createDirectoryAtPath:snapshots withIntermediateDirectories:YES attributes:nil error:NULL];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        Preferences *preferences = [Preferences preferences];
        preferences.rows = 4; preferences.delays = 30;
        preferences.mode = PreferencesModeLastFmUser;
        preferences.spotifyToken = @"fixture-access-token";
        preferences.spotifyRefresh = @"fixture-refresh-token";
        preferences.spotifyUsesPKCE = YES;
        preferences.artworkSourceIdentifier = nil;
        NSError *saveError;
        check([preferences save:&saveError], @"Can create isolated fixture settings without personal defaults or Keychain");
        PreferencesViewController *controller = openController();
        NSWindow *window = controller.window;
        NSButton *saveButton = [controller valueForKey:@"doneButton"];
        NSView *preview = [controller valueForKey:@"previewView"];
        check(window != nil && preview != nil && NSWidth(preview.bounds) > 0,
              @"Native preferences controller and programmatic ScreenSaverView preview load without a nib crash");
        check([[preview valueForKey:@"totalItems"] count] == 96,
              @"Native preview displays local artwork fixtures without provider requests");
        check(window.delegate == (id)controller, @"Preferences controller receives its window close lifecycle");
        NSButton *keyButton = [controller valueForKey:@"lastfmAPIKeyButton"];
        [window.contentView layoutSubtreeIfNeeded];
        check(keyButton != nil && keyButton.target == controller && keyButton.action == @selector(changeLastfmAPIKey:) &&
              !keyButton.isHiddenOrHasHiddenAncestor && keyButton.enabled,
              @"Last.fm API-key control is visible, enabled, and wired to the native key editor");
        NSRect keyInParent = [keyButton convertRect:keyButton.bounds toView:keyButton.superview];
        NSRect keyInWindow = [keyButton convertRect:keyButton.bounds toView:window.contentView];
        check(NSWidth(keyButton.bounds) > 20 && NSHeight(keyButton.bounds) > 10 &&
              NSContainsRect(NSInsetRect(keyButton.superview.bounds, -0.5, -0.5), keyInParent) &&
              NSContainsRect(NSInsetRect(window.contentView.bounds, -0.5, -0.5), keyInWindow),
              @"Last.fm API-key control fits its stack and preferences window after native layout");
        NSString *previousAPIKey = [preferences.lastfmAPIKey copy];
        NSString *fixtureAPIKey = @"fixture-lastfm-key-never-log";
        preferences.lastfmAPIKey = fixtureAPIKey;
        NSURL *keySnapshotURL = Preferences.sharedSnapshotURL;
        NSURL *credentialURL = [[NSURL fileURLWithPath:settings isDirectory:YES] URLByAppendingPathComponent:@"test-credentials.plist"];
        NSData *snapshotBeforeKeyDialog = [NSData dataWithContentsOfURL:keySnapshotURL];
        NSData *credentialsBeforeKeyDialog = [NSData dataWithContentsOfURL:credentialURL];
        [(id)controller changeLastfmAPIKey:keyButton];
        pump(0.1);
        NSWindow *keySheet = window.attachedSheet;
        NSSecureTextField *keyField = secureFieldInView(keySheet.contentView);
        check(keySheet != nil && [keyField.stringValue isEqual:fixtureAPIKey] &&
              !containsPlaintextOutsideSecureField(keySheet.contentView, fixtureAPIKey),
              @"API-key editor uses secure input without showing the existing key in ordinary text controls");
        NSButton *cancelKey = buttonInView(keySheet.contentView, @"Cancel");
        if (cancelKey) [cancelKey performClick:nil];
        else if (keySheet) [window endSheet:keySheet returnCode:NSAlertSecondButtonReturn];
        pump(0.15);
        check(window.attachedSheet == nil && window.isVisible && [preferences.lastfmAPIKey isEqual:fixtureAPIKey] &&
              [[NSData dataWithContentsOfURL:keySnapshotURL] isEqual:snapshotBeforeKeyDialog] &&
              [[NSData dataWithContentsOfURL:credentialURL] isEqual:credentialsBeforeKeyDialog],
              @"Cancelling the API-key editor neither saves credentials nor publishes screensaver settings");
        preferences.lastfmAPIKey = previousAPIKey;

        NSSlider *rows = [controller valueForKey:@"rowSlider"];
        rows.integerValue = 6;
        [(id)controller didChangeRowSlider:rows];
        check(preferences.rows == 6 && [[preview valueForKey:@"appliedRows"] integerValue] == 6,
              @"Row slider updates both settings and preview geometry");
        NSSlider *delay = [controller valueForKey:@"delaySlider"];
        delay.integerValue = 5;
        [(id)controller didChangeDelaySlider:delay];
        check(preferences.delays == 5 && fabs(((NSTimer *)[preview valueForKey:@"timer"]).timeInterval - 5) < 0.01,
              @"Delay slider updates the active preview timer without resetting typed settings");
        NSButton *tagRadio = [controller valueForKey:@"lastFmTagRadio"];
        [(id)controller didSelectRadio:tagRadio];
        check(preferences.mode == PreferencesModeTag && tagRadio.state == NSControlStateValueOn,
              @"Source radio control updates the selected artwork source");
        capture(window.contentView, [snapshots stringByAppendingPathComponent:@"preferences-native-fixture.png"]);

        Method refresh = class_getInstanceMethod(NSClassFromString(@"MusaicFMView"),
            NSSelectorFromString(@"refreshArtworkWithCompletion:"));
        check(refresh != NULL, @"Renderer exposes a completion-based artwork refresh for transactional save");
        if (!refresh) return 1;
        IMP originalRefresh = method_setImplementation(refresh, (IMP)holdRefresh);
        NSURL *snapshotURL = Preferences.sharedSnapshotURL;
        NSData *beforeSave = [NSData dataWithContentsOfURL:snapshotURL];
        NSUInteger callsBefore = refreshCalls;
        [(id)controller dismissViewController:saveButton];
        check(refreshCalls == callsBefore + 1 && heldRefresh != nil,
              @"Save waits for one artwork refresh instead of exporting stale cached data");
        check(window.isVisible && !saveButton.enabled && [saveButton.title containsString:@"Saving"],
              @"Pending save keeps the window open and disables Save Settings");
        NSButton *spotifyRadio = [controller valueForKey:@"spotifyPlayedAlbumsRadio"];
        check(!rows.enabled && !tagRadio.enabled && !spotifyRadio.enabled,
              @"Pending save disables all source controls, including an authenticated Spotify source");
        check([[NSData dataWithContentsOfURL:snapshotURL] isEqual:beforeSave],
              @"Pending refresh does not replace the existing screensaver snapshot");
        [(id)controller dismissViewController:saveButton];
        check(refreshCalls == callsBefore + 1, @"Repeated Save actions cannot start concurrent refreshes");
        capture(window.contentView, [snapshots stringByAppendingPathComponent:@"preferences-saving-fixture.png"]);
        NSError *fixtureError = [NSError errorWithDomain:@"MusaicFMFixture" code:503
            userInfo:@{NSLocalizedDescriptionKey:@"Fixture provider is unavailable. Your previous screensaver settings were preserved."}];
        deliverRefresh(nil, fixtureError);
        check(window.isVisible && saveButton.enabled && rows.enabled && tagRadio.enabled,
              @"Failed artwork refresh preserves the window and restores editable controls");
        NSWindow *errorSheet = window.attachedSheet;
        check(errorSheet != nil && containsText(errorSheet.contentView, @"Fixture provider is unavailable"),
              @"Failed save presents the actual actionable native error sheet");
        check([[NSData dataWithContentsOfURL:snapshotURL] isEqual:beforeSave],
              @"Failed refresh preserves the last exported screensaver snapshot");
        if (errorSheet) {
            capture(errorSheet.contentView, [snapshots stringByAppendingPathComponent:@"preferences-save-error-fixture.png"]);
            [window endSheet:errorSheet]; [errorSheet orderOut:nil]; pump(0.05);
        }
        preferences.spotifyToken = @"fixture-access-token";
        preferences.spotifyRefresh = @"fixture-refresh-token";
        Artwork *artwork = [Artwork new];
        artwork.album = @"Saved UI Fixture"; artwork.artist = @"Test Artist";
        artwork.artworkUrl = [NSURL URLWithString:@"https://example.invalid/ui-fixture.jpg"];
        artwork.url = [NSURL URLWithString:@"https://example.invalid/album"];
        [(id)controller dismissViewController:saveButton];
        check(heldRefresh != nil && !saveButton.enabled, @"Save can be retried after a provider error");
        deliverRefresh(@[artwork], nil);
        NSDictionary *snapshot = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfURL:snapshotURL]
            options:0 format:NULL error:NULL];
        check(!window.isVisible, @"Successful refresh and persistence close the preferences window");
        check([snapshot[@"rows"] integerValue] == 6 && [snapshot[@"delays"] integerValue] == 5 &&
              [snapshot[@"mode"] integerValue] == PreferencesModeTag,
              @"Successful save exports the edited source, rows, and delay settings");
        NSArray *savedArtworks = snapshot[@"artworks"];
        check(savedArtworks.count == 1 && [savedArtworks.firstObject[@"image"] isEqual:artwork.artworkUrl.absoluteString],
              @"Successful save exports the freshly returned artwork instead of stale preview metadata");
        check(!containsCredentialKeys(snapshot) && ![[[NSString alloc] initWithData:[NSData dataWithContentsOfURL:snapshotURL]
            encoding:NSISOLatin1StringEncoding] containsString:@"fixture-access-token"],
              @"Shared snapshot excludes Spotify credentials");

        // Known same-source cached artwork allows rows/delay-only changes offline.
        PreferencesViewController *offline = openController();
        NSSlider *offlineRows = [offline valueForKey:@"rowSlider"];
        NSSlider *offlineDelay = [offline valueForKey:@"delaySlider"];
        offlineRows.integerValue = 7; [(id)offline didChangeRowSlider:offlineRows];
        offlineDelay.integerValue = 3; [(id)offline didChangeDelaySlider:offlineDelay];
        NSUInteger beforeOfflineSave = refreshCalls;
        heldRefresh = nil;
        [(id)offline dismissViewController:[offline valueForKey:@"doneButton"]];
        pump(0.05);
        check(refreshCalls == beforeOfflineSave && heldRefresh == nil && !offline.window.isVisible,
              @"Settings-only Save reuses a known same-source cache without requiring an offline provider refresh");
        NSDictionary *offlineSnapshot = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfURL:snapshotURL]
            options:0 format:NULL error:NULL];
        check([offlineSnapshot[@"rows"] integerValue] == 7 && [offlineSnapshot[@"delays"] integerValue] == 3 &&
              [offlineSnapshot[@"artworks"] count] == 1 &&
              [preferences.artworkSourceIdentifier isEqual:preferences.selectedSourceIdentifier],
              @"Offline settings-only Save exports edited geometry while preserving owned cached artwork");

        // A source change cannot silently export artwork owned by the prior source.
        PreferencesViewController *changedSource = openController();
        [(id)changedSource didSelectRadio:[changedSource valueForKey:@"lastfmPlayedAlbumsRadio"]];
        NSData *beforeChangedSource = [NSData dataWithContentsOfURL:snapshotURL];
        NSUInteger beforeChangedSave = refreshCalls;
        [(id)changedSource dismissViewController:[changedSource valueForKey:@"doneButton"]];
        check(refreshCalls == beforeChangedSave + 1 && heldRefresh != nil && changedSource.window.isVisible,
              @"Changing the source requires a fresh artwork result even when another source has cached artwork");
        deliverRefresh(nil, fixtureError);
        check(changedSource.window.isVisible && ((NSButton *)[changedSource valueForKey:@"doneButton"]).enabled &&
              [[NSData dataWithContentsOfURL:snapshotURL] isEqual:beforeChangedSource],
              @"Failed changed-source Save remains editable and preserves the prior source snapshot");
        if (changedSource.window.attachedSheet) {
            NSWindow *sheet = changedSource.window.attachedSheet;
            [changedSource.window endSheet:sheet]; [sheet orderOut:nil];
        }
        [changedSource.window close];

        // A closing preferences window must cancel work and reject late save callbacks.
        PreferencesViewController *closing = openController();
        NSView *closingPreview = [closing valueForKey:@"previewView"];
        NSButton *closingSave = [closing valueForKey:@"doneButton"];
        NSTextField *userField = [closing valueForKey:@"lastFmUserTextField"];
        userField.stringValue = @"typed-fixture-user";
        [(id)closing controlTextDidChange:[NSNotification notificationWithName:NSControlTextDidChangeNotification object:userField]];
        NSTimer *debounceTimer = [closing valueForKey:@"previewRefreshTimer"];
        TestAuthenticationSession *authentication = [TestAuthenticationSession new];
        [closing setValue:authentication forKey:@"authenticationSession"];
        observedManager = [closing valueForKey:@"manager"];
        Method cancel = class_getInstanceMethod(NSClassFromString(@"Manager"), @selector(cancelAllRequests));
        originalCancel = method_setImplementation(cancel, (IMP)countCancellation);
        preferences.artworkSourceIdentifier = nil;
        [(id)closing dismissViewController:closingSave];
        NSData *beforeClose = [NSData dataWithContentsOfURL:snapshotURL];
        [closing.window close];
        pump(0.05);
        check(authentication.cancelled && !debounceTimer.valid && managerCancellations > 0,
              @"Window close cancels authentication, pending debounce, and provider work");
        check(![[closingPreview valueForKey:@"renderingActive"] boolValue] && [closingPreview valueForKey:@"timer"] == nil,
              @"Window close stops the preview scheduler");
        deliverRefresh(@[artwork], nil);
        check([[NSData dataWithContentsOfURL:snapshotURL] isEqual:beforeClose] && !closing.window.isVisible,
              @"Late refresh completion after close cannot persist settings or reopen the window");
        method_setImplementation(cancel, originalCancel);

        // The system browser is never started: hold its callback and the token exchange
        // to reproduce completion races against the actual controller close handler.
        Method sessionInit = class_getInstanceMethod(ASWebAuthenticationSession.class,
            @selector(initWithURL:callbackURLScheme:completionHandler:));
        Method heldInit = class_getInstanceMethod(ASWebAuthenticationSession.class,
            @selector(musaic_test_initWithURL:callbackURLScheme:completionHandler:));
        Method sessionStart = class_getInstanceMethod(ASWebAuthenticationSession.class, @selector(start));
        Method heldStart = class_getInstanceMethod(ASWebAuthenticationSession.class, @selector(musaic_test_start));
        Method exchange = class_getInstanceMethod(NSClassFromString(@"Manager"),
            NSSelectorFromString(@"performSpotifyToken:codeVerifier:completionHandler:andFailure:"));
        method_exchangeImplementations(sessionInit, heldInit);
        method_exchangeImplementations(sessionStart, heldStart);
        IMP originalExchange = method_setImplementation(exchange, (IMP)holdTokenExchange);
        PreferencesViewController *authClosing = openController();
        preferences.spotifyToken = nil; preferences.spotifyRefresh = nil;
        [(id)authClosing loginSpotify:[authClosing valueForKey:@"spotifySignIn"]];
        NSString *state = [authClosing valueForKey:@"authenticationState"];
        ASWebAuthenticationSessionCompletionHandler lateAuthCallback = [heldAuthenticationCallback copy];
        NSURLComponents *callback = [NSURLComponents componentsWithString:spotifyRedirectUrl];
        callback.queryItems = @[[NSURLQueryItem queryItemWithName:@"state" value:state],
                                [NSURLQueryItem queryItemWithName:@"code" value:@"fixture-auth-code"]];
        check(interceptedAuthenticationStarts == 1 && state.length > 0 && lateAuthCallback != nil,
              @"Authentication race fixture intercepts session start without opening a browser");
        [authClosing.window close];
        check(![[authClosing valueForKey:@"authenticationInProgress"] boolValue] &&
              [authClosing valueForKey:@"authenticationState"] == nil && [authClosing valueForKey:@"codeVerifier"] == nil,
              @"Closing authentication clears its nonce, verifier, and active attempt state");
        lateAuthCallback(callback.URL, nil); pump(0.1);
        check(tokenExchanges == 0 && !authClosing.window.isVisible && authClosing.window.attachedSheet == nil,
              @"A valid-looking browser callback arriving after close cannot exchange tokens or reopen UI");
        PreferencesViewController *tokenClosing = openController();
        preferences.spotifyToken = nil; preferences.spotifyRefresh = nil;
        [(id)tokenClosing loginSpotify:[tokenClosing valueForKey:@"spotifySignIn"]];
        NSURLComponents *tokenCallback = [NSURLComponents componentsWithString:spotifyRedirectUrl];
        tokenCallback.queryItems = @[[NSURLQueryItem queryItemWithName:@"state" value:[tokenClosing valueForKey:@"authenticationState"]],
                                    [NSURLQueryItem queryItemWithName:@"code" value:@"fixture-auth-code"]];
        heldAuthenticationCallback(tokenCallback.URL, nil); pump(0.1);
        check(tokenExchanges == 1 && heldTokenSuccess != nil,
              @"An active verified callback reaches the held PKCE token exchange");
        NSArray *beforeLateGrant = [preferences.artworks copy];
        PreferencesMode beforeLateMode = preferences.mode;
        [tokenClosing.window close];
        heldTokenSuccess(); pump(0.05);
        check([preferences.artworks isEqualToArray:beforeLateGrant] && preferences.mode == beforeLateMode && !tokenClosing.window.isVisible,
              @"A token-success callback arriving after close cannot clear artwork or switch the selected source");
        Method showError = class_getInstanceMethod(PreferencesViewController.class, NSSelectorFromString(@"showError:"));
        IMP originalShowError = method_setImplementation(showError, (IMP)holdAuthenticationError);
        PreferencesViewController *rootCallbackController = openController();
        preferences.spotifyToken = nil; preferences.spotifyRefresh = nil;
        heldAuthenticationError = nil; heldTokenSuccess = nil; heldTokenVerifier = nil;
        NSUInteger exchangesBeforeRoot = tokenExchanges;
        [(id)rootCallbackController loginSpotify:[rootCallbackController valueForKey:@"spotifySignIn"]];
        NSString *rootVerifier = [[rootCallbackController valueForKey:@"codeVerifier"] copy];
        NSURLComponents *rootCallback = [NSURLComponents componentsWithString:spotifyRedirectUrl];
        rootCallback.path = @"/";
        rootCallback.queryItems = @[[NSURLQueryItem queryItemWithName:@"state" value:[rootCallbackController valueForKey:@"authenticationState"]],
            [NSURLQueryItem queryItemWithName:@"code" value:@"fixture-root-auth-code"]];
        heldAuthenticationCallback(rootCallback.URL, nil); pump(0.1);
        check(tokenExchanges == exchangesBeforeRoot + 1 && heldTokenSuccess != nil && heldAuthenticationError == nil,
              @"A verified root-slash callback reaches token exchange for the registered empty-path authority");
        check(rootVerifier.length > 0 && [heldTokenVerifier isEqual:rootVerifier],
              @"Root-slash callback normalization preserves the original PKCE verifier");
        [rootCallbackController.window close];
        checkRejectedCallback(7, @"Verified Spotify access denial", ^(NSURLComponents *response, NSString *nonce) {
            response.queryItems = @[[NSURLQueryItem queryItemWithName:@"state" value:nonce],
                [NSURLQueryItem queryItemWithName:@"error" value:@"access_denied"],
                [NSURLQueryItem queryItemWithName:@"error_description" value:@"fixture-untrusted-provider-text"]];
        });
        check([heldAuthenticationError.localizedDescription containsString:@"declined or cancelled"],
              @"A verified Spotify denial is distinguished from an unverifiable response");
        checkRejectedCallback(8, @"Verified Spotify configuration error", ^(NSURLComponents *response, NSString *nonce) {
            response.queryItems = @[[NSURLQueryItem queryItemWithName:@"state" value:nonce],
                [NSURLQueryItem queryItemWithName:@"error" value:@"invalid_request"]];
        });
        check([heldAuthenticationError.localizedDescription containsString:@"invalid_request"],
              @"A known OAuth error has a safe actionable identifier");
        checkRejectedCallback(8, @"Unrecognised Spotify error", ^(NSURLComponents *response, NSString *nonce) {
            response.queryItems = @[[NSURLQueryItem queryItemWithName:@"state" value:nonce],
                [NSURLQueryItem queryItemWithName:@"error" value:@"fixture-untrusted-provider-text"]];
        });
        checkRejectedCallback(6, @"Contradictory Spotify code and error", ^(NSURLComponents *response, NSString *nonce) {
            response.queryItems = [response.queryItems arrayByAddingObject:[NSURLQueryItem queryItemWithName:@"error" value:@"access_denied"]];
        });
        checkRejectedCallback(5, @"Mismatched sign-in state", ^(NSURLComponents *response, NSString *nonce) {
            response.queryItems = @[[NSURLQueryItem queryItemWithName:@"state" value:@"different-fixture-state"],
                [NSURLQueryItem queryItemWithName:@"code" value:@"fixture-auth-code"]];
        });
        checkRejectedCallback(5, @"Unverified provider denial", ^(NSURLComponents *response, NSString *nonce) {
            response.queryItems = @[[NSURLQueryItem queryItemWithName:@"error" value:@"access_denied"]];
        });
        checkRejectedCallback(3, @"Unexpected callback host", ^(NSURLComponents *response, NSString *nonce) {
            response.host = @"unexpected-fixture-host";
        });
        checkRejectedCallback(3, @"Unexpected callback path", ^(NSURLComponents *response, NSString *nonce) {
            response.path = @"/unexpected";
        });
        checkRejectedCallback(3, @"Unexpected callback scheme", ^(NSURLComponents *response, NSString *nonce) {
            response.scheme = @"unexpected-fixture-scheme";
        });
        checkRejectedCallback(3, @"Unexpected callback port", ^(NSURLComponents *response, NSString *nonce) {
            response.port = @1234;
        });
        checkRejectedCallback(3, @"Callback containing user information", ^(NSURLComponents *response, NSString *nonce) {
            response.user = @"fixture-user";
        });
        checkRejectedCallback(3, @"Callback containing a fragment", ^(NSURLComponents *response, NSString *nonce) {
            response.fragment = @"fixture-fragment";
        });
        checkRejectedCallback(4, @"Duplicate callback state", ^(NSURLComponents *response, NSString *nonce) {
            response.queryItems = [response.queryItems arrayByAddingObject:[NSURLQueryItem queryItemWithName:@"state" value:nonce]];
        });
        checkRejectedCallback(4, @"Duplicate callback code", ^(NSURLComponents *response, NSString *nonce) {
            response.queryItems = [response.queryItems arrayByAddingObject:[NSURLQueryItem queryItemWithName:@"code" value:@"second-fixture-code"]];
        });
        checkRejectedCallback(9, @"Missing callback code", ^(NSURLComponents *response, NSString *nonce) {
            response.queryItems = @[[NSURLQueryItem queryItemWithName:@"state" value:nonce]];
        });
        checkRejectedCallback(9, @"Empty callback code", ^(NSURLComponents *response, NSString *nonce) {
            response.queryItems = @[[NSURLQueryItem queryItemWithName:@"state" value:nonce],
                [NSURLQueryItem queryItemWithName:@"code" value:@""]];
        });
        method_setImplementation(showError, originalShowError);
        heldAuthenticationError = nil;
        method_setImplementation(exchange, originalExchange);
        method_exchangeImplementations(sessionStart, heldStart);
        method_exchangeImplementations(sessionInit, heldInit);
        heldAuthenticationCallback = nil; heldTokenSuccess = nil; heldTokenVerifier = nil;
        method_setImplementation(refresh, originalRefresh);
        printf("\nPreferences UI assertions: %lu; failures: %lu\n", (unsigned long)assertions, (unsigned long)failures);
        puts("Evidence uses the actual native controller/nib and labelled local artwork fixtures. Provider refresh is held/injected; no live login, personal defaults, Keychain, or lock-screen host is exercised.");
        return failures ? 1 : 0;
    }
}
