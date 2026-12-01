// Isolated integration tests for the actual Preferences and Artwork implementations.
// ScreenSaverDefaults and Security calls are tripwired; DEBUG storage is mandatory.
#import <Foundation/Foundation.h>
#import <ScreenSaver/ScreenSaver.h>
#import <Security/Security.h>
#import <LocalAuthentication/LocalAuthentication.h>
#import <objc/runtime.h>
#import <sys/stat.h>
#import <unistd.h>
#import "Preferences.h"
#import "Artwork.h"
#undef fstat

static NSUInteger assertions;
static NSUInteger keychainCalls;
static BOOL mockingKeychain;
static OSStatus keychainReadStatus, keychainUpdateStatus;
static NSUInteger mockedReads, mockedUpdates, mockedAdds, mockedDeletes;
static BOOL observedNoninteractiveContext;
static NSData *mockedCredentialData;
@interface Preferences (CredentialTests)
- (void)loadCredentials;
- (BOOL)saveCredentials:(NSError **)error;
@end
static NSUInteger simulateForeignOwner; // 1 = directory, 2 = regular file
static NSString *executablePath;

#define CHECK(condition, ...) do { assertions++; if (!(condition)) { \
    fprintf(stderr, "FAIL %s:%d: %s\n", __FILE__, __LINE__, \
        [[NSString stringWithFormat:__VA_ARGS__] UTF8String]); exit(1); } } while (0)

// The build forces only Preferences' fstat dependency through this wrapper, to
// exercise foreign ownership without root/chown or touching another user's files.
int MusaicFMTestFstat(int fd, struct stat *st) {
    int result = fstat(fd, st);
    if (result == 0 && ((simulateForeignOwner == 1 && S_ISDIR(st->st_mode)) ||
                        (simulateForeignOwner == 2 && S_ISREG(st->st_mode)))) st->st_uid = geteuid() + 1;
    return result;
}

// Link-time overrides make it impossible for these tests to reach real Keychain.
OSStatus SecItemAdd(CFDictionaryRef attributes, CFTypeRef *result) {
    if (mockingKeychain) { mockedAdds++; return errSecSuccess; }
    keychainCalls++; return errSecNotAvailable;
}
OSStatus SecItemUpdate(CFDictionaryRef query, CFDictionaryRef attributes) {
    if (mockingKeychain) { mockedUpdates++; return keychainUpdateStatus; }
    keychainCalls++; return errSecNotAvailable;
}
OSStatus SecItemDelete(CFDictionaryRef query) {
    if (mockingKeychain) { mockedDeletes++; return errSecSuccess; }
    keychainCalls++; return errSecNotAvailable;
}
OSStatus SecItemCopyMatching(CFDictionaryRef query, CFTypeRef *result) {
    if (mockingKeychain) {
        mockedReads++;
        LAContext *context = ((__bridge NSDictionary *)query)[(__bridge id)kSecUseAuthenticationContext];
        observedNoninteractiveContext = [context isKindOfClass:LAContext.class] && context.interactionNotAllowed;
        if (keychainReadStatus == errSecSuccess && result) *result = CFBridgingRetain(mockedCredentialData);
        return keychainReadStatus;
    }
    keychainCalls++; return errSecNotAvailable;
}

static id ForbiddenDefaults(id self, SEL selector, NSString *module) {
    fprintf(stderr, "FAIL: attempted real ScreenSaverDefaults access\n"); exit(1);
}

static void InstallTripwires(void) {
    CHECK(NSProcessInfo.processInfo.environment[@"MUSAICFM_SETTINGS_ROOT"].isAbsolutePath,
          @"MUSAICFM_SETTINGS_ROOT is required before running tests");
    Method method = class_getClassMethod(ScreenSaverDefaults.class, @selector(defaultsForModuleWithName:));
    CHECK(method != NULL, @"ScreenSaverDefaults method available for tripwire");
    method_setImplementation(method, (IMP)ForbiddenDefaults);
}

static NSString *Root(void) { return NSProcessInfo.processInfo.environment[@"MUSAICFM_SETTINGS_ROOT"]; }
static NSString *Path(NSString *name) { return [Root() stringByAppendingPathComponent:name]; }
static void UseRoot(NSString *path, BOOL host) {
    setenv("MUSAICFM_SETTINGS_ROOT", path.fileSystemRepresentation, 1);
    if (host) setenv("MUSAICFM_READ_SHARED_SNAPSHOT", "1", 1);
    else unsetenv("MUSAICFM_READ_SHARED_SNAPSHOT");
}
static void MakePrivateDirectory(NSString *path) {
    CHECK(mkdir(path.fileSystemRepresentation, 0700) == 0, @"create fixture %@", path);
}
static void WritePrivateData(NSData *data, NSString *path) {
    CHECK([data writeToFile:path atomically:YES], @"write fixture %@", path);
    CHECK(chmod(path.fileSystemRepresentation, 0600) == 0, @"set fixture mode");
}
static NSDictionary *ReadPlist(NSString *path) {
    NSData *data = [NSData dataWithContentsOfFile:path];
    CHECK(data != nil, @"read plist %@", path);
    id plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    CHECK([plist isKindOfClass:NSDictionary.class], @"dictionary plist %@", path);
    return plist;
}
static NSData *PlistData(id object) {
    NSError *error;
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:object format:NSPropertyListBinaryFormat_v1_0 options:0 error:&error];
    CHECK(data != nil, @"serialize fixture: %@", error);
    return data;
}
static Artwork *Art(NSString *url) {
    Artwork *art = [Artwork new]; art.artworkUrl = [NSURL URLWithString:url];
    art.url = [NSURL URLWithString:@"https://example.test/album"];
    art.album = @"Fixture Album"; art.artist = @"Fixture Artist"; return art;
}
static Preferences *Fixture(void) {
    Preferences *prefs = [Preferences new]; prefs.rows = 6; prefs.delays = 9;
    prefs.mode = PreferencesModeSpotifyLikedSongs; prefs.lastfmWeekly = 3;
    prefs.lastfmUser = @"fixture-user"; prefs.lastfmTag = @"fixture-tag";
    prefs.spotifyToken = @"fixture-access-secret"; prefs.spotifyRefresh = @"fixture-refresh-secret";
    prefs.spotifyCode = @"fixture-one-time-secret"; prefs.spotifyUsesPKCE = YES;
    prefs.artworks = @[Art(@"https://example.test/cover.png")]; return prefs;
}
static void Save(Preferences *prefs) {
    NSError *error;
    CHECK([prefs save:&error], @"save preferences: %@", error);
    CHECK(error == nil && prefs.lastPersistenceError == nil, @"successful save clears error");
}
static BOOL ContainsSecret(id object) {
    if ([object isKindOfClass:NSString.class]) return [object containsString:@"secret"];
    if ([object isKindOfClass:NSDictionary.class]) {
        for (id key in object) if (ContainsSecret(key) || ContainsSecret(object[key])) return YES;
    } else if ([object isKindOfClass:NSArray.class]) {
        for (id value in object) if (ContainsSecret(value)) return YES;
    }
    return NO;
}

// Real old-format NSCoding fixtures, carrying their original archived class names.
@interface OldArtwork : NSObject <NSCoding>
@property BOOL usesOldNameKey;
@end
@implementation OldArtwork
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:@"https://example.test/old-album" forKey:@"url"];
    [coder encodeObject:[NSURL URLWithString:@"https://example.test/old-cover.png"] forKey:@"artworkUrl"];
    [coder encodeObject:@"Legacy Album" forKey:self.usesOldNameKey ? @"name" : @"album"];
    [coder encodeObject:@"Legacy Artist" forKey:@"artist"];
}
- (instancetype)initWithCoder:(NSCoder *)coder { return [super init]; }
@end
@interface OldPreferences : NSObject <NSCoding>
@property OldArtwork *art;
@end
@implementation OldPreferences
- (void)encodeWithCoder:(NSCoder *)coder {
    [coder encodeObject:@"legacy-user" forKey:@"lastfmUser"];
    [coder encodeObject:@"legacy-tag" forKey:@"lastfmTag"];
    [coder encodeInteger:5 forKey:@"rows"]; [coder encodeInteger:7 forKey:@"delays"];
    [coder encodeInteger:2 forKey:@"mode"]; [coder encodeInteger:1 forKey:@"lastfmWeekly"];
    [coder encodeObject:@[self.art] forKey:@"artworks"];
    [coder encodeObject:@"legacy-access-secret" forKey:@"spotifyToken"];
    [coder encodeObject:@"legacy-refresh-secret" forKey:@"spotifyRefresh"];
    [coder encodeObject:@"legacy-code-secret" forKey:@"spotifyCode"];
}
- (instancetype)initWithCoder:(NSCoder *)coder { return [super init]; }
@end
static NSData *LegacyArchive(BOOL oldName) {
    OldPreferences *legacy = [OldPreferences new]; legacy.art = [OldArtwork new]; legacy.art.usesOldNameKey = oldName;
    NSKeyedArchiver *archiver = [[NSKeyedArchiver alloc] initRequiringSecureCoding:NO];
    [archiver setClassName:@"Preferences" forClass:OldPreferences.class];
    [archiver setClassName:@"Artwork" forClass:OldArtwork.class];
    [archiver encodeObject:legacy forKey:NSKeyedArchiveRootObjectKey]; [archiver finishEncoding];
    return archiver.encodedData;
}

static void TestSnapshots(NSString *suite) {
    UseRoot([suite stringByAppendingPathComponent:@"snapshots"], NO);
    Preferences *prefs = Fixture(); Save(prefs);
    NSDictionary *snapshot = ReadPlist(Path(@"settings.plist"));
    CHECK(!ContainsSecret(snapshot), @"shared snapshot excludes OAuth values");
    CHECK(snapshot[@"spotifyToken"] == nil && snapshot[@"spotifyRefresh"] == nil && snapshot[@"spotifyCode"] == nil,
          @"shared snapshot has no credential keys");
    NSDictionary *archive = ReadPlist(Path(@"legacy-settings.archive"));
    CHECK(!ContainsSecret(archive), @"new secure local archive excludes OAuth values");
    CHECK(ContainsSecret(ReadPlist(Path(@"test-credentials.plist"))), @"test credentials use private test sink");
    for (NSString *name in @[@"settings.plist", @"legacy-settings.archive", @"test-credentials.plist"]) {
        struct stat st; CHECK(lstat(Path(name).fileSystemRepresentation, &st) == 0, @"stat %@", name);
        CHECK((st.st_mode & 0777) == 0600 && st.st_uid == geteuid(), @"private file mode/owner %@", name);
    }
    struct stat directory; CHECK(lstat(Root().fileSystemRepresentation, &directory) == 0 && (directory.st_mode & 0777) == 0700,
                                @"private directory mode");
    Preferences *helper = [Preferences new]; [helper reload];
    CHECK([helper.spotifyToken isEqual:@"fixture-access-secret"] && [helper.spotifyRefresh isEqual:@"fixture-refresh-secret"],
          @"helper credentials round trip through bypass");
    CHECK(helper.spotifyCode == nil && helper.spotifyUsesPKCE, @"one-time code not persisted, PKCE flag retained");
    UseRoot(Root(), YES);
    Preferences *host = [Preferences new]; [host reload];
    CHECK(host.usesSharedSnapshot && host.rows == 6 && host.artworks.count == 1, @"host reads config/artwork snapshot");
    CHECK(!host.spotifyToken && !host.spotifyRefresh && !host.spotifyCode, @"host cannot load helper credentials");
    NSData *before = [NSData dataWithContentsOfFile:Path(@"settings.plist")];
    host.rows = 8; Save(host);
    CHECK([[NSData dataWithContentsOfFile:Path(@"settings.plist")] isEqual:before], @"host save cannot overwrite companion snapshot");
    CHECK([[ReadPlist(Path(@"test-credentials.plist")) objectForKey:@"accessToken"] isEqual:@"fixture-access-secret"],
          @"host save cannot overwrite helper credentials");
    UseRoot(Root(), NO);
    helper = [Preferences new]; [helper reload]; [helper clear]; Save(helper);
    Preferences *afterSignout = [Preferences new]; [afterSignout reload];
    CHECK(afterSignout.spotifyToken.length == 0 && afterSignout.spotifyRefresh.length == 0, @"sign-out remains signed out on reload");
    CHECK(afterSignout.artworks.count == 0 && afterSignout.mode == PreferencesModeLastFmUser, @"sign-out clears saved Spotify artwork/source");
    puts("PASS snapshots, credential exclusion, private modes, sign-out and Keychain bypass");
}

static void TestLegacy(NSString *suite) {
    for (NSNumber *oldName in @[@NO, @YES]) {
        UseRoot([suite stringByAppendingPathComponent:[NSString stringWithFormat:@"legacy-%@", oldName]], NO);
        MakePrivateDirectory(Root()); WritePrivateData(LegacyArchive(oldName.boolValue), Path(@"legacy-settings.archive"));
        Preferences *prefs = [Preferences new]; [prefs reload];
        CHECK(prefs.rows == 5 && [prefs.lastfmUser isEqual:@"legacy-user"], @"nonsecure old preferences migrate");
        CHECK(prefs.artworkSourceIdentifier == nil, @"old cache without provenance is not assigned a guessed owner");
        CHECK([prefs.spotifyToken isEqual:@"legacy-access-secret"], @"legacy token available for helper migration");
        Artwork *art = prefs.artworks.firstObject;
        CHECK([art.album isEqual:@"Legacy Album"] && [art.url isKindOfClass:NSURL.class], @"legacy album key/string URL migrate");
        Save(prefs);
        CHECK(!ContainsSecret(ReadPlist(Path(@"legacy-settings.archive"))), @"migration rewrites archive without credentials");
        prefs = [Preferences new]; [prefs reload];
        CHECK([prefs.spotifyRefresh isEqual:@"legacy-refresh-secret"] && prefs.artworks.count == 1,
              @"secure migrated archive and separated credentials reload");
    }
    puts("PASS nonsecure legacy migration, both album keys, URL repair and secure archive round trip");
}

static void TestImport(NSString *suite) {
    UseRoot([suite stringByAppendingPathComponent:@"imports"], NO); Save(Fixture());
    Preferences *prefs = [Preferences new]; [prefs reload];
    for (NSNumber *wrapped in @[@NO, @YES]) {
        NSData *archive = LegacyArchive(NO);
        NSData *input = wrapped.boolValue ? PlistData(@{@"settings": archive, @"unrelated": @"preserved source"}) : archive;
        NSString *source = [suite stringByAppendingPathComponent:[NSString stringWithFormat:@"import-%@.plist", wrapped]];
        WritePrivateData(input, source);
        NSError *error = nil;
        CHECK([prefs importLegacySettingsFromURL:[NSURL fileURLWithPath:source] error:&error], @"import original %@ format: %@", wrapped.boolValue ? @"preferences plist" : @"raw archive", error);
        CHECK(prefs.rows == 5 && [prefs.lastfmUser isEqual:@"legacy-user"] && prefs.artworks.count == 1, @"imported settings applied");
        CHECK([prefs.spotifyToken isEqual:@"legacy-access-secret"], @"legacy imported credentials ready in helper");
        CHECK(!ContainsSecret(ReadPlist(Path(@"settings.plist"))) && !ContainsSecret(ReadPlist(Path(@"legacy-settings.archive"))), @"import strips credentials from both new settings artifacts");
        CHECK([[NSData dataWithContentsOfFile:source] isEqual:input], @"import leaves source untouched");
        prefs = [Preferences new]; [prefs reload];
        CHECK([prefs.lastfmUser isEqual:@"legacy-user"] && [prefs.spotifyRefresh isEqual:@"legacy-refresh-secret"], @"import persists settings and credentials via DEBUG sink");
    }
    NSArray *wrongRoots = @[@"wrong root", @42, @[@"wrong array"]];
    NSMutableArray *invalidInputs = [NSMutableArray arrayWithObjects:[@"broken archive" dataUsingEncoding:NSUTF8StringEncoding], PlistData(@{@"settings": @"not archive data"}), nil];
    for (id root in wrongRoots) {
        NSError *error = nil;
        NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:root requiringSecureCoding:YES error:&error];
        CHECK(archive != nil, @"wrong-root fixture archive"); [invalidInputs addObject:archive];
    }
    for (NSData *input in invalidInputs) {
        NSString *source = [suite stringByAppendingPathComponent:@"invalid-import.plist"];
        WritePrivateData(input, source); NSError *error = nil; BOOL imported = NO; NSException *thrown = nil;
        @try { imported = [prefs importLegacySettingsFromURL:[NSURL fileURLWithPath:source] error:&error]; }
        @catch (NSException *exception) { thrown = exception; }
        CHECK(thrown == nil, @"invalid import must not throw: %@", thrown);
        CHECK(!imported && error != nil, @"invalid import returns useful error");
        CHECK([prefs.lastfmUser isEqual:@"legacy-user"] && prefs.rows == 5, @"invalid import preserves current settings");
    }
    NSString *largePath = [suite stringByAppendingPathComponent:@"oversized-import.plist"];
    WritePrivateData([NSMutableData dataWithLength:8 * 1024 * 1024 + 1], largePath);
    NSError *error = nil;
    CHECK(![prefs importLegacySettingsFromURL:[NSURL fileURLWithPath:largePath] error:&error] && error != nil, @"oversized import returns useful error");
    error = nil;
    CHECK(![prefs importLegacySettingsFromURL:[NSURL fileURLWithPath:[suite stringByAppendingPathComponent:@"missing-import.plist"]] error:&error] && error != nil, @"missing import returns error");
    NSString *fifo = [suite stringByAppendingPathComponent:@"import-fifo.plist"];
    CHECK(mkfifo(fifo.fileSystemRepresentation, 0600) == 0, @"create FIFO import");
    error = nil; alarm(10);
    BOOL fifoResult = [prefs importLegacySettingsFromURL:[NSURL fileURLWithPath:fifo] error:&error]; alarm(0);
    CHECK(!fifoResult && error != nil, @"FIFO import rejects without blocking");
    NSString *symlinkPath = [suite stringByAppendingPathComponent:@"import-link.plist"];
    CHECK(symlink(largePath.fileSystemRepresentation, symlinkPath.fileSystemRepresentation) == 0, @"create import symlink");
    error = nil;
    CHECK(![prefs importLegacySettingsFromURL:[NSURL fileURLWithPath:symlinkPath] error:&error] && error != nil, @"symlink import rejected");
    error = nil;
    CHECK(![prefs importLegacySettingsFromURL:[NSURL fileURLWithPath:Root()] error:&error] && error != nil, @"directory import returns error");
    UseRoot(Root(), YES); NSData *before = [NSData dataWithContentsOfFile:Path(@"settings.plist")];
    CHECK(![prefs importLegacySettingsFromURL:[NSURL fileURLWithPath:largePath] error:nil], @"host cannot import settings");
    CHECK([[NSData dataWithContentsOfFile:Path(@"settings.plist")] isEqual:before], @"host import rejection leaves companion snapshot unchanged");
    puts("PASS raw/plist legacy import, credential migration, source preservation and invalid input rejection");
}

static void TestKeychainFailures(void) {
    NSString *savedRoot = Root();
    // Private credential methods resolve only to overridden SecItem symbols.
    // Full-save preflight checks below re-enable DEBUG private storage first.
    unsetenv("MUSAICFM_SETTINGS_ROOT"); unsetenv("MUSAICFM_READ_SHARED_SNAPSHOT");
    mockingKeychain = YES; keychainReadStatus = errSecInteractionNotAllowed;
    Preferences *prefs = [Preferences new]; [prefs loadCredentials];
    CHECK(observedNoninteractiveContext, @"credential read forbids authentication UI");
    NSError *error = nil;
    CHECK(![prefs saveCredentials:&error] && error != nil, @"unavailable Keychain blocks accidental empty credential save");
    CHECK(mockedDeletes == 0 && mockedUpdates == 0 && mockedAdds == 0, @"failed read never deletes or replaces existing credential");
    prefs.rows = 8; error = nil;
    CHECK(![prefs saveCredentials:&error] && mockedDeletes == 0, @"unrelated settings mutation cannot sign out unreadable item");
    error = nil;
    CHECK(![prefs saveLastfmAPIKey:@"abcdef0123456789abcdef0123456789" error:&error] && error,
          @"partial Last.fm edit refuses unreadable shared credential item");
    CHECK(prefs.lastfmAPIKey == nil && prefs.spotifyToken == nil && prefs.spotifyRefresh == nil &&
          mockedUpdates == 0 && mockedDeletes == 0 && mockedAdds == 0,
          @"rejected partial key edit changes neither fields nor Keychain item");
    UseRoot(savedRoot, NO); NSData *publishedBefore = [NSData dataWithContentsOfFile:Path(@"settings.plist")];
    error = nil; CHECK(![prefs save:&error] && error, @"whole-save preflight refuses failed shared credential read");
    CHECK([[NSData dataWithContentsOfFile:Path(@"settings.plist")] isEqual:publishedBefore],
          @"failed credential read prevents dirty configuration publication");
    unsetenv("MUSAICFM_SETTINGS_ROOT");
    [prefs clear]; error = nil;
    CHECK(![prefs saveCredentials:&error] && error && mockedDeletes == 0,
          @"even explicit Spotify sign-out cannot erase unreadable Last.fm credential");
    keychainReadStatus = errSecItemNotFound; [prefs loadCredentials]; error = nil;
    CHECK([prefs saveCredentials:&error] && mockedDeletes == 1, @"explicit sign-out permits deletion after successful retry");
    prefs = [Preferences new]; [prefs loadCredentials]; error = nil;
    CHECK([prefs saveCredentials:&error] && error == nil && mockedDeletes == 1, @"absent item permits ordinary save without deletion");
    keychainReadStatus = errSecInteractionNotAllowed; prefs = [Preferences new]; [prefs loadCredentials];
    prefs.spotifyToken = @"new-mocked-access"; prefs.spotifyRefresh = @"new-mocked-refresh"; keychainUpdateStatus = errSecItemNotFound;
    error = nil;
    CHECK(![prefs saveCredentials:&error] && error && mockedUpdates == 0 && mockedAdds == 0,
          @"new Spotify tokens cannot bypass failed shared-item read and erase unreadable Last.fm key");
    keychainReadStatus = errSecSuccess;
    mockedCredentialData = PlistData(@{@"accessToken": @"mocked-access", @"refreshToken": @"mocked-refresh", @"usesPKCE": @YES,
                                      @"lastfmAPIKey": @"abcdef0123456789abcdef0123456789"});
    [prefs loadCredentials];
    CHECK([prefs.lastfmAPIKey isEqual:@"abcdef0123456789abcdef0123456789"], @"successful retry first restores the other service credential");
    prefs.spotifyToken = @"new-mocked-access"; prefs.spotifyRefresh = @"new-mocked-refresh"; error = nil;
    CHECK([prefs saveCredentials:&error] && error == nil, @"new sign-in can update credentials after successful read retry");
    CHECK(mockedUpdates == 1 && mockedAdds == 1 && mockedDeletes == 1, @"recovered sign-in updates or creates instead of deleting");
    prefs = [Preferences new]; [prefs loadCredentials];
    CHECK([prefs.spotifyToken isEqual:@"mocked-access"] && [prefs.spotifyRefresh isEqual:@"mocked-refresh"] && prefs.spotifyUsesPKCE,
          @"successful noninteractive mocked Keychain read restores credentials");
    mockingKeychain = NO; mockedCredentialData = nil; UseRoot(savedRoot, NO);
    CHECK(keychainCalls == 0, @"only intentional mocked Security calls occurred");
    puts("PASS mocked locked/missing Keychain, partial service edits, whole-save preflight and successful read retry; no real Keychain access");
}

static void TestArtworkProvenance(NSString *suite) {
    UseRoot([suite stringByAppendingPathComponent:@"provenance"], NO);
    Preferences *prefs = Fixture(); prefs.mode = PreferencesModeLastFmUser;
    prefs.lastfmUser = @"alice"; prefs.lastfmWeekly = 0;
    NSString *userSource = prefs.selectedSourceIdentifier;
    prefs.rows = 3; prefs.delays = 2; prefs.lastfmTag = @"irrelevant-tag";
    CHECK([prefs.selectedSourceIdentifier isEqual:userSource], @"user source identity ignores geometry, delay and tag");
    prefs.lastfmUser = @"bob";
    CHECK(![prefs.selectedSourceIdentifier isEqual:userSource], @"Last.fm identity changes with user");
    prefs.lastfmUser = @"alice"; prefs.lastfmWeekly = 1;
    CHECK(![prefs.selectedSourceIdentifier isEqual:userSource], @"Last.fm identity changes with listening period");
    prefs.mode = PreferencesModeTag; prefs.lastfmTag = @"ambient";
    NSString *tagSource = prefs.selectedSourceIdentifier;
    CHECK(![tagSource isEqual:userSource], @"tag and user sources remain distinct");
    prefs.lastfmUser = @"other-user"; prefs.lastfmWeekly = 5; prefs.rows = 8; prefs.delays = 6;
    CHECK([prefs.selectedSourceIdentifier isEqual:tagSource], @"tag source ignores user, period and presentation fields");
    prefs.lastfmTag = @"jazz";
    CHECK(![prefs.selectedSourceIdentifier isEqual:tagSource], @"tag identity changes with requested tag");
    NSMutableSet *spotifySources = [NSMutableSet new];
    for (NSNumber *mode in @[@(PreferencesModeSpotifyUser), @(PreferencesModeSpotifyReleases), @(PreferencesModeSpotifyLikedSongs)]) {
        prefs.mode = mode.unsignedIntegerValue; NSString *source = prefs.selectedSourceIdentifier;
        [spotifySources addObject:source];
        prefs.lastfmUser = @"unrelated"; prefs.lastfmTag = @"unrelated"; prefs.rows = 2; prefs.delays = 1;
        CHECK([prefs.selectedSourceIdentifier isEqual:source], @"Spotify source ignores Last.fm and presentation fields");
    }
    CHECK(spotifySources.count == 3, @"Spotify modes have independent cache provenance");
    prefs.artworkSourceIdentifier = prefs.selectedSourceIdentifier;
    NSString *owner = prefs.artworkSourceIdentifier; Save(prefs);
    CHECK([ReadPlist(Path(@"settings.plist"))[@"artworkSource"] isEqual:owner], @"shared snapshot carries artwork provenance");
    Preferences *helper = [Preferences new]; [helper reload];
    CHECK([helper.artworkSourceIdentifier isEqual:owner] && helper.artworks.count == 1, @"secure local archive preserves provenance alongside artwork");
    UseRoot(Root(), YES); Preferences *host = [Preferences new]; [host reload];
    CHECK([host.artworkSourceIdentifier isEqual:owner] && [host.selectedSourceIdentifier isEqual:owner], @"host snapshot restores verifiable source association");
    host.mode = PreferencesModeLastFmUser;
    CHECK(![host.selectedSourceIdentifier isEqual:owner] && [host.artworkSourceIdentifier isEqual:owner], @"changing selection does not silently rebind existing artwork");
    [helper clearSpotifyCredentials];
    CHECK([helper.artworkSourceIdentifier isEqual:owner] && helper.artworks.count == 1, @"credential-only clear preserves known artwork provenance");
    [helper clear];
    CHECK(helper.artworkSourceIdentifier == nil && helper.artworks.count == 0, @"full clear removes artwork provenance");
    UseRoot(Root(), NO);
    puts("PASS provenance identity, archive/snapshot round trip, selection mismatch and clear semantics");
}

static void TestCredentialCommitOrdering(NSString *suite) {
    UseRoot([suite stringByAppendingPathComponent:@"commit-ordering"], NO);
    Preferences *prefs = Fixture(); prefs.artworkSourceIdentifier = prefs.selectedSourceIdentifier; Save(prefs);
    NSData *originalCredentials = [NSData dataWithContentsOfFile:Path(@"test-credentials.plist")];
    CHECK(originalCredentials.length > 0, @"previous account credential sentinel exists");
    CHECK(unlink(Path(@"settings.plist").fileSystemRepresentation) == 0, @"remove old snapshot fixture");
    CHECK(mkdir(Path(@"settings.plist").fileSystemRepresentation, 0700) == 0, @"directory blocks snapshot atomic replacement");
    // Match the new-grant boundary: previous-account artwork is cleared before
    // the new account's credentials can become durable.
    prefs.artworks = @[]; prefs.artworkSourceIdentifier = nil;
    prefs.spotifyToken = @"new-account-access-secret"; prefs.spotifyRefresh = @"new-account-refresh-secret";
    NSError *error = nil;
    CHECK(![prefs save:&error] && error && prefs.lastPersistenceError, @"blocked snapshot causes whole save failure");
    CHECK([[NSData dataWithContentsOfFile:Path(@"test-credentials.plist")] isEqual:originalCredentials],
          @"new token never commits before snapshot write succeeds");
    CHECK(!ContainsSecret(ReadPlist(Path(@"legacy-settings.archive"))), @"partially committed local archive remains credential-free");
    Preferences *reloaded = [Preferences new]; [reloaded reload];
    CHECK([reloaded.spotifyToken isEqual:@"fixture-access-secret"], @"restart retains previous durable credentials after failed new grant save");
    CHECK(reloaded.artworks.count == 0 && reloaded.artworkSourceIdentifier.length == 0,
          @"partially written local archive cannot bind old artwork to a new grant");
    UseRoot(Root(), YES); Preferences *host = [Preferences new]; [host reload];
    CHECK(host.artworks.count == 0 && host.artworkSourceIdentifier.length == 0 && !host.spotifyToken,
          @"host fallback archive contains neither stale account artwork nor credentials");
    UseRoot(Root(), NO);
    CHECK(rmdir(Path(@"settings.plist").fileSystemRepresentation) == 0, @"remove snapshot blocker");
    Save(prefs);
    CHECK([[ReadPlist(Path(@"test-credentials.plist")) objectForKey:@"accessToken"] isEqual:@"new-account-access-secret"],
          @"successful retry commits the new account credentials");
    NSDictionary *snapshot = ReadPlist(Path(@"settings.plist"));
    CHECK([snapshot[@"artworks"] count] == 0 && [snapshot[@"artworkSource"] length] == 0 && !ContainsSecret(snapshot),
          @"successful new-grant snapshot stays empty until that account's artwork is fetched");
    puts("PASS whole-save ordering: blocked snapshot preserves old credentials and clears stale artwork before retry");
}

static void TestLastfmCredentialIsolation(NSString *suite) {
    UseRoot([suite stringByAppendingPathComponent:@"lastfm-credentials"], NO);
    Preferences *prefs = Fixture(); Save(prefs);
    NSData *published = [NSData dataWithContentsOfFile:Path(@"settings.plist")];
    NSData *local = [NSData dataWithContentsOfFile:Path(@"legacy-settings.archive")];
    NSString *key = @"abcdef0123456789abcdef0123456789";
    prefs.mode = PreferencesModeTag; prefs.lastfmTag = @"dirty-unpublished-source"; prefs.rows = 2;
    NSError *error = nil;
    NSString *paddedKey = [NSString stringWithFormat:@"  %@\n", key];
    CHECK([prefs saveLastfmAPIKey:paddedKey error:&error], @"save trimmed custom Last.fm key: %@", error);
    CHECK([prefs.lastfmAPIKey isEqual:key], @"custom key trims surrounding whitespace");
    CHECK([[NSData dataWithContentsOfFile:Path(@"settings.plist")] isEqual:published] &&
          [[NSData dataWithContentsOfFile:Path(@"legacy-settings.archive")] isEqual:local],
          @"credential-only key save cannot publish dirty source or local settings");
    NSDictionary *credentials = ReadPlist(Path(@"test-credentials.plist"));
    CHECK([credentials[@"lastfmAPIKey"] isEqual:key] && [credentials[@"accessToken"] isEqual:@"fixture-access-secret"],
          @"custom key round trip preserves Spotify credential");
    Preferences *helper = [Preferences new]; [helper reload];
    CHECK([helper.lastfmAPIKey isEqual:key] && helper.mode == PreferencesModeSpotifyLikedSongs && helper.rows == 6,
          @"helper restores key without unpublished source changes");
    Save(helper);
    CHECK(![ReadPlist(Path(@"settings.plist")).description containsString:key] &&
          ![ReadPlist(Path(@"legacy-settings.archive")).description containsString:key],
          @"custom Last.fm key excluded from archive and shared snapshot");
    UseRoot(Root(), YES); Preferences *host = [Preferences new]; host.lastfmAPIKey = key; [host reload];
    CHECK(host.lastfmAPIKey == nil && host.spotifyToken == nil, @"host snapshot clears every helper-only service credential");
    error = nil;
    CHECK(![host saveLastfmAPIKey:key error:&error] && error, @"host cannot alter Last.fm credentials");
    UseRoot(Root(), NO); error = nil;
    CHECK([helper saveLastfmAPIKey:@"" error:&error] && helper.lastfmAPIKey.length == 0, @"blank key restores bundled fallback");
    credentials = ReadPlist(Path(@"test-credentials.plist"));
    CHECK([credentials[@"accessToken"] isEqual:@"fixture-access-secret"] && [credentials[@"refreshToken"] isEqual:@"fixture-refresh-secret"],
          @"clearing Last.fm key preserves Spotify tokens");
    error = nil; CHECK([helper saveLastfmAPIKey:key error:&error], @"restore custom key");
    [helper clearSpotifyCredentials]; Save(helper);
    credentials = ReadPlist(Path(@"test-credentials.plist"));
    CHECK([credentials[@"lastfmAPIKey"] isEqual:key] && [credentials[@"accessToken"] length] == 0,
          @"Spotify credential clear preserves custom Last.fm key");
    helper = [Preferences new]; [helper reload];
    CHECK([helper.lastfmAPIKey isEqual:key], @"custom Last.fm key survives Spotify sign-out and restart");
    NSData *previousCredentials = [NSData dataWithContentsOfFile:Path(@"test-credentials.plist")];
    error = nil;
    NSString *oversized = [@"a" stringByPaddingToLength:513 withString:@"a" startingAtIndex:0];
    CHECK(![helper saveLastfmAPIKey:oversized error:&error] && error, @"oversized Last.fm key rejected");
    CHECK([helper.lastfmAPIKey isEqual:key] && [[NSData dataWithContentsOfFile:Path(@"test-credentials.plist")] isEqual:previousCredentials],
          @"invalid key leaves both memory and credentials unchanged");
    unichar controlCharacters[] = {'a', 1, 'b'};
    NSString *controlKey = [NSString stringWithCharacters:controlCharacters length:3];
    for (NSString *malformed in @[@"embedded space", @"embedded\nnewline", @"embedded\ttab", controlKey]) {
        error = nil;
        CHECK(![helper saveLastfmAPIKey:malformed error:&error] && error, @"malformed Last.fm key rejected");
        CHECK([helper.lastfmAPIKey isEqual:key] && [[NSData dataWithContentsOfFile:Path(@"test-credentials.plist")] isEqual:previousCredentials],
              @"malformed key cannot replace previous credential");
    }
    CHECK(unlink(Path(@"test-credentials.plist").fileSystemRepresentation) == 0 &&
          mkdir(Path(@"test-credentials.plist").fileSystemRepresentation, 0700) == 0, @"block test credential replacement");
    error = nil;
    CHECK(![helper saveLastfmAPIKey:@"0123456789abcdef0123456789abcdef" error:&error] && error, @"credential storage failure returned");
    CHECK([helper.lastfmAPIKey isEqual:key], @"failed key save restores previous in-memory key");
    CHECK(rmdir(Path(@"test-credentials.plist").fileSystemRepresentation) == 0, @"remove credential blocker");
    WritePrivateData(previousCredentials, Path(@"test-credentials.plist"));
    puts("PASS Last.fm key isolation, credential round trip, dirty settings, service clears and failed-write recovery");
}

static void TestValidation(NSString *suite) {
    UseRoot([suite stringByAppendingPathComponent:@"validation"], NO);
    Preferences *prefs = Fixture(); prefs.rows = NSIntegerMin; prefs.delays = NSIntegerMax;
    prefs.lastfmWeekly = -1; prefs.mode = (PreferencesMode)NSUIntegerMax;
    prefs.lastfmUser = [@"x" stringByPaddingToLength:300 withString:@"x" startingAtIndex:0];
    prefs.artworks = @[@"invalid-record", Art(@"javascript:invalid"), Art(@"https://example.test/valid")];
    Save(prefs);
    CHECK(prefs.rows == 2 && prefs.delays == 6 && prefs.lastfmWeekly == 0 && prefs.mode == PreferencesModeLastFmUser,
          @"invalid numeric values clamp safely");
    CHECK(prefs.lastfmUser.length == 255 && prefs.artworks.count == 1, @"strings bounded and invalid artwork removed");
    prefs.rows = NSIntegerMax; prefs.delays = NSIntegerMin; prefs.lastfmWeekly = NSIntegerMax; [prefs validate];
    CHECK(prefs.rows == 8 && prefs.delays == 1 && prefs.lastfmWeekly == 5, @"opposite numeric bounds clamp");
    NSMutableArray *art = [NSMutableArray new]; for (NSUInteger n = 0; n < 5010; n++) [art addObject:Art(@"https://example.test/cover")];
    prefs.artworks = art; [prefs validate]; CHECK(prefs.artworks.count == 5000, @"snapshot artwork bound");
    puts("PASS ranges, invalid records, string and artwork limits");
}

static int RunChild(NSString *mode, NSString *root, NSString *value, BOOL host) {
    NSTask *task = [NSTask new]; task.executableURL = [NSURL fileURLWithPath:executablePath];
    task.arguments = value ? @[mode, value] : @[mode];
    NSMutableDictionary *environment = NSProcessInfo.processInfo.environment.mutableCopy;
    environment[@"MUSAICFM_SETTINGS_ROOT"] = root;
    if (host) environment[@"MUSAICFM_READ_SHARED_SNAPSHOT"] = @"1";
    else [environment removeObjectForKey:@"MUSAICFM_READ_SHARED_SNAPSHOT"];
    task.environment = environment;
    NSError *error; CHECK([task launchAndReturnError:&error], @"launch subprocess: %@", error);
    [task waitUntilExit]; return task.terminationStatus;
}
static void TestProcesses(NSString *suite) {
    NSString *root = [suite stringByAppendingPathComponent:@"processes"];
    CHECK(RunChild(@"write", root, @"writer-one", NO) == 0, @"separate writer saves");
    CHECK(RunChild(@"read", root, @"writer-one", YES) == 0, @"separate host reads");
    CHECK(RunChild(@"reload", root, nil, YES) == 0, @"running host reloads another process's save");
    puts("PASS separate-process writer/host, live object reload and helper-quit persistence");
}
static void TestCorruptionAndPaths(NSString *suite) {
    UseRoot([suite stringByAppendingPathComponent:@"paths"], NO); Save(Fixture());
    NSData *valid = [NSData dataWithContentsOfFile:Path(@"settings.plist")];
    UseRoot(Root(), YES); Preferences *host = [Preferences new]; [host reload];
    for (NSData *invalid in @[[ @"not a plist" dataUsingEncoding:NSUTF8StringEncoding],
                              PlistData(@{@"schemaVersion": @999}),
                              PlistData(@{@"schemaVersion": @1, @"rows": @"bad"}),
                              [NSData data]]) {
        WritePrivateData(invalid, Path(@"settings.plist")); [host reload];
        CHECK(host.rows == 6 && host.artworks.count == 1 && host.lastPersistenceError != nil,
              @"corrupt replacement preserves last good snapshot and reports error");
    }
    WritePrivateData(valid, Path(@"settings.plist")); [host reload];
    CHECK(host.lastPersistenceError == nil && host.rows == 6, @"repaired snapshot clears prior error");
    CHECK(chmod(Path(@"settings.plist").fileSystemRepresentation, 0644) == 0, @"make file permissive");
    [host reload]; CHECK(host.lastPersistenceError && host.rows == 6, @"permissive file rejected");
    CHECK(chmod(Path(@"settings.plist").fileSystemRepresentation, 0600) == 0, @"restore file mode");
    CHECK(chmod(Root().fileSystemRepresentation, 0755) == 0, @"make directory permissive");
    [host reload]; CHECK(host.lastPersistenceError && host.rows == 6, @"permissive directory rejected");
    UseRoot(Root(), NO); NSError *error; CHECK(![Fixture() save:&error] && error, @"writer rejects permissive directory");
    CHECK(chmod(Root().fileSystemRepresentation, 0700) == 0, @"restore directory mode");
    UseRoot(Root(), YES);
    simulateForeignOwner = YES; [host reload];
    CHECK(host.lastPersistenceError && host.rows == 6, @"foreign ownership branch rejects directory (fstat fault injection)");
    UseRoot(Root(), NO); error = nil; CHECK(![Fixture() save:&error] && error, @"writer rejects foreign ownership");
    simulateForeignOwner = 2; UseRoot(Root(), YES); [host reload];
    CHECK(host.lastPersistenceError && host.rows == 6, @"foreign file ownership rejected (fstat fault injection)");
    simulateForeignOwner = NO;
    NSString *outside = [suite stringByAppendingPathComponent:@"untouched-target"];
    WritePrivateData([@"untouched" dataUsingEncoding:NSUTF8StringEncoding], outside);
    unlink(Path(@"settings.plist").fileSystemRepresentation);
    CHECK(symlink(outside.fileSystemRepresentation, Path(@"settings.plist").fileSystemRepresentation) == 0, @"create snapshot symlink");
    UseRoot(Root(), YES); [host reload]; CHECK(host.lastPersistenceError && host.rows == 6, @"snapshot symlink rejected");
    CHECK([[NSString stringWithContentsOfFile:outside encoding:NSUTF8StringEncoding error:nil] isEqual:@"untouched"], @"symlink target untouched");
    NSString *realRoot = Root(); NSString *linkRoot = [suite stringByAppendingPathComponent:@"directory-link"];
    CHECK(symlink(realRoot.fileSystemRepresentation, linkRoot.fileSystemRepresentation) == 0, @"create directory symlink");
    UseRoot(linkRoot, NO); error = nil; CHECK(![Fixture() save:&error] && error, @"writer rejects directory symlink");
    UseRoot(linkRoot, YES); [host reload]; CHECK(host.lastPersistenceError && host.rows == 6, @"reader rejects directory symlink");
    UseRoot(realRoot, YES); unlink(Path(@"settings.plist").fileSystemRepresentation);
    CHECK(mkdir(Path(@"settings.plist").fileSystemRepresentation, 0700) == 0, @"nonregular snapshot fixture");
    [host reload]; CHECK(host.lastPersistenceError && host.rows == 6, @"nonregular snapshot rejected");
    rmdir(Path(@"settings.plist").fileSystemRepresentation);
    CHECK(mkfifo(Path(@"settings.plist").fileSystemRepresentation, 0600) == 0, @"FIFO snapshot fixture");
    alarm(10); [host reload]; alarm(0);
    CHECK(host.lastPersistenceError && host.rows == 6, @"FIFO rejected without blocking before fstat");
    unlink(Path(@"settings.plist").fileSystemRepresentation);
    NSMutableData *large = [NSMutableData dataWithLength:8 * 1024 * 1024 + 1];
    WritePrivateData(large, Path(@"settings.plist")); [host reload];
    CHECK(host.lastPersistenceError && host.rows == 6, @"oversized snapshot rejected");
    puts("PASS corruption recovery, permissive paths, ownership, symlinks, nonregular and oversized snapshots");
}

int main(int argc, const char *argv[]) { @autoreleasepool {
    executablePath = [[NSString stringWithUTF8String:argv[0]] stringByStandardizingPath];
    InstallTripwires(); NSString *suite = Root();
    if (argc > 1) {
        NSString *mode = @(argv[1]); NSString *value = argc > 2 ? @(argv[2]) : nil;
        if ([mode isEqual:@"write"]) { Preferences *p = Fixture(); p.lastfmUser = value; Save(p); }
        else if ([mode isEqual:@"read"]) {
            Preferences *p = [Preferences new]; [p reload];
            CHECK(p.usesSharedSnapshot && [p.lastfmUser isEqual:value] && p.artworks.count == 1, @"cross-process snapshot read");
            CHECK(!p.spotifyToken && !p.spotifyRefresh && !p.spotifyCode, @"cross-process host excludes credentials");
        } else if ([mode isEqual:@"reload"]) {
            Preferences *p = [Preferences new]; [p reload];
            CHECK([p.lastfmUser isEqual:@"writer-one"], @"initial process snapshot");
            CHECK(RunChild(@"write", Root(), @"writer-two", NO) == 0, @"second process update");
            [p reload]; CHECK([p.lastfmUser isEqual:@"writer-two"], @"existing host object observes updated file");
        } else CHECK(NO, @"unknown command");
        CHECK(keychainCalls == 0, @"no Security calls from DEBUG storage path"); return 0;
    }
    TestSnapshots(suite); TestLegacy(suite); TestImport(suite); TestKeychainFailures(); TestArtworkProvenance(suite); TestCredentialCommitOrdering(suite); TestLastfmCredentialIsolation(suite); TestValidation(suite); TestProcesses(suite); TestCorruptionAndPaths(suite);
    CHECK(keychainCalls == 0, @"no real Keychain calls");
    printf("PASS %lu preferences assertions; real defaults/Keychain calls: 0\n", (unsigned long)assertions);
    return 0;
} }
