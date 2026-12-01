// Apple Music model coverage only. No Music framework, Apple Events, UI, network,
// real defaults or Keychain access is permitted by this executable.
#import <Foundation/Foundation.h>
#import <ScreenSaver/ScreenSaver.h>
#import <Security/Security.h>
#import <objc/runtime.h>
#import <sys/stat.h>
#import <unistd.h>
#import "Preferences.h"
#import "Artwork.h"

static NSUInteger assertions;
#define CHECK(condition, ...) do { assertions++; if (!(condition)) { \
    fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, \
        [[NSString stringWithFormat:__VA_ARGS__] UTF8String]); exit(1); } } while (0)
static void Forbidden(NSString *name) { fprintf(stderr, "FAIL forbidden real API: %s\n", name.UTF8String); exit(1); }
OSStatus SecItemAdd(CFDictionaryRef attrs, CFTypeRef *result) { Forbidden(@"SecItemAdd"); return errSecNotAvailable; }
OSStatus SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attrs) { Forbidden(@"SecItemUpdate"); return errSecNotAvailable; }
OSStatus SecItemDelete(CFDictionaryRef query) { Forbidden(@"SecItemDelete"); return errSecNotAvailable; }
OSStatus SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) { Forbidden(@"SecItemCopyMatching"); return errSecNotAvailable; }
static id ForbiddenDefaults(id self, SEL selector, NSString *module) { Forbidden(@"ScreenSaverDefaults"); return nil; }
static NSString *Root(void) { return NSProcessInfo.processInfo.environment[@"MUSAICFM_SETTINGS_ROOT"]; }
static NSString *Path(NSString *name) { return [Root() stringByAppendingPathComponent:name]; }
static void UseRoot(NSString *path, BOOL host) {
    setenv("MUSAICFM_SETTINGS_ROOT", path.fileSystemRepresentation, 1);
    if (host) setenv("MUSAICFM_READ_SHARED_SNAPSHOT", "1", 1); else unsetenv("MUSAICFM_READ_SHARED_SNAPSHOT");
}
static void Save(Preferences *prefs) {
    NSError *error = nil; CHECK([prefs save:&error] && !error, @"save isolated preferences: %@", error);
}
static NSDictionary *ReadPlist(NSString *name) {
    NSData *data = [NSData dataWithContentsOfFile:Path(name)];
    id plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    CHECK([plist isKindOfClass:NSDictionary.class], @"read dictionary %@", name); return plist;
}
static void WriteData(NSData *data, NSString *name) {
    CHECK([data writeToFile:Path(name) atomically:YES], @"write fixture %@", name);
    CHECK(chmod(Path(name).fileSystemRepresentation, 0600) == 0, @"private fixture mode");
}
static void WriteSnapshot(NSDictionary *snapshot) {
    NSError *error = nil;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:snapshot format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    CHECK(data != nil, @"encode snapshot: %@", error); WriteData(data, @"settings.plist");
}
static Artwork *Art(void) {
    Artwork *art = [Artwork new]; art.artworkUrl = [NSURL URLWithString:@"file:///tmp/musaicfm-synthetic-cover.png"];
    art.url = [NSURL URLWithString:@"https://example.test/synthetic-album"];
    art.album = @"Synthetic Album"; art.artist = @"Synthetic Artist"; return art;
}
static Preferences *Fixture(PreferencesMode mode) {
    Preferences *prefs = [Preferences new]; prefs.mode = mode;
    prefs.appleMusicPlaylistID = @"PLAYLIST-123"; prefs.appleMusicPlaylistName = @"Human playlist label";
    prefs.appleMusicLibraryID = @"LIBRARY-ABC"; prefs.appleMusicLimit = 321;
    prefs.spotifyToken = @"synthetic-access-secret"; prefs.spotifyRefresh = @"synthetic-refresh-secret";
    prefs.spotifyCode = @"synthetic-code-secret"; prefs.lastfmAPIKey = @"synthetic-lastfm-secret";
    prefs.artworks = @[Art()]; prefs.artworkSourceIdentifier = prefs.selectedSourceIdentifier; return prefs;
}
static void AssertNoSecrets(NSDictionary *dict) {
    NSString *description = dict.description;
    for (NSString *secret in @[@"synthetic-access-secret", @"synthetic-refresh-secret", @"synthetic-code-secret", @"synthetic-lastfm-secret"])
        CHECK(![description containsString:secret], @"serialized settings exclude helper credentials");
}
static void TestModes(NSString *suite) {
    for (NSUInteger mode = PreferencesModeAppleMusicLibrary; mode <= PreferencesModeAppleMusicRecentlyPlayed; mode++) {
        UseRoot([suite stringByAppendingPathComponent:[NSString stringWithFormat:@"mode-%lu", (unsigned long)mode]], NO);
        Preferences *prefs = Fixture(mode); NSString *source = prefs.selectedSourceIdentifier; Save(prefs);
        NSDictionary *snapshot = ReadPlist(@"settings.plist"); AssertNoSecrets(snapshot); AssertNoSecrets(ReadPlist(@"legacy-settings.archive"));
        CHECK(snapshot[@"appleMusicPlaylistName"] == nil && ![snapshot.description containsString:@"Human playlist label"],
              @"human playlist name stays out of shared snapshot");
        CHECK([snapshot[@"appleMusicPlaylistID"] isEqual:@"PLAYLIST-123"] && [snapshot[@"appleMusicLibraryID"] isEqual:@"LIBRARY-ABC"] &&
              [snapshot[@"appleMusicLimit"] integerValue] == 321, @"snapshot retains Apple Music IDs and limit");
        Preferences *helper = [Preferences new]; [helper reload];
        CHECK(helper.mode == mode && helper.appleMusicLimit == 321 && [helper.appleMusicPlaylistName isEqual:@"Human playlist label"],
              @"secure archive round trip for mode %lu", (unsigned long)mode);
        CHECK([helper.appleMusicPlaylistID isEqual:@"PLAYLIST-123"] && [helper.appleMusicLibraryID isEqual:@"LIBRARY-ABC"] &&
              [helper.artworkSourceIdentifier isEqual:source], @"archive preserves source identity and provenance");
        UseRoot(Root(), YES); Preferences *host = Fixture(PreferencesModeLastFmUser); [host reload];
        CHECK(host.mode == mode && host.appleMusicLimit == 321 && host.artworks.count == 1 && host.usesSharedSnapshot,
              @"system-host snapshot round trip for mode %lu", (unsigned long)mode);
        CHECK([host.appleMusicPlaylistID isEqual:@"PLAYLIST-123"] && [host.appleMusicLibraryID isEqual:@"LIBRARY-ABC"] &&
              [host.selectedSourceIdentifier isEqual:source] && [host.artworkSourceIdentifier isEqual:source], @"host restores verifiable Apple Music cache ownership");
        CHECK(host.appleMusicPlaylistName.length == 0 && !host.spotifyToken && !host.spotifyRefresh && !host.spotifyCode && !host.lastfmAPIKey,
              @"host clears helper-only label and all credentials");
        UseRoot(Root(), NO); [helper clear];
        CHECK(helper.mode == mode && helper.artworks.count == 1 && [helper.artworkSourceIdentifier isEqual:source],
              @"Spotify sign-out preserves active Apple Music mode and cache");
        CHECK(helper.spotifyToken == nil && helper.spotifyRefresh == nil && [helper.lastfmAPIKey isEqual:@"synthetic-lastfm-secret"],
              @"Spotify sign-out preserves independent music-service key");
    }
    puts("PASS all six Apple Music modes: secure archive/shared snapshot, private labels/credentials and Spotify sign-out isolation");
}
@interface OldSettings : NSObject <NSCoding> @end
@implementation OldSettings
- (instancetype)initWithCoder:(NSCoder *)coder { return [super init]; }
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeInteger:0 forKey:@"mode"]; [coder encodeInteger:4 forKey:@"rows"]; [coder encodeInteger:5 forKey:@"delays"];
    [coder encodeInteger:0 forKey:@"lastfmWeekly"]; [coder encodeObject:@"legacy" forKey:@"lastfmUser"];
    [coder encodeObject:@"legacy-tag" forKey:@"lastfmTag"]; [coder encodeObject:@[] forKey:@"artworks"];
}
@end
static void TestLegacyAndValidation(NSString *suite) {
    UseRoot([suite stringByAppendingPathComponent:@"legacy"], NO);
    CHECK(mkdir(Root().fileSystemRepresentation, 0700) == 0, @"create legacy fixture directory");
    NSKeyedArchiver *archiver = [[NSKeyedArchiver alloc] initRequiringSecureCoding:NO];
    [archiver setClassName:@"Preferences" forClass:OldSettings.class];
    [archiver encodeObject:[OldSettings new] forKey:NSKeyedArchiveRootObjectKey]; [archiver finishEncoding];
    WriteData(archiver.encodedData, @"legacy-settings.archive");
    Preferences *prefs = [Preferences new]; [prefs reload];
    CHECK(prefs.appleMusicLimit == 5000 && prefs.appleMusicPlaylistID.length == 0 && prefs.appleMusicLibraryID.length == 0 &&
          prefs.appleMusicPlaylistName.length == 0, @"pre-Apple-Music archives migrate with safe optional defaults");
    Save(prefs); NSMutableDictionary *oldSnapshot = ReadPlist(@"settings.plist").mutableCopy;
    for (NSString *key in @[@"appleMusicPlaylistID", @"appleMusicLibraryID", @"appleMusicLimit"]) [oldSnapshot removeObjectForKey:key];
    WriteSnapshot(oldSnapshot); UseRoot(Root(), YES); prefs = [Preferences new]; [prefs reload];
    CHECK(prefs.appleMusicLimit == 5000 && prefs.appleMusicPlaylistID.length == 0 && prefs.appleMusicLibraryID.length == 0,
          @"pre-Apple-Music snapshots retain default 5000 limit");
    for (NSNumber *mode in @[@5, @(NSUIntegerMax), @12]) {
        prefs.mode = mode.unsignedIntegerValue; [prefs validate]; CHECK(prefs.mode == PreferencesModeLastFmUser, @"reserved/out-of-range mode rejected");
    }
    for (NSUInteger mode = 0; mode <= PreferencesModeAppleMusicRecentlyPlayed; mode++) if (mode != 5) {
        prefs.mode = mode; [prefs validate]; CHECK(prefs.mode == mode, @"supported mode %lu retained", (unsigned long)mode);
    }
    prefs.appleMusicLimit = NSIntegerMin; [prefs validate]; CHECK(prefs.appleMusicLimit == 1, @"negative/zero limit clamps safely");
    prefs.appleMusicLimit = NSIntegerMax; [prefs validate]; CHECK(prefs.appleMusicLimit == 5000, @"large limit clamps to 5000");
    prefs.appleMusicPlaylistID = (id)@123; prefs.appleMusicPlaylistName = (id)@[]; prefs.appleMusicLibraryID = (id)@{};
    [prefs validate]; CHECK(prefs.appleMusicPlaylistID.length == 0 && prefs.appleMusicPlaylistName.length == 0 && prefs.appleMusicLibraryID.length == 0,
                            @"wrong-typed Apple Music settings sanitize without exceptions");
    prefs.appleMusicPlaylistID = [@"p" stringByPaddingToLength:256 withString:@"p" startingAtIndex:0];
    prefs.appleMusicPlaylistName = [@"n" stringByPaddingToLength:1025 withString:@"n" startingAtIndex:0];
    prefs.appleMusicLibraryID = [@"l" stringByPaddingToLength:257 withString:@"l" startingAtIndex:0];
    [prefs validate]; CHECK(prefs.appleMusicPlaylistID.length == 0 && prefs.appleMusicPlaylistName.length == 0 && prefs.appleMusicLibraryID.length == 0,
                            @"oversized identifiers/labels sanitize");
    NSMutableDictionary *malformed = oldSnapshot.mutableCopy;
    malformed[@"mode"] = @(PreferencesModeAppleMusicPlaylist); malformed[@"appleMusicPlaylistID"] = @123;
    malformed[@"appleMusicLibraryID"] = @[]; malformed[@"appleMusicLimit"] = @"invalid";
    WriteSnapshot(malformed); prefs = [Preferences new]; [prefs reload];
    CHECK(prefs.mode == PreferencesModeAppleMusicPlaylist && prefs.appleMusicPlaylistID.length == 0 && prefs.appleMusicLibraryID.length == 0 && prefs.appleMusicLimit == 5000,
          @"malformed optional snapshot fields use safe defaults");
    malformed[@"appleMusicLimit"] = @99999; WriteSnapshot(malformed); [prefs reload];
    CHECK(prefs.appleMusicLimit == 5000, @"oversized snapshot limit clamps");
    puts("PASS legacy optional defaults, mode reservation, malformed metadata and selection limits");
}
static void TestIdentityAndOwnership(void) {
    NSMutableSet *identities = [NSMutableSet new];
    for (NSUInteger mode = PreferencesModeAppleMusicLibrary; mode <= PreferencesModeAppleMusicRecentlyPlayed; mode++) {
        Preferences *prefs = Fixture(mode); NSString *original = prefs.selectedSourceIdentifier; [identities addObject:original];
        prefs.appleMusicPlaylistName = @"Renamed visible playlist"; prefs.rows = 2; prefs.delays = 1; prefs.lastfmUser = @"irrelevant";
        CHECK([prefs.selectedSourceIdentifier isEqual:original], @"names and presentation settings do not invalidate Apple Music cache identity");
        prefs.appleMusicPlaylistID = @"OTHER-PLAYLIST";
        CHECK([prefs.selectedSourceIdentifier isEqual:original] == (mode != PreferencesModeAppleMusicPlaylist),
              @"playlist identity matters only to selected playlist mode");
        prefs.appleMusicPlaylistID = @"PLAYLIST-123"; prefs.appleMusicLibraryID = @"OTHER-LIBRARY";
        CHECK(![prefs.selectedSourceIdentifier isEqual:original], @"library change invalidates cache identity");
        prefs.appleMusicLibraryID = @"LIBRARY-ABC"; prefs.appleMusicLimit++;
        CHECK(![prefs.selectedSourceIdentifier isEqual:original], @"limit changes invalidate source identity");
        CHECK([prefs.artworkSourceIdentifier isEqual:original], @"selection changes do not silently rebind prior artwork provenance");
    }
    CHECK(identities.count == 6, @"Apple Music source modes have distinct identities");
    Preferences *prefs = Fixture(PreferencesModeAppleMusicLibrary); prefs.artworkSourceIdentifier = @"spotify:4";
    [prefs clear]; CHECK(prefs.mode == PreferencesModeAppleMusicLibrary && prefs.artworks.count == 0 && prefs.artworkSourceIdentifier == nil,
                         @"sign-out removes Spotify-owned stale cache without changing Apple Music selection");
    prefs = Fixture(PreferencesModeAppleMusicPlaylist);
    prefs.mode = PreferencesModeSpotifyLikedSongs; [prefs clear];
    CHECK(prefs.mode == PreferencesModeLastFmUser && prefs.artworks.count == 0 && prefs.artworkSourceIdentifier == nil,
          @"fallback Last.fm selection cannot publish mismatched Apple Music artwork during sign-out");
    puts("PASS source identity, ownership changes and cross-provider sign-out boundaries");
}
int main(void) { @autoreleasepool {
    NSString *suite = Root(); CHECK(suite.isAbsolutePath, @"DEBUG private settings root is mandatory");
    Method method = class_getClassMethod(ScreenSaverDefaults.class, @selector(defaultsForModuleWithName:));
    CHECK(method != NULL, @"install defaults tripwire"); method_setImplementation(method, (IMP)ForbiddenDefaults);
    TestModes(suite); TestLegacyAndValidation(suite); TestIdentityAndOwnership();
    printf("PASS %lu Apple Music preferences assertions; real defaults/Keychain/Music/network calls: 0\n", (unsigned long)assertions);
    return 0;
} }
