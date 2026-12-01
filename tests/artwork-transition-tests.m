#import <AppKit/AppKit.h>
#import <ScreenSaver/ScreenSaver.h>
#import <objc/runtime.h>
@import QuartzCore;

@interface NSObject (ArtworkTransitionTests)
+ (NSString *)testDirectory;
+ (id)preferences;
- (void)displayImage:(NSImage *)image withAnimation:(NSUInteger)animation delay:(NSTimeInterval)delay;
- (void)cancelArtworkTransition;
- (void)animate;
- (uint32_t)animationRandomValueBelow:(uint32_t)upperBound;
@end

static NSUInteger assertions, failures;
static BOOL forceReducedMotion, upperRandom, recordingDisplay;
static IMP originalDisplay;
static NSMutableArray<NSDictionary *> *displayRecords;

static void check(BOOL condition, NSString *message) {
    assertions++;
    printf("%s %s\n", condition ? "PASS" : "FAIL", message.UTF8String);
    if (!condition) failures++;
}

static void pumpUntil(CFTimeInterval deadline) {
    while (CACurrentMediaTime() < deadline) {
        NSTimeInterval remaining = deadline - CACurrentMediaTime();
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:MIN(0.015, MAX(0, remaining))]];
    }
}
static void pump(NSTimeInterval duration) { pumpUntil(CACurrentMediaTime() + duration); }

static BOOL reducedMotion(id object, SEL selector) { return forceReducedMotion; }
static uint32_t deterministicRandom(id object, SEL selector, uint32_t bound) { return upperRandom && bound ? bound - 1 : 0; }

static CALayer *namedLayer(CALayer *root, NSString *name) {
    if ([root.name isEqual:name]) return root;
    for (CALayer *child in root.sublayers) {
        CALayer *found = namedLayer(child, name);
        if (found) return found;
    }
    return nil;
}

static CALayer *overlay(NSCollectionViewItem *item) { return namedLayer(item.view.layer, @"MusaicFMArtworkTransition"); }

static CFTimeInterval firstAnimationStart(CALayer *root) {
    CFTimeInterval first = INFINITY;
    for (NSString *key in root.animationKeys) {
        CAAnimation *animation = [root animationForKey:key];
        if (animation.beginTime > 0) first = MIN(first, [root convertTime:animation.beginTime toLayer:nil]);
    }
    for (CALayer *child in root.sublayers) first = MIN(first, firstAnimationStart(child));
    return first;
}

static void recordDisplay(id object, SEL selector, NSImage *image, NSUInteger animation, NSTimeInterval delay) {
    CFTimeInterval calledAt = CACurrentMediaTime();
    ((void (*)(id, SEL, id, NSUInteger, NSTimeInterval))originalDisplay)(object, selector, image, animation, delay);
    if (!recordingDisplay) return;
    CALayer *container = overlay(object);
    CFTimeInterval start = container ? firstAnimationStart(container) : INFINITY;
    [displayRecords addObject:@{@"item": object, @"image": image, @"style": @(animation), @"delay": @(delay),
                                @"calledAt": @(calledAt), @"start": @(start)}];
}

static NSImage *solidImage(unsigned char red, unsigned char green, unsigned char blue) {
    NSBitmapImageRep *bitmap = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:200 pixelsHigh:200
        bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:800 bitsPerPixel:32];
    for (NSUInteger index = 0; index < 200 * 200; index++) {
        bitmap.bitmapData[index * 4] = red;
        bitmap.bitmapData[index * 4 + 1] = green;
        bitmap.bitmapData[index * 4 + 2] = blue;
        bitmap.bitmapData[index * 4 + 3] = 255;
    }
    NSImage *image = [[NSImage alloc] initWithSize:NSMakeSize(200, 200)];
    [image addRepresentation:bitmap];
    return image;
}

typedef struct {
    NSUInteger inside, opaque, red, blue, green, mixed, outsidePainted;
    BOOL usedPresentation;
} PixelSample;

// Render the real presentation-layer tree, not an expected bitmap synthesized
// from animation key paths. A transparent margin also catches unclipped slides.
static PixelSample samplePixels(NSCollectionViewItem *item) {
    CALayer *layer = item.imageView.layer.presentationLayer;
    PixelSample result = {0};
    result.usedPresentation = layer != nil;
    if (!layer) return result;
    size_t width = (size_t)llround(CGRectGetWidth(layer.bounds));
    size_t height = (size_t)llround(CGRectGetHeight(layer.bounds));
    if (!width || !height || width > 1000 || height > 1000) return result;
    const size_t margin = 20, canvasWidth = width + margin * 2, canvasHeight = height + margin * 2;
    CGColorSpaceRef space = CGColorSpaceCreateDeviceRGB();
    CGContextRef context = CGBitmapContextCreate(NULL, canvasWidth, canvasHeight, 8, canvasWidth * 4, space,
        kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(space);
    if (!context) return result;
    CGContextTranslateCTM(context, margin - CGRectGetMinX(layer.bounds), margin - CGRectGetMinY(layer.bounds));
    [layer renderInContext:context];
    unsigned char *pixels = CGBitmapContextGetData(context);
    for (size_t y = 0; y < canvasHeight; y += 2) for (size_t x = 0; x < canvasWidth; x += 2) {
        unsigned char *pixel = pixels + (y * canvasWidth + x) * 4;
        BOOL inside = x >= margin + 2 && x < margin + width - 2 && y >= margin + 2 && y < margin + height - 2;
        BOOL outside = x + 2 < margin || x >= margin + width + 2 || y + 2 < margin || y >= margin + height + 2;
        if (outside && pixel[3] > 8) result.outsidePainted++;
        if (!inside) continue;
        result.inside++;
        if (pixel[3] > 245) result.opaque++;
        if (pixel[0] > 170 && pixel[1] < 100 && pixel[2] < 100) result.red++;
        if (pixel[2] > 170 && pixel[0] < 100 && pixel[1] < 120) result.blue++;
        if (pixel[1] > 150 && pixel[0] < 100 && pixel[2] < 100) result.green++;
        if (pixel[0] > 55 && pixel[2] > 55 && pixel[1] < 120) result.mixed++;
    }
    CGContextRelease(context);
    return result;
}

static double pixelFraction(NSUInteger part, NSUInteger total) { return total ? (double)part / total : 0; }

static BOOL slideGeometryCoversTile(CALayer *container, NSUInteger style, BOOL flipped) {
    CALayer *present = container.presentationLayer;
    CALayer *outgoing = namedLayer(present, @"outgoingArtwork");
    CALayer *incoming = namedLayer(present, @"incomingArtwork");
    if (!present || !outgoing || !incoming) return NO;
    CGRect bounds = present.bounds;
    CGRect oldPart = CGRectIntersection(bounds, outgoing.frame), newPart = CGRectIntersection(bounds, incoming.frame);
    if (CGRectIsNull(oldPart) || CGRectIsNull(newPart)) return NO;
    CGFloat area = CGRectGetWidth(bounds) * CGRectGetHeight(bounds);
    CGFloat oldArea = CGRectGetWidth(oldPart) * CGRectGetHeight(oldPart), newArea = CGRectGetWidth(newPart) * CGRectGetHeight(newPart);
    CGRect overlap = CGRectIntersection(oldPart, newPart);
    CGFloat overlapArea = CGRectIsNull(overlap) ? 0 : CGRectGetWidth(overlap) * CGRectGetHeight(overlap);
    BOOL coverage = fabs(oldArea + newArea - overlapArea - area) <= area * 0.015;
    BOOL bothMove = oldArea > area * 0.2 && oldArea < area * 0.8 && newArea > area * 0.2 && newArea < area * 0.8;
    BOOL direction = YES;
    if (style == 4) direction = CGRectGetMidX(outgoing.frame) < CGRectGetMidX(bounds) && CGRectGetMidX(incoming.frame) > CGRectGetMidX(bounds);
    if (style == 8) direction = CGRectGetMidX(outgoing.frame) > CGRectGetMidX(bounds) && CGRectGetMidX(incoming.frame) < CGRectGetMidX(bounds);
    CGFloat outgoingY = CGRectGetMidY(outgoing.frame) - CGRectGetMidY(bounds);
    CGFloat incomingY = CGRectGetMidY(incoming.frame) - CGRectGetMidY(bounds);
    if (style == 16) direction = (flipped ? outgoingY < 0 : outgoingY > 0) && outgoingY * incomingY < 0;
    if (style == 32) direction = (flipped ? outgoingY > 0 : outgoingY < 0) && outgoingY * incomingY < 0;
    return coverage && bothMove && direction;
}

static void testTransition(NSCollectionViewItem *item, NSImage *a, NSImage *b, NSUInteger style, NSString *name) {
    [(id)item displayImage:a withAnimation:0 delay:0]; pump(0.035);
    CFTimeInterval invoked = CACurrentMediaTime();
    [(id)item displayImage:b withAnimation:style delay:0.12];
    CALayer *container = overlay(item);
    check(container != nil && container.masksToBounds, [name stringByAppendingString:@": creates a clipped transition overlay"]);
    check(item.imageView.image == b, [name stringByAppendingString:@": keeps the new cover as the coherent base image"]);
    check(namedLayer(container, @"outgoingArtwork") != nil && namedLayer(container, @"incomingArtwork") != nil,
          [name stringByAppendingString:@": retains outgoing and incoming cover layers"]);
    CFTimeInterval start = firstAnimationStart(container);
    check(isfinite(start) && start >= invoked + 0.09 && start <= invoked + 0.17,
          [name stringByAppendingString:@": schedules the real animation after its requested stagger offset"]);
    pumpUntil(invoked + 0.05);
    PixelSample before = samplePixels(item);
    check(before.usedPresentation && pixelFraction(before.red, before.inside) > 0.94,
          [name stringByAppendingString:@": preserves the outgoing cover throughout the delay"]);
    if (style == 2) {
        pumpUntil(isfinite(start) ? start + 0.15 : invoked + 0.27);
        PixelSample firstQuarter = samplePixels(item);
        CALayer *present = container.presentationLayer;
        CALayer *outgoing = namedLayer(present, @"outgoingArtwork");
        printf("FLIP first-quarter m34=%.5f m11=%.3f m13=%.3f red=%.3f blue=%.3f\n", present.sublayerTransform.m34,
            outgoing.transform.m11, outgoing.transform.m13, pixelFraction(firstQuarter.red, firstQuarter.inside),
            pixelFraction(firstQuarter.blue, firstQuarter.inside));
        check(present.sublayerTransform.m34 < 0 && fabs(outgoing.transform.m11) > 0.1 && fabs(outgoing.transform.m11) < 0.95 &&
              outgoing.transform.m13 < -0.1,
              @"Flip rotates the real outgoing presentation layer in perspective during its first phase");
    }
    pumpUntil(isfinite(start) ? start + 0.3 : invoked + 0.42);
    PixelSample midpoint = samplePixels(item);
    printf("PIXELS style=%s samples=%lu opaque=%.3f red=%.3f blue=%.3f mixed=%.3f outside=%lu\n", name.UTF8String,
        (unsigned long)midpoint.inside, pixelFraction(midpoint.opaque, midpoint.inside), pixelFraction(midpoint.red, midpoint.inside),
        pixelFraction(midpoint.blue, midpoint.inside), pixelFraction(midpoint.mixed, midpoint.inside), (unsigned long)midpoint.outsidePainted);
    if (style != 2) {
        check(midpoint.usedPresentation && pixelFraction(midpoint.opaque, midpoint.inside) > 0.99,
              [name stringByAppendingString:@": presentation pixels keep the whole tile opaque at the midpoint"]);
        check(midpoint.outsidePainted == 0, [name stringByAppendingString:@": moving covers never paint outside the tile"]);
    } else {
        printf("LIMITATION Flip uses real presentation matrices for 3D geometry: renderInContext does not composite 3D transforms; visible compositor proof requires the separate live UI check.\n");
    }
    if (style >= 4) {
        check(pixelFraction(midpoint.red, midpoint.inside) > 0.2 && pixelFraction(midpoint.blue, midpoint.inside) > 0.2 &&
              pixelFraction(midpoint.red + midpoint.blue, midpoint.inside) > 0.98,
              [name stringByAppendingString:@": both actual cover colors share the midpoint without an empty strip"]);
        check(slideGeometryCoversTile(container, style, item.imageView.isFlipped), [name stringByAppendingString:@": both presentation layers move in the requested direction and meet across the complete tile"]);
    } else if (style == 1) {
        check(pixelFraction(midpoint.mixed, midpoint.inside) > 0.9,
              @"Fade blends outgoing and incoming image pixels at its midpoint");
    }
    if (style == 2) {
        pumpUntil(isfinite(start) ? start + 0.45 : invoked + 0.57);
        PixelSample lastQuarter = samplePixels(item);
        CALayer *incoming = namedLayer(container.presentationLayer, @"incomingArtwork");
        printf("FLIP last-quarter m11=%.3f m13=%.3f red=%.3f blue=%.3f\n", incoming.transform.m11, incoming.transform.m13,
            pixelFraction(lastQuarter.red, lastQuarter.inside), pixelFraction(lastQuarter.blue, lastQuarter.inside));
        check(fabs(incoming.transform.m11) > 0.1 && fabs(incoming.transform.m11) < 0.95 && fabs(incoming.transform.m13) > 0.1 &&
              incoming.transform.m13 > 0.1,
              @"Flip rotates the real incoming presentation layer toward its final position during its second phase");
    }
    pumpUntil(invoked + 0.91);
    PixelSample after = samplePixels(item);
    check(overlay(item) == nil && item.imageView.image == b && pixelFraction(after.blue, after.inside) > 0.94,
          [name stringByAppendingString:@": cleans up within 0.9 seconds and leaves the new cover fully visible"]);
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 4) { fprintf(stderr, "usage: artwork-transition-tests debug-saver fixtures isolated-settings\n"); return 2; }
        NSString *bundlePath = [NSString stringWithUTF8String:argv[1]], *fixtures = [NSString stringWithUTF8String:argv[2]], *settings = [NSString stringWithUTF8String:argv[3]];
        setenv("MUSAICFM_FIXTURE_IMAGES", fixtures.fileSystemRepresentation, 1);
        setenv("MUSAICFM_SETTINGS_ROOT", settings.fileSystemRepresentation, 1);
        [NSApplication sharedApplication]; [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSError *error;
        if (![[NSBundle bundleWithPath:bundlePath] loadAndReturnError:&error]) { fprintf(stderr, "%s\n", error.localizedDescription.UTF8String); return 3; }
        Class preferencesClass = NSClassFromString(@"Preferences");
        Class itemClass = NSClassFromString(@"MusaicItem"), viewClass = NSClassFromString(@"MusaicFMView");
        if (![[preferencesClass testDirectory] isEqual:settings]) { fprintf(stderr, "Refusing non-isolated or Release preferences.\n"); return 4; }
        Method display = class_getInstanceMethod(itemClass, @selector(displayImage:withAnimation:delay:));
        Method cancel = class_getInstanceMethod(itemClass, @selector(cancelArtworkTransition));
        if (!display || !cancel) { fprintf(stderr, "Rebuild Debug saver with the transition primitive.\n"); return 5; }
        Method motion = class_getInstanceMethod(NSWorkspace.class, @selector(accessibilityDisplayShouldReduceMotion));
        IMP oldMotion = method_setImplementation(motion, (IMP)reducedMotion);
        NSView *canvas = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 320, 320)]; canvas.wantsLayer = YES;
        NSWindow *window = [[NSWindow alloc] initWithContentRect:canvas.bounds styleMask:NSWindowStyleMaskTitled
            backing:NSBackingStoreBuffered defer:NO];
        window.title = @"MusaicFM transition pixel fixtures"; window.contentView = canvas;
        NSCollectionViewItem *item = [itemClass new]; item.view.frame = NSMakeRect(60, 60, 200, 200);
        [canvas addSubview:item.view]; [item.view layoutSubtreeIfNeeded]; [window makeKeyAndOrderFront:nil];
        pump(0.15);
        NSImage *a = solidImage(230, 25, 25), *b = solidImage(25, 45, 230), *c = solidImage(25, 205, 30);
        NSArray<NSNumber *> *styles = @[@1, @2, @4, @8, @16, @32];
        NSArray<NSString *> *names = @[@"Fade", @"Flip", @"Slide Left", @"Slide Right", @"Slide Up", @"Slide Down"];
        for (NSUInteger index = 0; index < styles.count; index++) testTransition(item, a, b, styles[index].unsignedIntegerValue, names[index]);

        [(id)item displayImage:a withAnimation:0 delay:0];
        CFTimeInterval oldStart = CACurrentMediaTime();
        [(id)item displayImage:b withAnimation:2 delay:0.2]; pump(0.18);
        [(id)item cancelArtworkTransition];
        check(overlay(item) == nil && item.imageView.image == b, @"Cancelling a delayed transition removes its overlay and retains the new base cover");
        [(id)item displayImage:c withAnimation:4 delay:0.25];
        pumpUntil(oldStart + 0.86);
        check(overlay(item) != nil && item.imageView.image == c, @"A cancelled transition's late cleanup cannot remove a newer active transition");
        pump(0.22);
        check(overlay(item) == nil && item.imageView.image == c, @"The replacement transition completes and cleans up normally");
        [(id)item displayImage:a withAnimation:32 delay:0.2]; [(id)item prepareForReuse];
        check(overlay(item) == nil && item.imageView.image != nil && item.imageView.image != a,
              @"Cell reuse removes transition overlays and restores its placeholder coherently");
        pump(0.91);
        check(overlay(item) == nil && item.imageView.image != a, @"Reuse rejects delayed work from the old cover transition");
        forceReducedMotion = YES;
        [(id)item displayImage:a withAnimation:0 delay:0]; [(id)item displayImage:b withAnimation:2 delay:0.25];
        check(overlay(item) == nil && item.imageView.image == b && !item.imageView.layer.animationKeys.count,
              @"Reduce Motion updates the image instantly with no overlay, offset, or animation");
        forceReducedMotion = NO;
        [window orderOut:nil];

        id preferences = [preferencesClass preferences];
        ScreenSaverView *view = [[viewClass alloc] initWithFrame:NSMakeRect(0, 0, 1200, 720) isPreview:YES];
        NSWindow *wallWindow = [[NSWindow alloc] initWithContentRect:view.bounds styleMask:NSWindowStyleMaskTitled
            backing:NSBackingStoreBuffered defer:NO];
        wallWindow.title = @"MusaicFM staggered batch fixtures"; wallWindow.contentView = view;
        [wallWindow makeKeyAndOrderFront:nil]; [view startAnimation]; pump(0.95);
        NSTimer *timer = [view valueForKey:@"timer"]; timer.fireDate = NSDate.distantFuture;
        [preferences setValue:@5 forKey:@"artworkChangesMinimum"]; [preferences setValue:@5 forKey:@"artworkChangesMaximum"];
        Method random = class_getInstanceMethod(viewClass, @selector(animationRandomValueBelow:));
        IMP oldRandom = method_setImplementation(random, (IMP)deterministicRandom);
        originalDisplay = method_setImplementation(display, (IMP)recordDisplay);
        for (NSNumber *style in styles) {
            [preferences setValue:style forKey:@"artworkTransitionStyles"];
            displayRecords = [NSMutableArray new]; recordingDisplay = YES; [timer fire]; recordingDisplay = NO;
            BOOL fixed = displayRecords.count == 5, bounded = YES, realStarts = YES;
            NSMutableSet *delays = [NSMutableSet new], *starts = [NSMutableSet new];
            for (NSDictionary *record in displayRecords) {
                fixed &= [record[@"style"] isEqual:style];
                double delay = [record[@"delay"] doubleValue], start = [record[@"start"] doubleValue], called = [record[@"calledAt"] doubleValue];
                bounded &= isfinite(delay) && delay >= 0 && delay <= 0.25;
                realStarts &= isfinite(start) && start >= called + delay - 0.025 && start <= called + delay + 0.04;
                [delays addObject:record[@"delay"]]; [starts addObject:record[@"start"]];
            }
            check(fixed, [NSString stringWithFormat:@"A fixed style mask %@ applies that style to all five changed tiles", style]);
            check(bounded && delays.count == 5 && realStarts && starts.count == 5,
                  @"The real five-tile batch has distinct animation starts within the bounded stagger window");
            pump(0.91);
        }
        NSUInteger allowed = 1 | 4 | 16;
        [preferences setValue:@(allowed) forKey:@"artworkTransitionStyles"];
        NSMutableSet *observedStyles = [NSMutableSet new];
        for (NSUInteger pass = 0; pass < 2; pass++) {
            upperRandom = pass != 0;
            displayRecords = [NSMutableArray new]; recordingDisplay = YES; [timer fire]; recordingDisplay = NO;
            BOOL allAllowed = displayRecords.count == 5;
            for (NSDictionary *record in displayRecords) {
                NSUInteger style = [record[@"style"] unsignedIntegerValue];
                allAllowed &= style && !(style & (style - 1)) && (style & allowed);
                [observedStyles addObject:@(style)];
            }
            check(allAllowed, @"Random transition selection uses only enabled single styles");
            pump(0.91);
        }
        check(observedStyles.count > 1, @"Different deterministic random inputs select different enabled transition styles");
        [preferences setValue:@10 forKey:@"artworkChangesMinimum"]; [preferences setValue:@10 forKey:@"artworkChangesMaximum"];
        [preferences setValue:@4 forKey:@"artworkTransitionStyles"];
        displayRecords = [NSMutableArray new]; recordingDisplay = YES; [timer fire]; recordingDisplay = NO;
        NSMutableSet *tenDelays = [NSMutableSet new];
        BOOL tenBounded = displayRecords.count == 10;
        for (NSDictionary *record in displayRecords) {
            double delay = [record[@"delay"] doubleValue];
            tenBounded &= isfinite(delay) && delay >= 0 && delay <= 0.25;
            [tenDelays addObject:record[@"delay"]];
        }
        check(tenBounded && tenDelays.count == 10, @"A full ten-tile batch also gives every changed tile a distinct bounded stagger offset");
        BOOL allCancelled = displayRecords.count == 10;
        [view stopAnimation];
        for (NSDictionary *record in displayRecords) allCancelled &= overlay(record[@"item"]) == nil &&
            ((NSCollectionViewItem *)record[@"item"]).imageView.image == record[@"image"];
        check(allCancelled && !timer.valid, @"Stopping a ten-tile batch removes every overlay and retains coherent new covers");
        [view startAnimation]; timer = [view valueForKey:@"timer"]; timer.fireDate = NSDate.distantFuture;
        [view layoutSubtreeIfNeeded]; [[view valueForKey:@"collectionView"] layoutSubtreeIfNeeded]; pump(0.08);
        forceReducedMotion = YES;
        displayRecords = [NSMutableArray new]; recordingDisplay = YES; [timer fire]; recordingDisplay = NO;
        BOOL instant = displayRecords.count > 0;
        for (NSDictionary *record in displayRecords) instant &= [record[@"delay"] doubleValue] == 0 && overlay(record[@"item"]) == nil;
        check(instant, @"A reduced-motion batch has no stagger offset or transition overlays");
        forceReducedMotion = NO;
        [view stopAnimation]; [wallWindow orderOut:nil];
        method_setImplementation(display, originalDisplay); method_setImplementation(random, oldRandom); method_setImplementation(motion, oldMotion);
        printf("\nArtwork transition assertions: %lu; failures: %lu\n", (unsigned long)assertions, (unsigned long)failures);
        return failures ? 1 : 0;
    }
}
