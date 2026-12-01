// Independent persistence/freshness review against real Preferences. The runner
// sets DEBUG's private settings root; forbidden API stubs prevent personal
// Keychain/defaults access even if routing regresses. All artwork is synthetic.
#import <Foundation/Foundation.h>
#import <ScreenSaver/ScreenSaver.h>
#import <Security/Security.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
#import <objc/runtime.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <math.h>
#import "Preferences.h"
#import "Artwork.h"
#import "AppleMusicArtworkStore.h"

static NSUInteger assertions, failures;
static void Check(BOOL condition, NSString *message) {
    assertions++;
    if (!condition) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); }
}
static void Forbidden(const char *name) { fprintf(stderr, "FAIL: forbidden personal-storage API %s\n", name); exit(2); }
OSStatus SecItemAdd(CFDictionaryRef query, CFTypeRef *result) { Forbidden("SecItemAdd"); return errSecNotAvailable; }
OSStatus SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributes) { Forbidden("SecItemUpdate"); return errSecNotAvailable; }
OSStatus SecItemDelete(CFDictionaryRef query) { Forbidden("SecItemDelete"); return errSecNotAvailable; }
OSStatus SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) { Forbidden("SecItemCopyMatching"); return errSecNotAvailable; }
static id ForbiddenDefaults(id self, SEL selector, NSString *module) { Forbidden("ScreenSaverDefaults"); return nil; }

@interface Preferences (ReviewStorageAccess)
+ (BOOL)writePrivateData:(NSData *)data name:(NSString *)name error:(NSError **)error;
@end
static NSString *Root(void) { return NSProcessInfo.processInfo.environment[@"MUSAICFM_SETTINGS_ROOT"]; }
static NSString *Path(NSString *name) { return [Root() stringByAppendingPathComponent:name]; }
static NSData *Raw(NSString *name) { return [NSData dataWithContentsOfFile:Path(name)]; }

typedef NS_ENUM(NSUInteger, FaultMode) { NoFault, FailSnapshotOnce, FailSnapshotAndArchiveRestore };
static FaultMode faultMode;
static BOOL snapshotFailureInjected, archiveRestoreAttempted, lateFailureObserved;
static NSUInteger archiveWrites;
static BOOL (*realWrite)(id, SEL, NSData *, NSString *, NSError **);
static const NSInteger SnapshotFailureCode = 4301, RestoreFailureCode = 4302;
static NSError *InjectedError(NSInteger code, NSString *description) {
    return [NSError errorWithDomain:@"MusaicFM.SourceCacheReview" code:code userInfo:@{NSLocalizedDescriptionKey: description}];
}
static BOOL InterceptWrite(id self, SEL selector, NSData *data, NSString *name, NSError **error) {
    if (faultMode != NoFault && [name isEqual:@"settings.plist"] && !snapshotFailureInjected) {
        snapshotFailureInjected = YES;
        lateFailureObserved = archiveWrites > 0 && Raw(@"legacy-settings.archive").length > 0;
        if (error) *error = InjectedError(SnapshotFailureCode, @"Fixture snapshot write failed");
        return NO;
    }
    if (faultMode == FailSnapshotAndArchiveRestore && snapshotFailureInjected && [name isEqual:@"legacy-settings.archive"]) {
        archiveRestoreAttempted = YES;
        if (error) *error = InjectedError(RestoreFailureCode, @"Fixture archive restore failed");
        return NO;
    }
    BOOL success = realWrite(self, selector, data, name, error);
    if (success && [name isEqual:@"legacy-settings.archive"]) archiveWrites++;
    return success;
}
static void Arm(FaultMode mode) {
    faultMode = mode; snapshotFailureInjected = NO; archiveRestoreAttempted = NO;
    lateFailureObserved = NO; archiveWrites = 0;
}
static void ResetRoot(void) {
    Arm(NoFault);
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:Root() error:nil]) {
        NSError *error;
        Check([NSFileManager.defaultManager removeItemAtPath:Path(name) error:&error], @"fixture resets only its private settings contents");
    }
}
static Preferences *Fixture(void) {
    Preferences *preferences = [Preferences new];
    preferences.mode = PreferencesModeLastFmUser;
    preferences.lastfmUser = @"source-cache-review-user";
    preferences.lastfmWeekly = 0;
    return preferences;
}
static Artwork *WebArtwork(NSString *identity) {
    Artwork *artwork = [Artwork new];
    artwork.album = [@"Synthetic album " stringByAppendingString:identity];
    artwork.artist = @"Synthetic artist";
    artwork.artworkUrl = [NSURL URLWithString:[NSString stringWithFormat:@"https://images.invalid/%@.jpg", identity]];
    artwork.url = [NSURL URLWithString:[NSString stringWithFormat:@"https://albums.invalid/%@", identity]];
    return artwork;
}
static BOOL SameDate(NSDate *first, NSDate *second) {
    return first && second && fabs([first timeIntervalSinceDate:second]) < 0.001;
}
static void Baseline(Preferences *preferences, NSDate *date) {
    NSError *error;
    Check([preferences saveRefreshedArtworks:@[WebArtwork(@"old")] forSourceIdentifier:preferences.selectedSourceIdentifier atDate:date error:&error] && error == nil,
          @"baseline source cache reaches both real on-disk stores");
}
static void AssertOldCache(Preferences *preferences, NSString *source, NSDate *date, NSString *context) {
    NSArray *cached = [preferences cachedArtworkForSourceIdentifier:source];
    Check(cached.count == 1 && [((Artwork *)cached.firstObject).artworkUrl.absoluteString isEqual:@"https://images.invalid/old.jpg"], [context stringByAppendingString:@" retains old cached artwork"]);
    Check(SameDate([preferences artworkLastSuccessForSourceIdentifier:source], date), [context stringByAppendingString:@" retains the old provider-success time"]);
    Check([preferences.artworkSourceIdentifier isEqual:source] && preferences.artworks.count == 1 && [((Artwork *)preferences.artworks.firstObject).artworkUrl.absoluteString isEqual:@"https://images.invalid/old.jpg"], [context stringByAppendingString:@" retains the selected artwork and owner"]);
}

static void TestLateFailureRestoresDisk(void) {
    ResetRoot();
    Preferences *preferences = Fixture();
    NSString *source = preferences.selectedSourceIdentifier;
    NSDate *oldDate = [NSDate dateWithTimeIntervalSinceNow:-300];
    Baseline(preferences, oldDate);
    NSData *oldArchive = Raw(@"legacy-settings.archive"), *oldSnapshot = Raw(@"settings.plist");
    Check(oldArchive.length > 0 && oldSnapshot.length > 0, @"baseline archive and snapshot bytes exist");
    Arm(FailSnapshotOnce);
    NSError *error;
    BOOL saved = [preferences saveRefreshedArtworks:@[WebArtwork(@"new")] forSourceIdentifier:source atDate:NSDate.date error:&error];
    Check(!saved && error != nil && snapshotFailureInjected && lateFailureObserved, @"snapshot failure happens after a successful helper-archive write");
    Check([Raw(@"legacy-settings.archive") isEqual:oldArchive], @"late failure restores helper archive byte for byte");
    Check([Raw(@"settings.plist") isEqual:oldSnapshot], @"late failure preserves shared snapshot byte for byte");
    AssertOldCache(preferences, source, oldDate, @"memory after rollback");
    Arm(NoFault);
    Preferences *reloaded = [Preferences new]; [reloaded reload];
    AssertOldCache(reloaded, source, oldDate, @"disk reload after rollback");
    Check([reloaded freshArtworkForSourceIdentifier:source now:[oldDate dateByAddingTimeInterval:901]] == nil, @"failed refresh cannot make the old disk cache newly fresh");
}

static void TestInitialFailureRemovesPartialStores(void) {
    ResetRoot();
    Preferences *preferences = Fixture();
    NSString *source = preferences.selectedSourceIdentifier;
    Arm(FailSnapshotOnce);
    NSError *error;
    BOOL saved = [preferences saveRefreshedArtworks:@[WebArtwork(@"first")] forSourceIdentifier:source atDate:NSDate.date error:&error];
    Check(!saved && error != nil && snapshotFailureInjected && lateFailureObserved, @"initial snapshot failure occurs after creating a helper archive");
    Check(Raw(@"legacy-settings.archive") == nil && Raw(@"settings.plist") == nil, @"initial failed refresh removes its newly created partial settings stores");
    Check(preferences.artworks.count == 0 && preferences.artworkSourceIdentifier == nil && [preferences artworkLastSuccessForSourceIdentifier:source] == nil, @"initial failed refresh restores the empty in-memory state");
    Arm(NoFault);
    Preferences *reloaded = [Preferences new]; [reloaded reload];
    Check(reloaded.artworks.count == 0 && reloaded.artworkSourceIdentifier == nil && [reloaded cachedArtworkForSourceIdentifier:source] == nil, @"initial failed refresh cannot reappear after reload");
}

static void TestRestoreFailureIsReported(void) {
    ResetRoot();
    Preferences *preferences = Fixture();
    NSString *source = preferences.selectedSourceIdentifier;
    NSDate *oldDate = [NSDate dateWithTimeIntervalSinceNow:-300];
    Baseline(preferences, oldDate);
    NSData *oldArchive = Raw(@"legacy-settings.archive"), *oldSnapshot = Raw(@"settings.plist");
    Arm(FailSnapshotAndArchiveRestore);
    NSError *error;
    BOOL saved = [preferences saveRefreshedArtworks:@[WebArtwork(@"not-restored")] forSourceIdentifier:source atDate:NSDate.date error:&error];
    Check(!saved && lateFailureObserved && archiveRestoreAttempted, @"fixture reaches a genuine archive-rollback write failure");
    Check(error != nil && error.code == RestoreFailureCode && [error.domain isEqual:@"MusaicFM.SourceCacheReview"], @"failed rollback reports its restoration failure instead of claiming prior settings were preserved");
    Check(preferences.lastPersistenceError.code == RestoreFailureCode, @"persistent error state identifies failed restoration");
    Check(![Raw(@"legacy-settings.archive") isEqual:oldArchive] && [Raw(@"settings.plist") isEqual:oldSnapshot], @"fixture confirms rollback failure leaves a detectable disk mismatch");
    AssertOldCache(preferences, source, oldDate, @"memory despite failed disk restoration");
    Arm(NoFault);
}

static void TestHitAndSettingsSaveDoNotWarmProviderTime(void) {
    ResetRoot();
    Preferences *preferences = Fixture();
    NSString *source = preferences.selectedSourceIdentifier;
    NSDate *date = [NSDate dateWithTimeIntervalSinceNow:-600];
    Baseline(preferences, date);
    Check([preferences freshArtworkForSourceIdentifier:source now:NSDate.date].count == 1, @"a ten-minute provider result is initially fresh");
    Check([preferences cachedArtworkForSourceIdentifier:source].count == 1, @"cache hit returns prior artwork");
    preferences.rows = 7; preferences.delays = 3;
    NSError *error;
    Check([preferences save:&error] && error == nil, @"ordinary row and delay edits save without a provider refresh");
    Check(SameDate([preferences artworkLastSuccessForSourceIdentifier:source], date), @"cache hit and settings save do not alter provider success time");
    Preferences *reloaded = [Preferences new]; [reloaded reload];
    Check(SameDate([reloaded artworkLastSuccessForSourceIdentifier:source], date), @"unchanged provider success time survives reload");
    Check([reloaded freshArtworkForSourceIdentifier:source now:[date dateByAddingTimeInterval:901]] == nil, @"settings save cannot extend the fifteen-minute freshness window");
}

static void TestFutureProviderTimeRejected(void) {
    ResetRoot();
    Preferences *preferences = Fixture();
    NSString *source = preferences.selectedSourceIdentifier;
    NSDate *future = [NSDate dateWithTimeIntervalSinceNow:3600];
    [preferences noteArtworkSuccess:@[WebArtwork(@"future")] forSourceIdentifier:source atDate:future];
    Check([preferences artworkLastSuccessForSourceIdentifier:source] == nil && [preferences freshArtworkForSourceIdentifier:source now:NSDate.date] == nil, @"a future provider-success time is not accepted as fresh");
    // Simulate a persisted future timestamp rather than relying only on the
    // public insertion guard; secure decoding and pruning must reject it too.
    [preferences setValue:[@{source: @{@"artworks": @[WebArtwork(@"future")], @"fetchedAt": future, @"lastAccess": future}} mutableCopy] forKey:@"sourceArtworkCache"];
    NSError *error;
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:preferences requiringSecureCoding:YES error:&error];
    Check(archive != nil && [Preferences writePrivateData:archive name:@"legacy-settings.archive" error:&error], @"fixture writes an isolated archive with a future timestamp");
    Preferences *reloaded = [Preferences new]; [reloaded reload];
    Check([reloaded artworkLastSuccessForSourceIdentifier:source] == nil && [reloaded freshArtworkForSourceIdentifier:source now:NSDate.date] == nil, @"future fetchedAt is rejected when loading persisted cache history");
}

static void TestNonfiniteProviderTimeRejected(void) {
    ResetRoot();
    NSDate *invalidDate;
    @try { invalidDate = [NSDate dateWithTimeIntervalSince1970:NAN]; }
    @catch (NSException *exception) { return; }
    if (!invalidDate || isfinite(invalidDate.timeIntervalSince1970)) return;
    Preferences *preferences = Fixture();
    NSString *source = preferences.selectedSourceIdentifier;
    [preferences noteArtworkSuccess:@[WebArtwork(@"nonfinite")] forSourceIdentifier:source atDate:invalidDate];
    Check([preferences artworkLastSuccessForSourceIdentifier:source] == nil, @"a constructible nonfinite provider timestamp is rejected");
    Check([preferences freshArtworkForSourceIdentifier:source now:NSDate.date] == nil, @"a NaN provider timestamp cannot bypass freshness comparisons");
    BOOL saved = NO;
    @try { saved = [preferences save:nil]; }
    @catch (NSException *exception) { }
    Check(!saved || [preferences artworkLastSuccessForSourceIdentifier:source] == nil, @"saving settings cannot persist a nonfinite source-cache timestamp");
    Preferences *reloaded = [Preferences new]; [reloaded reload];
    NSDate *loadedDate = [reloaded artworkLastSuccessForSourceIdentifier:source];
    Check((loadedDate == nil || isfinite(loadedDate.timeIntervalSince1970)) && [reloaded freshArtworkForSourceIdentifier:source now:NSDate.date] == nil,
          @"a nonfinite source-cache timestamp cannot become fresh after reload");
}

static NSData *SyntheticImage(void) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(NULL, 32, 32, 8, 0, space, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(space);
    if (!context) return nil;
    CGContextSetRGBFillColor(context, 0.2, 0.5, 0.8, 1); CGContextFillRect(context, CGRectMake(0, 0, 32, 32));
    CGImageRef image = CGBitmapContextCreateImage(context);
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, CFSTR("public.png"), 1, NULL);
    if (image && destination) CGImageDestinationAddImage(destination, image, NULL);
    BOOL valid = destination && CGImageDestinationFinalize(destination);
    if (destination) CFRelease(destination); if (image) CGImageRelease(image); CGContextRelease(context);
    return valid ? data : nil;
}
static void ReplacePrivateBytes(NSURL *url, NSData *bytes) {
    int descriptor = open(url.fileSystemRepresentation, O_WRONLY | O_TRUNC | O_NOFOLLOW, 0600);
    Check(descriptor >= 0, @"fixture opens only its existing private artwork file");
    if (descriptor < 0) return;
    Check(write(descriptor, bytes.bytes, bytes.length) == (ssize_t)bytes.length && fchmod(descriptor, 0600) == 0, @"fixture replaces bytes while preserving safe file metadata");
    close(descriptor);
}
static void TestMissingAndTamperedLocalFileAreNotFresh(void) {
    ResetRoot();
    Preferences *preferences = Fixture();
    preferences.mode = PreferencesModeAppleMusicLibrary; preferences.appleMusicLibraryID = @"review-library";
    NSString *source = preferences.selectedSourceIdentifier;
    AppleMusicArtworkStore *store = [AppleMusicArtworkStore new];
    NSError *error;
    NSURL *url = [store storeArtworkData:SyntheticImage() error:&error];
    Check(url != nil && error == nil, @"synthetic local artwork is normalized and content addressed by the real store");
    if (!url) return;
    Artwork *artwork = [Artwork new]; artwork.artworkUrl = url; artwork.album = @"Local synthetic album"; artwork.artist = @"Synthetic artist";
    Check([preferences saveRefreshedArtworks:@[artwork] forSourceIdentifier:source atDate:NSDate.date error:&error], @"real normalized local artwork enters the persisted source cache");
    Check([preferences freshArtworkForSourceIdentifier:source now:NSDate.date].count == 1, @"valid local JPEG is fresh before tampering");
    ReplacePrivateBytes(url, [@"same-path corrupt bytes" dataUsingEncoding:NSUTF8StringEncoding]);
    Check([preferences freshArtworkForSourceIdentifier:source now:NSDate.date] == nil, @"same-path tampered artwork is not treated as a fresh cache hit");
    Preferences *reloaded = [Preferences new]; [reloaded reload];
    Check([reloaded freshArtworkForSourceIdentifier:source now:NSDate.date] == nil, @"tampered artwork remains unusable after loading persisted cache history");
    Check(unlink(url.fileSystemRepresentation) == 0, @"fixture removes only its synthetic artwork file");
    Check([reloaded freshArtworkForSourceIdentifier:source now:NSDate.date] == nil, @"missing local artwork is not a fresh cache hit");
}

int main(void) {
    @autoreleasepool {
        NSString *root = Root();
        struct stat info;
        if (!root.isAbsolutePath || lstat(root.fileSystemRepresentation, &info) != 0 || !S_ISDIR(info.st_mode) || info.st_uid != geteuid() || (info.st_mode & 0077)) {
            fputs("FAIL: private DEBUG settings root is required\n", stderr); return 2;
        }
        NSString *actualRoot = Preferences.sharedSnapshotURL.URLByDeletingLastPathComponent.path;
        struct stat actualInfo;
        if (lstat(actualRoot.fileSystemRepresentation, &actualInfo) != 0 || actualInfo.st_dev != info.st_dev || actualInfo.st_ino != info.st_ino || Preferences.isScreenSaverHost) {
            fprintf(stderr, "FAIL: isolated helper routing is required (host=%d, expected=%s, actual=%s)\n", Preferences.isScreenSaverHost, root.UTF8String, actualRoot.UTF8String); return 2;
        }
        Method defaults = class_getClassMethod(ScreenSaverDefaults.class, @selector(defaultsForModuleWithName:));
        method_setImplementation(defaults, (IMP)ForbiddenDefaults);
        Method writer = class_getClassMethod(Preferences.class, @selector(writePrivateData:name:error:));
        if (!writer) { fputs("FAIL: real settings writer could not be inspected\n", stderr); return 2; }
        realWrite = (void *)method_getImplementation(writer);
        method_setImplementation(writer, (IMP)InterceptWrite);
        TestLateFailureRestoresDisk();
        TestInitialFailureRemovesPartialStores();
        TestRestoreFailureIsReported();
        TestHitAndSettingsSaveDoNotWarmProviderTime();
        TestFutureProviderTimeRejected();
        TestNonfiniteProviderTimeRejected();
        TestMissingAndTamperedLocalFileAreNotFresh();
        method_setImplementation(writer, (IMP)realWrite);
        printf("Source cache independent review: %lu assertions, %lu failures\n", (unsigned long)assertions, (unsigned long)failures);
    }
    return failures ? 1 : 0;
}
