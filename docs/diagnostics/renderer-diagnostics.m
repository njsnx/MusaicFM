#import <AppKit/AppKit.h>
#import <ScreenSaver/ScreenSaver.h>
#import <objc/runtime.h>

// Loads unchanged compiled code in this diagnostic process only. Provider fetching,
// image loading and collection reload side effects are replaced before construction.
// It neither installs the saver nor reads/writes the user's MusaicFM settings.
@interface NSObject (Diagnostics)
- (id)initWithFrame:(NSRect)frame isPreview:(BOOL)preview;
- (void)prepareData:(NSArray *)items;
@end

static id fixturePreferences;
static NSInteger reloads;
static id preferencesFixture(id self, SEL cmd) { return fixturePreferences; }
static void ignoreFetch(id self, SEL cmd) {}
static void ignoreConfigure(id self, SEL cmd, id item, id url, NSInteger type) {}
static void countReload(id self, SEL cmd) { reloads++; }

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        if (argc != 2) return 2;
        [NSApplication sharedApplication];
        NSError *error;
        NSBundle *bundle = [NSBundle bundleWithPath:[NSString stringWithUTF8String:argv[1]]];
        if (![bundle loadAndReturnError:&error]) {
            NSLog(@"Bundle load failed: %@", error);
            return 3;
        }
        Class prefsClass = NSClassFromString(@"Preferences");
        Class viewClass = NSClassFromString(@"MusaicFMView");
        Class artworkClass = NSClassFromString(@"Artwork");
        fixturePreferences = [prefsClass new];
        method_setImplementation(class_getClassMethod(prefsClass, @selector(preferences)), (IMP)preferencesFixture);
        method_setImplementation(class_getInstanceMethod(viewClass, @selector(fetchData)), (IMP)ignoreFetch);
        method_setImplementation(class_getInstanceMethod(viewClass, @selector(configure:forUrl:andType:)), (IMP)ignoreConfigure);
        method_setImplementation(class_getInstanceMethod(NSCollectionView.class, @selector(reloadData)), (IMP)countReload);

        NSView *view = [[viewClass alloc] initWithFrame:NSMakeRect(0, 0, 640, 360) isPreview:YES];
        NSMutableArray *artworks = [NSMutableArray new];
        for (NSInteger i = 0; i < 100; i++) {
            id artwork = [artworkClass new];
            [artwork setValue:[NSURL URLWithString:[NSString stringWithFormat:@"https://example.invalid/%ld.jpg", (long)i]] forKey:@"artworkUrl"];
            [artworks addObject:artwork];
        }
        [(id)view prepareData:artworks];
        // First settle the layout, then repeat it without changing the bounds.
        [view layout];
        NSInteger baselineReloads = reloads;
        NSInteger assignmentChanges = 0;
        for (NSInteger i = 0; i < 10; i++) {
            NSArray *before = [view valueForKey:@"currentItems"];
            [view layout];
            if (![before isEqualToArray:[view valueForKey:@"currentItems"]]) assignmentChanges++;
        }
        printf("unchanged_bounds_layout_calls=10\ncollection_reload_calls=%ld\nartwork_assignment_changes=%ld\n", (long)(reloads - baselineReloads), (long)assignmentChanges);
        printf("provider_requests=disabled\nimage_requests=disabled\nsettings_storage=fixture_only\n");
    }
    return 0;
}
