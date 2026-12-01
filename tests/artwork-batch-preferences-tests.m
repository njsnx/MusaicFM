// Exercise the real preference model without opening a window or reaching any
// user defaults, Keychain item, Music library, or network service.
#import <Foundation/Foundation.h>
#import <ScreenSaver/ScreenSaver.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <sys/stat.h>
#import <unistd.h>
#import "Preferences.h"

static NSUInteger assertions;
static NSString *executablePath;

#define CHECK(condition, ...) do { assertions++; if (!(condition)) { \
    fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, \
        [[NSString stringWithFormat:__VA_ARGS__] UTF8String]); exit(1); } } while (0)

static void Forbidden(NSString *name) {
    fprintf(stderr, "FAIL attempted real user-store API: %s\n", name.UTF8String);
    exit(1);
}
OSStatus SecItemAdd(CFDictionaryRef attrs, CFTypeRef *result) { Forbidden(@"SecItemAdd"); return errSecNotAvailable; }
OSStatus SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attrs) { Forbidden(@"SecItemUpdate"); return errSecNotAvailable; }
OSStatus SecItemDelete(CFDictionaryRef query) { Forbidden(@"SecItemDelete"); return errSecNotAvailable; }
OSStatus SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) { Forbidden(@"SecItemCopyMatching"); return errSecNotAvailable; }
static id ForbiddenDefaults(id object, SEL selector, NSString *module) { Forbidden(@"ScreenSaverDefaults"); return nil; }

static NSString *Root(void) { return NSProcessInfo.processInfo.environment[@"MUSAICFM_SETTINGS_ROOT"]; }
static NSString *Path(NSString *name) { return [Root() stringByAppendingPathComponent:name]; }
static void UseHost(BOOL host) {
    if (host) setenv("MUSAICFM_READ_SHARED_SNAPSHOT", "1", 1);
    else unsetenv("MUSAICFM_READ_SHARED_SNAPSHOT");
}
static void UseRoot(NSString *path, BOOL host) {
    setenv("MUSAICFM_SETTINGS_ROOT", path.fileSystemRepresentation, 1);
    UseHost(host);
}
static void InstallTripwires(void) {
    CHECK(Root().isAbsolutePath, @"test root must be an explicit absolute directory");
    Method defaults = class_getClassMethod(ScreenSaverDefaults.class, @selector(defaultsForModuleWithName:));
    CHECK(defaults != NULL, @"ScreenSaverDefaults tripwire exists");
    method_setImplementation(defaults, (IMP)ForbiddenDefaults);
}
static void Save(Preferences *prefs) {
    NSError *error = nil;
    CHECK([prefs save:&error] && error == nil, @"save isolated preferences: %@", error);
}
static NSDictionary *ReadSnapshot(void) {
    NSData *data = [NSData dataWithContentsOfFile:Path(@"settings.plist")];
    id snapshot = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil] : nil;
    CHECK([snapshot isKindOfClass:NSDictionary.class], @"read actual shared snapshot");
    return snapshot;
}
static void WritePrivate(NSData *data, NSString *name) {
    CHECK(data != nil && [data writeToFile:Path(name) atomically:YES], @"write isolated fixture %@", name);
    CHECK(chmod(Path(name).fileSystemRepresentation, 0600) == 0, @"set private fixture permissions");
}
static void WriteSnapshot(NSDictionary *snapshot) {
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:snapshot format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    CHECK(data != nil && error == nil, @"encode snapshot fixture: %@", error);
    WritePrivate(data, @"settings.plist");
}
static void Counts(Preferences *prefs, NSInteger minimum, NSInteger maximum, NSString *reason) {
    CHECK(prefs.artworkChangesMinimum == minimum && prefs.artworkChangesMaximum == maximum,
          @"%@ (got %ld–%ld; expected %ld–%ld)", reason, (long)prefs.artworkChangesMinimum,
          (long)prefs.artworkChangesMaximum, (long)minimum, (long)maximum);
}

static void TestDefaultsAndValidation(void) {
    Counts([Preferences new], 5, 10, @"new settings use the requested 5–10 range");
    NSArray<NSArray<NSNumber *> *> *cases = @[
        @[@(-100), @(-20), @1, @1], @[@0, @50, @1, @50],
        @[@15, @3, @15, @15], @[@1, @100, @1, @50],
        @[@(NSIntegerMax), @(NSIntegerMin), @50, @50],
        @[@7, @9, @7, @9], @[@50, @50, @50, @50]
    ];
    for (NSArray<NSNumber *> *values in cases) {
        Preferences *prefs = [Preferences new];
        prefs.artworkChangesMinimum = values[0].integerValue;
        prefs.artworkChangesMaximum = values[1].integerValue;
        [prefs validate];
        Counts(prefs, values[2].integerValue, values[3].integerValue, @"invalid/extreme ranges normalize safely");
    }
    for (NSUInteger mode = 0; mode <= PreferencesModeAppleMusicRecentlyPlayed; mode++) {
        if (mode == PreferencesModeSpotifyArtists) continue;
        Preferences *prefs = [Preferences new]; prefs.mode = mode;
        prefs.lastfmUser = @"fixture-user"; prefs.lastfmTag = @"fixture-tag";
        prefs.appleMusicPlaylistID = @"FIXTURE-PLAYLIST"; prefs.appleMusicLibraryID = @"FIXTURE-LIBRARY";
        NSString *source = prefs.selectedSourceIdentifier;
        prefs.artworkChangesMinimum = 12; prefs.artworkChangesMaximum = 30; [prefs validate];
        CHECK([prefs.selectedSourceIdentifier isEqual:source], @"batch animation settings do not invalidate source %lu", (unsigned long)mode);
    }
    puts("PASS count defaults, range validation, and independent source provenance");
}

static void TestRoundTripsAndProcesses(NSString *suite) {
    UseRoot([suite stringByAppendingPathComponent:@"round-trips"], NO);
    Preferences *helper = [Preferences new];
    helper.artworkChangesMinimum = 4; helper.artworkChangesMaximum = 17;
    helper.rows = 6; helper.delays = 3;
    Save(helper);
    NSDictionary *snapshot = ReadSnapshot();
    CHECK([snapshot[@"artworkChangesMinimum"] isEqual:@4] && [snapshot[@"artworkChangesMaximum"] isEqual:@17],
          @"shared snapshot exports both configured endpoints as numbers");
    NSError *error = nil;
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:helper requiringSecureCoding:YES error:&error];
    CHECK(archive != nil && !error, @"new settings support secure archiving");
    Preferences *decoded = [NSKeyedUnarchiver unarchivedObjectOfClass:Preferences.class fromData:archive error:&error];
    CHECK(decoded != nil && !error, @"secure archive decodes without migration errors");
    Counts(decoded, 4, 17, @"secure coding preserves the complete configured interval");
    Preferences *reopenedHelper = [Preferences new]; [reopenedHelper reload];
    Counts(reopenedHelper, 4, 17, @"helper reload reads the persisted count endpoints");
    UseHost(YES);
    Preferences *host = [Preferences new]; [host reload];
    Counts(host, 4, 17, @"saver snapshot reload reads the count endpoints");
    CHECK(host.usesSharedSnapshot && host.rows == 6 && host.delays == 3, @"host reads the same complete settings snapshot");
    NSTask *reader = [NSTask new];
    reader.executableURL = [NSURL fileURLWithPath:executablePath];
    reader.arguments = @[@"--read-host", @"4", @"17"];
    CHECK([reader launchAndReturnError:&error], @"start independent saver-reader process: %@", error);
    [reader waitUntilExit];
    CHECK(reader.terminationStatus == 0, @"independent process reads the helper's count range without user stores");
    UseHost(NO);
    helper.artworkChangesMinimum = 8; helper.artworkChangesMaximum = 8; Save(helper);
    UseHost(YES); [host reload];
    Counts(host, 8, 8, @"an existing saver instance picks up a changed fixed batch size");
    puts("PASS secure archive, helper/saver snapshot, and separate-process count reload");
}

@interface LegacyPreferencesWithoutBatch : NSObject <NSCoding> @end
@implementation LegacyPreferencesWithoutBatch
- (instancetype)initWithCoder:(NSCoder *)coder { return [super init]; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:0 forKey:@"mode"]; [coder encodeInteger:4 forKey:@"rows"];
    [coder encodeInteger:5 forKey:@"delays"]; [coder encodeInteger:0 forKey:@"lastfmWeekly"];
    [coder encodeObject:@"legacy-fixture" forKey:@"lastfmUser"];
    [coder encodeObject:@"legacy-fixture-tag" forKey:@"lastfmTag"];
    [coder encodeObject:@[] forKey:@"artworks"];
}
@end

static void TestLegacyAndMalformedSnapshots(NSString *suite) {
    UseRoot([suite stringByAppendingPathComponent:@"legacy"], NO);
    CHECK(mkdir(Root().fileSystemRepresentation, 0700) == 0, @"create private legacy fixture directory");
    NSKeyedArchiver *archiver = [[NSKeyedArchiver alloc] initRequiringSecureCoding:NO];
    [archiver setClassName:@"Preferences" forClass:LegacyPreferencesWithoutBatch.class];
    [archiver encodeObject:[LegacyPreferencesWithoutBatch new] forKey:NSKeyedArchiveRootObjectKey];
    [archiver finishEncoding]; WritePrivate(archiver.encodedData, @"legacy-settings.archive");
    Preferences *legacy = [Preferences new];
    legacy.artworkChangesMinimum = 2; legacy.artworkChangesMaximum = 2; [legacy reload];
    Counts(legacy, 5, 10, @"pre-feature archives migrate to 5–10 rather than retaining arbitrary live values");
    CHECK([legacy.lastfmUser isEqual:@"legacy-fixture"], @"real legacy archive was read during migration");
    legacy.artworkChangesMinimum = 9; legacy.artworkChangesMaximum = 15; legacy.rows = 6; Save(legacy);
    NSDictionary *valid = ReadSnapshot();
    UseHost(YES); Preferences *host = [Preferences new]; [host reload];
    Counts(host, 9, 15, @"new snapshot supplies a baseline before legacy/malformed replacements");
    NSMutableDictionary *old = valid.mutableCopy;
    [old removeObjectForKey:@"artworkChangesMinimum"]; [old removeObjectForKey:@"artworkChangesMaximum"];
    WriteSnapshot(old); [host reload];
    Counts(host, 5, 10, @"old snapshots reset a hot reader to default 5–10");
    NSMutableDictionary *partial = valid.mutableCopy;
    [partial removeObjectForKey:@"artworkChangesMinimum"]; partial[@"artworkChangesMaximum"] = @20;
    WriteSnapshot(partial); [host reload]; Counts(host, 5, 20, @"missing minimum uses its independent default");
    [partial removeObjectForKey:@"artworkChangesMaximum"]; partial[@"artworkChangesMinimum"] = @30;
    WriteSnapshot(partial); [host reload]; Counts(host, 30, 30, @"missing maximum defaults then normalizes an inverted range");
    for (NSString *key in @[@"artworkChangesMinimum", @"artworkChangesMaximum"]) {
        for (id wrongType in @[@"12", @[], @{}, NSDate.date, [NSData data]]) {
            WriteSnapshot(valid); [host reload];
            NSMutableDictionary *bad = valid.mutableCopy;
            bad[key] = wrongType; bad[@"rows"] = @2;
            WriteSnapshot(bad); [host reload];
            Counts(host, 9, 15, @"wrong-typed count fields cannot replace a previously valid snapshot");
            CHECK(host.rows == 6 && host.lastPersistenceError != nil,
                  @"malformed optional count is rejected before unrelated setting mutation");
        }
    }
    NSMutableDictionary *extreme = valid.mutableCopy;
    extreme[@"artworkChangesMinimum"] = @999; extreme[@"artworkChangesMaximum"] = @(-9);
    WriteSnapshot(extreme); [host reload]; Counts(host, 50, 50, @"numeric snapshots normalize endpoints and ordering");
    extreme[@"artworkChangesMinimum"] = @(-10); extreme[@"artworkChangesMaximum"] = @999;
    WriteSnapshot(extreme); [host reload]; Counts(host, 1, 50, @"numeric snapshots clamp to supported batch bounds");
    WriteSnapshot(valid); [host reload];
    CHECK(host.lastPersistenceError == nil, @"a corrected snapshot clears the malformed-settings error");
    puts("PASS legacy migration, optional-field defaults, atomic malformed rejection, and numeric normalization");
}

int main(int argc, const char *argv[]) {
    @autoreleasepool {
        executablePath = [NSString stringWithUTF8String:argv[0]];
        InstallTripwires();
        if (argc == 4 && strcmp(argv[1], "--read-host") == 0) {
            CHECK([Preferences isScreenSaverHost], @"child is explicitly a read-only saver consumer");
            Preferences *host = [Preferences new]; [host reload];
            Counts(host, strtol(argv[2], NULL, 10), strtol(argv[3], NULL, 10), @"fresh child process receives the saved range");
            CHECK(host.usesSharedSnapshot, @"child did not fall back to helper-only storage");
            return 0;
        }
        NSString *suite = Root();
        UseHost(NO);
        TestDefaultsAndValidation();
        TestRoundTripsAndProcesses(suite);
        TestLegacyAndMalformedSnapshots(suite);
        printf("Artwork batch preferences assertions: %lu; failures: 0\n", (unsigned long)assertions);
        puts("Real user defaults / Keychain / Music / UI / network calls: 0");
    }
    return 0;
}
