#import <AppKit/AppKit.h>
#import <ScreenSaver/ScreenSaver.h>
#import <objc/runtime.h>

typedef NSURL * _Nullable (^TestApplicationLocator)(void);
typedef void (^TestApplicationOpener)(NSURL *, void (^)(BOOL, NSError * _Nullable));

// The harness dynamically loads the exact built saver. It does not link a
// separate launcher implementation or the companion's SwiftUI/provider objects.
@interface NSWindowController (MusaicLauncherTestAPI)
- (instancetype)initWithApplicationLocator:(TestApplicationLocator)locator opener:(TestApplicationOpener)opener;
- (void)prepareForPresentation;
- (void)openSettings:(id)sender;
- (void)dismissSettings:(id)sender;
@property (nonatomic, readonly, getter=isOpening) BOOL opening;
@property (nonatomic, readonly, copy) NSString *statusMessage;
@end

@interface NSObject (MusaicHostIsolationTestAPI)
+ (NSString *)testDirectory;
+ (BOOL)isScreenSaverHost;
@end

static NSUInteger assertions;
static NSUInteger failures;
static NSUInteger legacyAllocations;
static NSUInteger credentialReads;
static IMP originalLegacyAllocation;
static IMP originalCredentialRead;

static void check(BOOL condition, NSString *message) {
    assertions++;
    printf("%s %s\n", condition ? "PASS" : "FAIL", message.UTF8String);
    if (!condition) failures++;
}

static void pump(NSTimeInterval seconds) {
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (end.timeIntervalSinceNow > 0)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode
            beforeDate:[NSDate dateWithTimeIntervalSinceNow:MIN(0.01, end.timeIntervalSinceNow)]];
}

static BOOL waitUntil(BOOL (^predicate)(void)) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:2];
    while (!predicate() && deadline.timeIntervalSinceNow > 0) pump(0.01);
    return predicate();
}

static id countLegacyAllocation(id cls, SEL selector, NSZone *zone) {
    legacyAllocations++;
    return ((id (*)(id, SEL, NSZone *))originalLegacyAllocation)(cls, selector, zone);
}

static void countCredentialRead(id object, SEL selector) {
    credentialReads++;
    ((void (*)(id, SEL))originalCredentialRead)(object, selector);
}

static NSWindow *parentWindow(void) {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 680, 420)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable
        backing:NSBackingStoreBuffered defer:NO];
    window.title = @"MusaicFM settings launcher — isolated fixture";
    window.releasedWhenClosed = NO;
    [window makeKeyAndOrderFront:nil];
    return window;
}

static void beginSheet(NSWindow *parent, NSWindowController *controller, NSMutableArray *ended) {
    [controller prepareForPresentation];
    [parent beginSheet:controller.window completionHandler:^(__unused NSModalResponse response) {
        if (ended) [ended addObject:NSNull.null];
    }];
    waitUntil(^BOOL { return controller.window.sheetParent == parent; });
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 4) {
            fprintf(stderr, "usage: settings-launcher-tests saver-bundle isolated-settings-directory evidence-directory\n");
            return 2;
        }
        setvbuf(stdout, NULL, _IOLBF, 0);
        NSString *saverPath = [NSString stringWithUTF8String:argv[1]];
        NSString *settings = [NSString stringWithUTF8String:argv[2]];
        setenv("MUSAICFM_SETTINGS_ROOT", settings.fileSystemRepresentation, 1);
        setenv("MUSAICFM_READ_SHARED_SNAPSHOT", "1", 1);
        unsetenv("MUSAICFM_FIXTURE_IMAGES");
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];

        NSBundle *bundle = [NSBundle bundleWithPath:saverPath];
        NSError *loadError;
        check([bundle loadAndReturnError:&loadError], @"The exact built Debug screensaver bundle loads in the fixture process");
        if (!bundle.isLoaded) { fprintf(stderr, "%s\n", loadError.localizedDescription.UTF8String); return 1; }
        Class preferences = NSClassFromString(@"Preferences");
        BOOL isolated = [preferences respondsToSelector:@selector(testDirectory)] &&
            [[preferences testDirectory] isEqual:settings] && [preferences isScreenSaverHost];
        check(isolated, @"DEBUG isolation and simulated Apple-host routing are active before initializing a saver view");
        if (!isolated) {
            fputs("Refusing to initialize a saver without isolated DEBUG settings.\n", stderr);
            return 1;
        }
        Class viewClass = bundle.principalClass;
        ScreenSaverView *view = [[viewClass alloc] initWithFrame:NSMakeRect(0, 0, 640, 400) isPreview:YES];
        check(view != nil, @"The saver principal view initializes in the simulated Apple-host environment");
        Class legacy = NSClassFromString(@"PreferencesViewController");
        if (legacy) {
            Method allocation = class_getClassMethod(legacy, @selector(allocWithZone:));
            originalLegacyAllocation = method_getImplementation(allocation);
            class_replaceMethod(object_getClass(legacy), @selector(allocWithZone:),
                (IMP)countLegacyAllocation, method_getTypeEncoding(allocation));
        }
        Method credentialRead = class_getInstanceMethod(preferences, NSSelectorFromString(@"loadCredentials"));
        if (credentialRead) originalCredentialRead = method_setImplementation(credentialRead, (IMP)countCredentialRead);
        BOOL hasSheet = view.hasConfigureSheet;
        NSWindow *configured = view.configureSheet;
        check(hasSheet, @"Options is advertised in the actual saver while the simulated Apple host reads a shared snapshot");
        check(configured != nil, @"The actual saver returns a settings-launcher window to the host");
        check(view.configureSheet == configured && view.hasConfigureSheet == hasSheet,
              @"Repeated host sheet queries return the same launcher window without side effects");
        check(legacyAllocations == 0 && credentialReads == 0,
              @"Host Options queries do not allocate the legacy settings controller or read credentials");
        Class launcherClass = NSClassFromString(@"MusaicSettingsLauncherController");
        check(launcherClass != nil, @"The settings launcher implementation is packaged in the saver product");
        if (!launcherClass || !configured) {
            if (credentialRead) method_setImplementation(credentialRead, originalCredentialRead);
            printf("\nSettings launcher assertions: %lu; failures: %lu\n", (unsigned long)assertions, (unsigned long)failures);
            return 1;
        }
        check([configured.windowController isKindOfClass:launcherClass],
              @"The host's returned sheet belongs to the packaged settings launcher controller");

        __block NSUInteger locatorCalls = 0;
        __block NSUInteger openerCalls = 0;
        __block NSURL *locatedURL;
        __block NSURL *openedURL;
        NSMutableArray *callbacks = [NSMutableArray new];
        NSWindowController *controller = [[launcherClass alloc]
            initWithApplicationLocator:^NSURL *{ locatorCalls++; return locatedURL; }
            opener:^(NSURL *url, void (^completion)(BOOL, NSError *)) {
                openerCalls++; openedURL = url; [callbacks addObject:[completion copy]];
            }];
        NSWindow *window = controller.window;
        [controller prepareForPresentation];
        check(window && controller.window == window && locatorCalls == 0 && openerCalls == 0,
              @"Creating and querying a launcher never locates or opens an application");
        NSButton *open = [controller valueForKey:@"openButton"];
        NSButton *done = [controller valueForKey:@"doneButton"];
        NSTextField *status = [controller valueForKey:@"statusLabel"];
        NSString *initialStatus = controller.statusMessage.copy;
        check(open && done && status && open.target == controller && done.target == controller,
              @"The launcher exposes wired Open Settings and Done controls plus visible status");

        NSMutableArray *ended = [NSMutableArray new];
        NSWindow *parent = parentWindow();
        beginSheet(parent, controller, ended);
        check(window.sheetParent == parent && locatorCalls == 0 && openerCalls == 0,
              @"Attaching the real launcher sheet still performs no application lookup or launch");
        [controller openSettings:open];
        check(locatorCalls == 1 && openerCalls == 0 && !controller.isOpening && open.enabled && window.sheetParent == parent,
              @"A missing companion leaves the sheet open with an enabled retry action");
        check(controller.statusMessage.length > 0 && status.stringValue.length > 0 &&
              ![controller.statusMessage isEqual:initialStatus],
              @"A missing companion presents a readable recovery message");

        locatedURL = [NSURL fileURLWithPath:@"/Applications/FixtureMusaicFMPreferences.app"];
        [controller openSettings:open];
        check(locatorCalls == 2 && openerCalls == 1 && [openedURL isEqual:locatedURL] && controller.isOpening && !open.enabled,
              @"Only explicit Open Settings locates the companion and starts the injected opener");
        [controller openSettings:open];
        [controller prepareForPresentation];
        check(locatorCalls == 2 && openerCalls == 1 && controller.isOpening && !open.enabled,
              @"Duplicate clicks and repeated visible-sheet queries cannot start another application open");
        void (^first)(BOOL, NSError *) = callbacks[0];
        NSString *openingStatus = controller.statusMessage.copy;
        NSError *failure = [NSError errorWithDomain:@"MusaicLauncherFixture" code:1
            userInfo:@{NSLocalizedDescriptionKey: @"Fixture application could not open."}];
        first(NO, failure); waitUntil(^BOOL { return !controller.isOpening; });
        check(!controller.isOpening && open.enabled && window.sheetParent == parent &&
              controller.statusMessage.length > 0 && ![controller.statusMessage isEqual:openingStatus],
              @"An opener failure re-enables retry and keeps the parent sheet attached");
        [controller openSettings:open];
        check(openerCalls == 2 && controller.isOpening, @"Retry starts a fresh opener attempt");
        first(YES, nil); pump(0.03);
        check(window.sheetParent == parent && controller.isOpening,
              @"A duplicate callback from an earlier failed attempt cannot finish the current attempt");
        void (^second)(BOOL, NSError *) = callbacks[1];
        second(YES, nil); waitUntil(^BOOL { return window.sheetParent == nil && ended.count == 1; });
        check(window.sheetParent == nil && !window.isVisible && ended.count == 1,
              @"Successful opening ends the real sheet and calls its parent completion once");
        NSString *statusAfterSuccess = controller.statusMessage.copy;
        second(NO, failure); pump(0.03);
        check(ended.count == 1 && !window.isVisible && [controller.statusMessage isEqual:statusAfterSuccess],
              @"Duplicate callbacks after success cannot reopen the sheet or replace its status");

        beginSheet(parent, controller, ended);
        check(!controller.isOpening && open.enabled && window.sheetParent == parent,
              @"A dismissed launcher can be presented again in a clean state");
        [controller openSettings:open];
        void (^closing)(BOOL, NSError *) = callbacks[2];
        [controller dismissSettings:done]; waitUntil(^BOOL { return window.sheetParent == nil && ended.count == 2; });
        check(window.sheetParent == nil && !window.isVisible && ended.count == 2 && !controller.isOpening,
              @"Done ends a real sheet even while an opener request is pending");
        NSString *statusAfterDone = controller.statusMessage.copy;
        __block BOOL lateCallbacksDelivered = NO;
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            closing(YES, nil); closing(NO, failure);
            dispatch_async(dispatch_get_main_queue(), ^{ lateCallbacksDelivered = YES; });
        });
        waitUntil(^BOOL { return lateCallbacksDelivered; });
        check(ended.count == 2 && !window.isVisible && !controller.isOpening && [controller.statusMessage isEqual:statusAfterDone],
              @"Late and duplicate background callbacks after Done cannot revive or alter the closed sheet");

        beginSheet(parent, controller, ended);
        [controller openSettings:open];
        void (^background)(BOOL, NSError *) = callbacks[3];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ background(NO, failure); });
        waitUntil(^BOOL { return !controller.isOpening; });
        check(!controller.isOpening && open.enabled && window.sheetParent == parent,
              @"A current background opener failure safely restores the main-thread retry UI");
        [controller dismissSettings:done]; waitUntil(^BOOL { return ended.count == 3 && window.sheetParent == nil; });
        check(ended.count == 3 && window.sheetParent == nil, @"Done cleanly dismisses a sheet after an opener failure");

        beginSheet(parent, controller, ended);
        [controller openSettings:open];
        void (^backgroundSuccess)(BOOL, NSError *) = callbacks[4];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ backgroundSuccess(YES, nil); });
        waitUntil(^BOOL { return ended.count == 4 && window.sheetParent == nil; });
        check(ended.count == 4 && window.sheetParent == nil && !window.isVisible && !controller.isOpening,
              @"A current background opener success safely ends the real sheet on the main thread");

        beginSheet(parent, controller, ended);
        [controller openSettings:open];
        void (^externallyClosing)(BOOL, NSError *) = callbacks[5];
        [window close]; waitUntil(^BOOL { return ended.count == 5 && window.sheetParent == nil; });
        check(ended.count == 5 && window.sheetParent == nil && !window.isVisible && !controller.isOpening,
              @"Closing the launcher window directly ends its host sheet and invalidates pending work");
        NSString *statusAfterClose = controller.statusMessage.copy;
        externallyClosing(NO, failure); externallyClosing(YES, nil); pump(0.03);
        check(ended.count == 5 && !window.isVisible && [controller.statusMessage isEqual:statusAfterClose],
              @"Callbacks after direct window closure cannot mutate or reopen the launcher");

        beginSheet(parent, controller, ended);
        [controller openSettings:open];
        void (^externallyHidden)(BOOL, NSError *) = callbacks[6];
        [parent endSheet:window returnCode:NSModalResponseCancel];
        [window orderOut:nil];
        waitUntil(^BOOL { return ended.count == 6 && window.sheetParent == nil; });
        check(ended.count == 6 && !window.isVisible,
              @"The host can end and hide a pending launcher without calling Done or closing its window");
        NSString *statusAfterHide = controller.statusMessage.copy;
        externallyHidden(NO, failure); externallyHidden(YES, nil); pump(0.03);
        check(!controller.isOpening && !window.isVisible && ended.count == 6 &&
              [controller.statusMessage isEqual:statusAfterHide],
              @"Callbacks after host-driven sheet removal cannot revive or change the hidden launcher");

        beginSheet(parent, controller, ended);
        [controller openSettings:open];
        void (^reopened)(BOOL, NSError *) = callbacks[7];
        externallyHidden(YES, nil); externallyHidden(NO, failure); pump(0.03);
        check(controller.isOpening && window.sheetParent == parent && ended.count == 6,
              @"A callback from a host-dismissed presentation cannot finish the reopened launch attempt");
        reopened(YES, nil);
        waitUntil(^BOOL { return ended.count == 7 && window.sheetParent == nil; });
        check(ended.count == 7 && !window.isVisible && !controller.isOpening,
              @"A reopened launcher still completes its own successful attempt exactly once");

        check(legacyAllocations == 0 && credentialReads == 0 && openerCalls == 8,
              @"All launcher cases used explicit injected opens without legacy UI, credentials or a real application launch");
        if (credentialRead) method_setImplementation(credentialRead, originalCredentialRead);
        [view stopAnimation];
        [parent close];
        printf("\nSettings launcher assertions: %lu; failures: %lu\n", (unsigned long)assertions, (unsigned long)failures);
        puts("Loads the exact built saver and simulates its Apple-host snapshot path. Real NSWindow parent/sheet lifecycles use injected application lookup/open callbacks; no companion, Music event, browser, personal settings or credential store is opened. This does not prove System Settings exposes Options on every macOS release.");
        return failures ? 1 : 0;
    }
}
