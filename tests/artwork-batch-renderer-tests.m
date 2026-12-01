#import <AppKit/AppKit.h>
#import <ScreenSaver/ScreenSaver.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
@import QuartzCore;

@interface NSObject (BatchRendererTestAPI)
+ (NSString *)testDirectory;
+ (id)preferences;
- (void)prepareData:(NSArray *)artworks;
- (void)prepareLayout;
- (void)animate;
- (uint32_t)animationRandomValueBelow:(uint32_t)upperBound;
- (void)configure:(id)item forUrl:(NSURL *)url andType:(NSUInteger)type delay:(NSTimeInterval)delay;
@end

static NSUInteger assertions, failures;
static BOOL chooseUpperBound;
static BOOL recording;
static __weak NSCollectionView *observedCollection;
static NSMutableArray<NSIndexPath *> *configuredPaths;
static IMP originalConfigure;

static void check(BOOL condition, NSString *message) {
    assertions++;
    printf("%s %s\n", condition ? "PASS" : "FAIL", message.UTF8String);
    if (!condition) failures++;
}

// Drive the renderer through deterministic random inputs; assertions below
// inspect its visible images and targets rather than reimplementing its loop.
static uint32_t boundaryRandom(id object, SEL selector, uint32_t upperBound) {
    return chooseUpperBound && upperBound ? upperBound - 1 : 0;
}

static BOOL reduceMotionEnabled(id object, SEL selector) { return YES; }

static void recordConfigure(id object, SEL selector, NSCollectionViewItem *item, NSURL *url, NSUInteger animation, NSTimeInterval delay) {
    if (recording) {
        NSIndexPath *path = [observedCollection indexPathForItem:item];
        [configuredPaths addObject:path ?: [NSIndexPath indexPathWithIndex:NSNotFound]];
    }
    ((void (*)(id, SEL, id, id, NSUInteger, NSTimeInterval))originalConfigure)(object, selector, item, url, animation, delay);
}

static BOOL hasTransitionOverlay(CALayer *layer) {
    if ([layer.name isEqual:@"MusaicFMArtworkTransition"]) return YES;
    for (CALayer *child in layer.sublayers) if (hasTransitionOverlay(child)) return YES;
    return NO;
}

static void pump(NSTimeInterval duration) {
    NSDate *deadline = [NSDate dateWithTimeIntervalSinceNow:duration];
    while (deadline.timeIntervalSinceNow > 0) {
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode
                           beforeDate:[NSDate dateWithTimeIntervalSinceNow:MIN(0.02, deadline.timeIntervalSinceNow)]];
    }
}

static NSData *imageFingerprint(NSImage *image) {
    if (!image) return NSData.data;
    NSData *fingerprint;
    @autoreleasepool {
        NSData *pixels = image.TIFFRepresentation;
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256(pixels.bytes, (CC_LONG)pixels.length, digest);
        fingerprint = [NSData dataWithBytes:digest length:sizeof(digest)];
    }
    return fingerprint;
}

// A snapshot of the actual cells on screen, including decoded image bytes.
static NSDictionary<NSIndexPath *, NSDictionary *> *visibleSnapshot(NSView *view) {
    NSCollectionView *collection = [view valueForKey:@"collectionView"];
    NSArray *artworks = [view valueForKey:@"currentItems"];
    NSMutableDictionary *result = [NSMutableDictionary new];
    for (NSIndexPath *path in collection.indexPathsForVisibleItems) {
        NSCollectionViewItem *item = [collection itemAtIndexPath:path];
        if (!item || path.section != 0 || path.item >= artworks.count) continue;
        NSURL *url = [artworks[path.item] valueForKey:@"artworkUrl"];
        result[path] = @{@"url": url.absoluteString ?: @"", @"pixels": imageFingerprint(item.imageView.image)};
    }
    return result;
}

static NSSet<NSIndexPath *> *changedPaths(NSDictionary *before, NSDictionary *after, NSString *key) {
    NSMutableSet *changed = [NSMutableSet new];
    for (NSIndexPath *path in before) {
        if (after[path] && ![before[path][key] isEqual:after[path][key]]) [changed addObject:path];
    }
    return changed;
}

static NSUInteger uniqueVisibleCovers(NSDictionary<NSIndexPath *, NSDictionary *> *snapshot) {
    NSMutableSet *covers = [NSMutableSet new];
    for (NSDictionary *cell in snapshot.allValues) [covers addObject:cell[@"url"]];
    return covers.count;
}

static void setRange(id preferences, NSInteger minimum, NSInteger maximum) {
    [preferences setValue:@(minimum) forKey:@"artworkChangesMinimum"];
    [preferences setValue:@(maximum) forKey:@"artworkChangesMaximum"];
}

static void settleWall(NSView *view) {
    [view layoutSubtreeIfNeeded];
    [[view valueForKey:@"collectionView"] layoutSubtreeIfNeeded];
    [view displayIfNeeded];
    pump(0.08);
    // Keep real interval work from interfering with individual assertions. Tests
    // fire the production timer directly, exercising its actual callback.
    ((NSTimer *)[view valueForKey:@"timer"]).fireDate = NSDate.distantFuture;
}

static void checkSuccessfulBatch(ScreenSaverView *view, NSUInteger expectedCount, NSString *label) {
    @autoreleasepool {
        NSDictionary *before = visibleSnapshot(view);
        NSTimer *timer = [view valueForKey:@"timer"];
        configuredPaths = [NSMutableArray new];
        recording = YES;
        [timer fire];
        recording = NO;
        NSDictionary *after = visibleSnapshot(view);
        NSSet *targets = [NSSet setWithArray:configuredPaths];
        check(configuredPaths.count == expectedCount, [label stringByAppendingString:@": requested count reaches the visible wall"]);
        check(targets.count == configuredPaths.count && [targets isSubsetOfSet:[NSSet setWithArray:before.allKeys]],
              [label stringByAppendingString:@": every selected tile is visible and selected only once"]);
        check([changedPaths(before, after, @"url") isEqualToSet:targets],
              [label stringByAppendingString:@": exactly the selected tiles receive different cover URLs"]);
        check([changedPaths(before, after, @"pixels") isEqualToSet:targets],
              [label stringByAppendingString:@": decoded cover images visibly change on exactly those tiles"]);
        check(timer.valid && [view valueForKey:@"timer"] == timer,
              [label stringByAppendingString:@": the interval scheduler remains active"]);
    }
}

static id artwork(Class artworkClass, NSString *path) {
    id result = [artworkClass new];
    [result setValue:[NSURL fileURLWithPath:path] forKey:@"artworkUrl"];
    return result;
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 4) {
            fprintf(stderr, "usage: artwork-batch-renderer-tests saver-bundle fixture-directory isolated-settings-directory\n");
            return 2;
        }
        NSString *bundlePath = [NSString stringWithUTF8String:argv[1]];
        NSString *fixtures = [NSString stringWithUTF8String:argv[2]];
        NSString *settings = [NSString stringWithUTF8String:argv[3]];
        setenv("MUSAICFM_FIXTURE_IMAGES", fixtures.fileSystemRepresentation, 1);
        setenv("MUSAICFM_SETTINGS_ROOT", settings.fileSystemRepresentation, 1);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSError *error;
        if (![[NSBundle bundleWithPath:bundlePath] loadAndReturnError:&error]) {
            fprintf(stderr, "Cannot load Debug saver: %s\n", error.localizedDescription.UTF8String);
            return 3;
        }
        Class preferencesClass = NSClassFromString(@"Preferences");
        Class viewClass = NSClassFromString(@"MusaicFMView");
        Class artworkClass = NSClassFromString(@"Artwork");
        if (![[preferencesClass testDirectory] isEqual:settings]) {
            fprintf(stderr, "Refusing to run without the Debug isolated-settings override.\n");
            return 4;
        }
        Method random = class_getInstanceMethod(viewClass, @selector(animationRandomValueBelow:));
        if (!random) {
            fprintf(stderr, "Rebuild the Debug saver with batch animation before running this test.\n");
            return 5;
        }
        id preferences = [preferencesClass preferences];
        [preferences setValue:@4 forKey:@"rows"];
        [preferences setValue:@6 forKey:@"delays"];
        ScreenSaverView *view = [[viewClass alloc] initWithFrame:NSMakeRect(0, 0, 1200, 720) isPreview:YES];
        view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
        NSWindow *window = [[NSWindow alloc] initWithContentRect:view.frame
            styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskResizable
            backing:NSBackingStoreBuffered defer:NO];
        window.title = @"MusaicFM batch animation — isolated local fixtures";
        window.contentView = view;
        [window makeKeyAndOrderFront:nil];
        [view startAnimation];
        settleWall(view);
        observedCollection = [view valueForKey:@"collectionView"];
        check(visibleSnapshot(view).count >= 10, @"The fixture wall contains enough actually visible cells for the 5–10 range");
        IMP originalRandom = method_setImplementation(random, (IMP)boundaryRandom);
        Method configure = class_getInstanceMethod(viewClass, @selector(configure:forUrl:andType:delay:));
        if (!configure) { fprintf(stderr, "Rebuild the Debug saver with delayed artwork transitions before running.\n"); return 6; }
        originalConfigure = method_setImplementation(configure, (IMP)recordConfigure);

        // A library larger than the wall should retain distinct visible covers
        // across batches. Repeated upper-bound draws used to assign the same
        // final library cover to several different cells in a single batch.
        NSArray *largeLibrary = [[view valueForKey:@"totalItems"] copy];
        [(id)view prepareData:largeLibrary]; settleWall(view);
        NSDictionary *diverseBefore = visibleSnapshot(view);
        check(largeLibrary.count == 96 && uniqueVisibleCovers(diverseBefore) == diverseBefore.count,
              @"The 96-cover fixture starts with a distinct cover on every visible tile");
        setRange(preferences, 10, 10);
        chooseUpperBound = YES;
        for (NSUInteger cycle = 0; cycle < 4; cycle++) {
            NSDictionary *before = visibleSnapshot(view);
            checkSuccessfulBatch(view, 10, [NSString stringWithFormat:@"Diverse-library interval %lu", (unsigned long)cycle + 1]);
            NSDictionary *after = visibleSnapshot(view);
            printf("DIVERSITY interval=%lu visible=%lu unique_before=%lu unique_after=%lu\n",
                   (unsigned long)cycle + 1, (unsigned long)after.count,
                   (unsigned long)uniqueVisibleCovers(before), (unsigned long)uniqueVisibleCovers(after));
            check(uniqueVisibleCovers(after) == after.count,
                  @"A large library retains a distinct cover on every visible tile after a 10-target interval");
        }

        setRange(preferences, 5, 10);
        chooseUpperBound = NO;
        checkSuccessfulBatch(view, 5, @"Range lower endpoint");
        chooseUpperBound = YES;
        checkSuccessfulBatch(view, 10, @"Range upper endpoint");
        setRange(preferences, 7, 7);
        checkSuccessfulBatch(view, 7, @"Fixed-count interval");
        setRange(preferences, 1, 1);
        checkSuccessfulBatch(view, 1, @"Minimum allowed fixed count");
        setRange(preferences, 50, 50);
        checkSuccessfulBatch(view, MIN((NSUInteger)50, visibleSnapshot(view).count), @"Maximum allowed count capped to the wall");

        NSArray *twoCovers = @[artwork(artworkClass, [fixtures stringByAppendingPathComponent:@"fixture-01.png"]),
                              artwork(artworkClass, [fixtures stringByAppendingPathComponent:@"fixture-02.png"])];
        [(id)view prepareData:twoCovers];
        settleWall(view);
        NSMutableSet *visibleCovers = [NSMutableSet new];
        for (NSDictionary *cell in visibleSnapshot(view).allValues) [visibleCovers addObject:cell[@"url"]];
        check(visibleCovers.count == 2, @"Both library covers are already displayed before the small-library test");
        setRange(preferences, 5, 5);
        chooseUpperBound = NO;
        checkSuccessfulBatch(view, 5, @"Two-cover library already filling the wall");

        Method reduceMotion = class_getInstanceMethod(NSWorkspace.class, @selector(accessibilityDisplayShouldReduceMotion));
        check(reduceMotion != NULL, @"The process can exercise the public Reduce Motion preference without changing system settings");
        if (reduceMotion) {
            IMP originalReduceMotion = method_setImplementation(reduceMotion, (IMP)reduceMotionEnabled);
            setRange(preferences, 3, 3);
            checkSuccessfulBatch(view, 3, @"Reduced-motion batch");
            BOOL anyOverlay = NO, anyAnimation = NO;
            for (NSIndexPath *path in configuredPaths) {
                CALayer *layer = [observedCollection itemAtIndexPath:path].imageView.layer;
                anyOverlay |= hasTransitionOverlay(layer);
                anyAnimation |= layer.animationKeys.count > 0;
            }
            check(!anyOverlay && !anyAnimation, @"Reduce Motion changes every selected tile instantly without transition overlays or animations");
            method_setImplementation(reduceMotion, originalReduceMotion);
        }

        [(id)view prepareData:@[twoCovers[0], twoCovers[0]]];
        settleWall(view);
        setRange(preferences, 5, 10);
        NSDictionary *oneCoverBefore = visibleSnapshot(view);
        configuredPaths = [NSMutableArray new]; recording = YES;
        [(NSTimer *)[view valueForKey:@"timer"] fire];
        recording = NO;
        NSDictionary *oneCoverAfter = visibleSnapshot(view);
        check(!configuredPaths.count && !changedPaths(oneCoverBefore, oneCoverAfter, @"pixels").count &&
              !changedPaths(oneCoverBefore, oneCoverAfter, @"url").count,
              @"A single unique cover, including duplicate records, produces no fake changes");
        check(((NSTimer *)[view valueForKey:@"timer"]).valid, @"One-cover libraries keep their scheduler available for later data");

        [preferences setValue:@2 forKey:@"rows"];
        [window setContentSize:NSMakeSize(240, 240)];
        [(id)view prepareLayout]; [(id)view prepareData:twoCovers];
        settleWall(view);
        NSUInteger smallCount = visibleSnapshot(view).count;
        check(smallCount > 0 && smallCount < 5, @"The small-wall fixture has fewer visible tiles than the configured minimum");
        chooseUpperBound = YES;
        checkSuccessfulBatch(view, smallCount, @"Small-wall visible-count cap");

        // A failed image replacement must preserve old rendered pixels even
        // when several distinct cells were selected in the same interval.
        [(id)view prepareData:twoCovers]; settleWall(view);
        NSArray *missing = @[artwork(artworkClass, [fixtures stringByAppendingPathComponent:@"missing-a.png"]),
                             artwork(artworkClass, [fixtures stringByAppendingPathComponent:@"missing-b.png"])];
        [view setValue:missing forKey:@"totalItems"];
        setRange(preferences, 2, 2);
        NSDictionary *failureBefore = visibleSnapshot(view);
        NSTimer *failureTimer = [view valueForKey:@"timer"];
        configuredPaths = [NSMutableArray new]; recording = YES;
        [failureTimer fire]; recording = NO;
        NSDictionary *failureAfter = visibleSnapshot(view);
        check(configuredPaths.count == 2 && [NSSet setWithArray:configuredPaths].count == 2,
              @"Failed-image interval still selects two different visible cells");
        check(!changedPaths(failureBefore, failureAfter, @"pixels").count && failureTimer.valid &&
              [view valueForKey:@"timer"] == failureTimer,
              @"Batch image failures retain existing covers and leave the same scheduler running");

        [view stopAnimation];
        NSDictionary *stoppedBefore = visibleSnapshot(view);
        configuredPaths = [NSMutableArray new]; recording = YES;
        [(id)view animate]; recording = NO;
        NSDictionary *stoppedAfter = visibleSnapshot(view);
        check(!configuredPaths.count && !changedPaths(stoppedBefore, stoppedAfter, @"url").count &&
              !changedPaths(stoppedBefore, stoppedAfter, @"pixels").count && !failureTimer.valid,
              @"Stopped renderers perform no batch work or image changes");

        method_setImplementation(configure, originalConfigure);
        method_setImplementation(random, originalRandom);
        window.contentView = [NSView new];
        [window orderOut:nil];
        printf("\nArtwork batch renderer assertions: %lu; failures: %lu\n", (unsigned long)assertions, (unsigned long)failures);
        return failures ? 1 : 0;
    }
}
