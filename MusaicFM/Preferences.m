@import ScreenSaver;
@import Security;
@import LocalAuthentication;
#import "Preferences.h"
#import "Artwork.h"
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <CommonCrypto/CommonDigest.h>
#import <math.h>

NSString *const MusaicFMPreferencesDidChangeNotification = @"com.obrhoff.MusaicFM.preferencesDidChange";
NSString *const MusaicFMSpotifyCredentialsDidChangeNotification = @"com.obrhoff.MusaicFM.spotifyCredentialsDidChange";
static NSString *const ModuleName = @"com.obrhoff.musaicfm.preferences";
static NSString *const CredentialService = @"com.obrhoff.MusaicFM.spotify";
static const NSUInteger MaximumSnapshotBytes = 8 * 1024 * 1024;
static const NSUInteger MaximumSourceCacheEntries = 8;
static const NSUInteger MaximumSourceCacheRecords = 10000;
static const NSUInteger MaximumSourceCacheEstimatedBytes = 4 * 1024 * 1024;
static const NSTimeInterval ArtworkFreshnessInterval = 15 * 60;
static const NSTimeInterval ArtworkFailureCooldown = 60;
static BOOL FiniteArtworkCacheDate(id value) {
    return [value isKindOfClass:NSDate.class] && isfinite([value timeIntervalSinceReferenceDate]);
}

@interface Preferences ()
@property (nonatomic, readwrite) BOOL usesSharedSnapshot;
@property (nonatomic, readwrite, strong) NSError *lastPersistenceError;
@property (nonatomic, strong) NSError *credentialLoadError;
@property (nonatomic) BOOL credentialsCleared;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *sourceArtworkCache;
@property (nonatomic, strong) NSMutableDictionary<NSString *, NSDictionary *> *sourceArtworkFailures;
@property (nonatomic, copy) NSData *lastWrittenHelperArchive;
@property (nonatomic, copy) NSData *lastWrittenSnapshot;
@end

@implementation Preferences
+ (BOOL)supportsSecureCoding { return YES; }

+ (NSString *)testDirectory {
#if DEBUG
    NSString *path = NSProcessInfo.processInfo.environment[@"MUSAICFM_SETTINGS_ROOT"] ?:
        [[NSBundle bundleForClass:self] objectForInfoDictionaryKey:@"MusaicFMDebugSettingsRoot"];
    if (path.isAbsolutePath) return path;
#endif
    return nil;
}

+ (BOOL)isScreenSaverHost {
#if DEBUG
    if ([NSProcessInfo.processInfo.environment[@"MUSAICFM_READ_SHARED_SNAPSHOT"] boolValue]) return YES;
#endif
    return [NSBundle.mainBundle.bundleIdentifier hasPrefix:@"com.apple.ScreenSaver"] ||
           [NSProcessInfo.processInfo.processName containsString:@"legacyScreenSaver"];
}

+ (NSURL *)sharedSnapshotURL {
    NSString *directory = self.testDirectory ?: [NSString stringWithFormat:@"/Users/Shared/MusaicFM-%u", geteuid()];
    return [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:@"settings.plist"]];
}

+ (NSError *)storageError:(NSString *)description code:(NSInteger)code {
    return [NSError errorWithDomain:@"com.obrhoff.MusaicFM.Settings" code:code
                          userInfo:@{NSLocalizedDescriptionKey: description}];
}

// Never take over a path precreated by another user or follow a symlink.
+ (int)openDirectoryForWriting:(BOOL)writing error:(NSError **)error {
    NSString *path = self.sharedSnapshotURL.URLByDeletingLastPathComponent.path;
    if (writing && mkdir(path.fileSystemRepresentation, 0700) != 0 && errno != EEXIST) {
        if (error) *error = [self storageError:@"Could not create the private screensaver settings folder." code:errno];
        return -1;
    }
    int fd = open(path.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    if (fd < 0) {
        if (error && errno != ENOENT) *error = [self storageError:@"Could not open the private screensaver settings folder." code:errno];
        return -1;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISDIR(st.st_mode) || st.st_uid != geteuid() || (st.st_mode & 0077)) {
        close(fd);
        if (error) *error = [self storageError:@"The screensaver settings folder has an unexpected owner or permissions." code:EPERM];
        return -1;
    }
    return fd;
}

+ (NSData *)readPrivateFile:(NSString *)name error:(NSError **)error {
    int directory = [self openDirectoryForWriting:NO error:error];
    if (directory < 0) return nil;
    int fd = openat(directory, name.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
    int openError = errno;
    close(directory);
    if (fd < 0) {
        if (error && openError != ENOENT) *error = [self storageError:@"Could not read saved screensaver settings." code:openError];
        return nil;
    }
    struct stat st;
    if (fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_uid != geteuid() ||
        (st.st_mode & 0077) || st.st_size < 1 || st.st_size > MaximumSnapshotBytes) {
        close(fd);
        if (error) *error = [self storageError:@"Saved screensaver settings failed validation." code:EINVAL];
        return nil;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
    NSUInteger offset = 0;
    while (offset < data.length) {
        ssize_t count = read(fd, (char *)data.mutableBytes + offset, data.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        offset += (NSUInteger)count;
    }
    close(fd);
    if (offset != data.length) {
        if (error) *error = [self storageError:@"Saved screensaver settings could not be read completely." code:EIO];
        return nil;
    }
    return data;
}

+ (BOOL)writePrivateData:(NSData *)data name:(NSString *)name error:(NSError **)error {
    if (!data || data.length > MaximumSnapshotBytes) {
        if (error) *error = [self storageError:@"Saved settings exceed the supported size." code:EFBIG];
        return NO;
    }
    int directory = [self openDirectoryForWriting:YES error:error];
    if (directory < 0) return NO;
    NSString *temporary = [@".settings-" stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd = openat(directory, temporary.fileSystemRepresentation,
                    O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) {
        int code = errno;
        close(directory);
        if (error) *error = [self storageError:@"Could not prepare saved screensaver settings." code:code];
        return NO;
    }
    NSUInteger offset = 0;
    while (offset < data.length) {
        ssize_t count = write(fd, (const char *)data.bytes + offset, data.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        offset += (NSUInteger)count;
    }
    BOOL success = offset == data.length && fsync(fd) == 0;
    close(fd);
    if (success) success = renameat(directory, temporary.fileSystemRepresentation, directory, name.fileSystemRepresentation) == 0;
    if (!success) {
        unlinkat(directory, temporary.fileSystemRepresentation, 0);
        if (error) *error = [self storageError:@"Could not save screensaver settings. Your previous settings are preserved." code:EIO];
    }
    close(directory);
    return success;
}

+ (BOOL)restorePrivateData:(NSData *)data replacingWrittenData:(NSData *)written name:(NSString *)name error:(NSError **)error {
    if (!written) return YES; // This transaction never committed this store.
    NSError *readError;
    NSData *current = [self readPrivateFile:name error:&readError];
    if (readError) { if (error) *error = readError; return NO; }
    if ((data && [current isEqual:data]) || (!data && !current)) return YES;
    if (![current isEqual:written]) {
        if (error) *error = [self storageError:@"Another Preferences writer changed saved settings during the refresh. Reopen Preferences before saving again." code:EBUSY];
        return NO;
    }
    if (data) return [self writePrivateData:data name:name error:error];
    int directory = [self openDirectoryForWriting:NO error:error];
    if (directory < 0) return NO;
    struct stat info;
    BOOL safe = fstatat(directory, name.fileSystemRepresentation, &info, AT_SYMLINK_NOFOLLOW) == 0 &&
        S_ISREG(info.st_mode) && info.st_uid == geteuid() && !(info.st_mode & 0077);
    BOOL success = safe && unlinkat(directory, name.fileSystemRepresentation, 0) == 0;
    close(directory);
    if (!success && error) *error = [self storageError:@"Previous screensaver settings could not be restored completely." code:EIO];
    return success;
}

- (instancetype)init {
    if ((self = [super init])) {
        _rows = 4; _delays = 5;
        _artworkChangesMinimum = 5; _artworkChangesMaximum = 10;
        _artworkTransitionStyles = MusaicArtworkTransitionAll;
        _lastfmUser = @"obrhoff"; _lastfmTag = @"HipHop";
        _artworks = @[];
        _appleMusicPlaylistID = @""; _appleMusicPlaylistName = @""; _appleMusicLibraryID = @"";
        _appleMusicLimit = 5000;
        _sourceArtworkCache = [NSMutableDictionary dictionary];
        _sourceArtworkFailures = [NSMutableDictionary dictionary];
    }
    return self;
}

- (instancetype)initWithCoder:(NSCoder *)decoder {
    if ((self = [self init])) {
        _lastfmUser = [decoder decodeObjectOfClass:NSString.class forKey:@"lastfmUser"] ?: _lastfmUser;
        _lastfmTag = [decoder decodeObjectOfClass:NSString.class forKey:@"lastfmTag"] ?: _lastfmTag;
        if ([decoder containsValueForKey:@"rows"]) _rows = [decoder decodeIntegerForKey:@"rows"];
        if ([decoder containsValueForKey:@"delays"]) _delays = [decoder decodeIntegerForKey:@"delays"];
        if ([decoder containsValueForKey:@"artworkChangesMinimum"]) _artworkChangesMinimum = [decoder decodeIntegerForKey:@"artworkChangesMinimum"];
        if ([decoder containsValueForKey:@"artworkChangesMaximum"]) _artworkChangesMaximum = [decoder decodeIntegerForKey:@"artworkChangesMaximum"];
        if ([decoder containsValueForKey:@"artworkTransitionStyles"]) _artworkTransitionStyles = (NSUInteger)[decoder decodeIntegerForKey:@"artworkTransitionStyles"];
        if (!Preferences.isScreenSaverHost && [decoder containsValueForKey:@"sourceArtworkCache"]) {
            NSSet *classes = [NSSet setWithObjects:NSDictionary.class, NSArray.class, Artwork.class, NSString.class, NSURL.class, NSDate.class, NSNumber.class, nil];
            NSDictionary *cache = [decoder decodeObjectOfClasses:classes forKey:@"sourceArtworkCache"];
            if ([cache isKindOfClass:NSDictionary.class]) _sourceArtworkCache = cache.mutableCopy;
        }
        _mode = [decoder decodeIntegerForKey:@"mode"];
        _lastfmWeekly = [decoder decodeIntegerForKey:@"lastfmWeekly"];
        _artworks = [decoder decodeObjectOfClasses:[NSSet setWithObjects:NSArray.class, Artwork.class, NSString.class, NSURL.class, nil] forKey:@"artworks"] ?: @[];
        if ([decoder containsValueForKey:@"artworkSourceIdentifier"]) _artworkSourceIdentifier = [decoder decodeObjectOfClass:NSString.class forKey:@"artworkSourceIdentifier"];
        if ([decoder containsValueForKey:@"appleMusicPlaylistID"]) _appleMusicPlaylistID = [decoder decodeObjectOfClass:NSString.class forKey:@"appleMusicPlaylistID"] ?: @"";
        if ([decoder containsValueForKey:@"appleMusicPlaylistName"]) _appleMusicPlaylistName = [decoder decodeObjectOfClass:NSString.class forKey:@"appleMusicPlaylistName"] ?: @"";
        if ([decoder containsValueForKey:@"appleMusicLibraryID"]) _appleMusicLibraryID = [decoder decodeObjectOfClass:NSString.class forKey:@"appleMusicLibraryID"] ?: @"";
        if ([decoder containsValueForKey:@"appleMusicLimit"]) _appleMusicLimit = [decoder decodeIntegerForKey:@"appleMusicLimit"];
        // Legacy values are read only to migrate them into the helper's Keychain.
        if ([decoder containsValueForKey:@"spotifyToken"]) _spotifyToken = [decoder decodeObjectOfClass:NSString.class forKey:@"spotifyToken"];
        if ([decoder containsValueForKey:@"spotifyRefresh"]) _spotifyRefresh = [decoder decodeObjectOfClass:NSString.class forKey:@"spotifyRefresh"];
        if ([decoder containsValueForKey:@"spotifyCode"]) _spotifyCode = [decoder decodeObjectOfClass:NSString.class forKey:@"spotifyCode"];
        if ([decoder containsValueForKey:@"spotifyUsesPKCE"]) _spotifyUsesPKCE = [decoder decodeBoolForKey:@"spotifyUsesPKCE"];
        [self validate];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)encoder {
    [encoder encodeObject:self.lastfmUser forKey:@"lastfmUser"];
    [encoder encodeObject:self.lastfmTag forKey:@"lastfmTag"];
    [encoder encodeObject:self.artworks forKey:@"artworks"];
    [encoder encodeObject:self.artworkSourceIdentifier forKey:@"artworkSourceIdentifier"];
    [encoder encodeObject:self.appleMusicPlaylistID forKey:@"appleMusicPlaylistID"];
    [encoder encodeObject:self.appleMusicPlaylistName forKey:@"appleMusicPlaylistName"];
    [encoder encodeObject:self.appleMusicLibraryID forKey:@"appleMusicLibraryID"];
    [encoder encodeInteger:self.appleMusicLimit forKey:@"appleMusicLimit"];
    [encoder encodeInteger:self.rows forKey:@"rows"];
    [encoder encodeInteger:self.delays forKey:@"delays"];
    [encoder encodeInteger:self.artworkChangesMinimum forKey:@"artworkChangesMinimum"];
    [encoder encodeInteger:self.artworkChangesMaximum forKey:@"artworkChangesMaximum"];
    [encoder encodeInteger:(NSInteger)self.artworkTransitionStyles forKey:@"artworkTransitionStyles"];
    if (!Preferences.isScreenSaverHost) [encoder encodeObject:self.sourceArtworkCache forKey:@"sourceArtworkCache"];
    [encoder encodeInteger:self.mode forKey:@"mode"];
    [encoder encodeInteger:self.lastfmWeekly forKey:@"lastfmWeekly"];
    [encoder encodeBool:self.spotifyUsesPKCE forKey:@"spotifyUsesPKCE"];
    // New archives deliberately exclude tokens and the one-time auth code.
}

- (void)validate {
    self.rows = MIN(8, MAX(2, self.rows));
    self.delays = MIN(6, MAX(1, self.delays));
    self.artworkChangesMinimum = MIN(50, MAX(1, self.artworkChangesMinimum));
    self.artworkChangesMaximum = MAX(self.artworkChangesMinimum, MIN(50, MAX(1, self.artworkChangesMaximum)));
    self.artworkTransitionStyles &= MusaicArtworkTransitionAll;
    if (!self.artworkTransitionStyles) self.artworkTransitionStyles = MusaicArtworkTransitionAll;
    if (self.mode > PreferencesModeAppleMusicRecentlyPlayed || self.mode == PreferencesModeSpotifyArtists) self.mode = PreferencesModeLastFmUser;
    self.appleMusicLimit = MIN(5000, MAX(1, self.appleMusicLimit));
    if (![self.appleMusicPlaylistID isKindOfClass:NSString.class] || self.appleMusicPlaylistID.length > 255) self.appleMusicPlaylistID = @"";
    if (![self.appleMusicPlaylistName isKindOfClass:NSString.class] || self.appleMusicPlaylistName.length > 1024) self.appleMusicPlaylistName = @"";
    if (![self.appleMusicLibraryID isKindOfClass:NSString.class] || self.appleMusicLibraryID.length > 256) self.appleMusicLibraryID = @"";
    self.lastfmWeekly = MIN(5, MAX(0, self.lastfmWeekly));
    if (![self.lastfmUser isKindOfClass:NSString.class]) self.lastfmUser = @"obrhoff";
    if (![self.lastfmTag isKindOfClass:NSString.class]) self.lastfmTag = @"HipHop";
    if (self.lastfmUser.length > 255) self.lastfmUser = [self.lastfmUser substringToIndex:255];
    if (self.lastfmTag.length > 255) self.lastfmTag = [self.lastfmTag substringToIndex:255];
    NSMutableArray *valid = [NSMutableArray new];
    if ([self.artworks isKindOfClass:NSArray.class]) {
        for (id item in self.artworks) {
            if (![item isKindOfClass:Artwork.class]) continue;
            Artwork *artwork = item;
            if (![artwork.artworkUrl isKindOfClass:NSURL.class] || !artwork.artworkUrl.absoluteString.length) continue;
            if (![@[@"https", @"http", @"file"] containsObject:artwork.artworkUrl.scheme.lowercaseString]) continue;
            [valid addObject:artwork];
            if (valid.count == 5000) break;
        }
    }
    self.artworks = valid.copy;
    [self pruneSourceArtworkCache];
}

+ (BOOL)validArtworkCacheSource:(id)source {
    if (![source isKindOfClass:NSString.class] || ![source length] || [source length] > 2048) return NO;
    return [source hasPrefix:@"lastfm:user:"] || [source hasPrefix:@"lastfm:tag:"] ||
           [source hasPrefix:@"spotify:"] || [source hasPrefix:@"applemusic:v1:"];
}

+ (NSUInteger)estimatedArtworkCacheBytes:(NSArray *)artworks {
    NSUInteger bytes = 256;
    for (Artwork *artwork in artworks) {
        bytes += 128 + [artwork.artworkUrl.absoluteString lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if ([artwork.album isKindOfClass:NSString.class]) bytes += [artwork.album lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
        if ([artwork.artist isKindOfClass:NSString.class]) bytes += [artwork.artist lengthOfBytesUsingEncoding:NSUTF8StringEncoding];
    }
    return bytes;
}

+ (BOOL)validArtworkCacheRecords:(id)artworks {
    if (![artworks isKindOfClass:NSArray.class] || [artworks count] > 5000) return NO;
    for (id item in artworks) {
        if (![item isKindOfClass:Artwork.class]) return NO;
        Artwork *artwork = item;
        if (![artwork.artworkUrl isKindOfClass:NSURL.class] || !artwork.artworkUrl.absoluteString.length ||
            artwork.artworkUrl.absoluteString.length > 8192 ||
            ![@[@"http", @"https", @"file"] containsObject:artwork.artworkUrl.scheme.lowercaseString]) return NO;
        if ((artwork.album && (![artwork.album isKindOfClass:NSString.class] || artwork.album.length > 4096)) ||
            (artwork.artist && (![artwork.artist isKindOfClass:NSString.class] || artwork.artist.length > 4096))) return NO;
    }
    return YES;
}

- (void)removeLeastRecentlyUsedSourceCacheEntry {
    NSString *oldest;
    for (NSString *source in self.sourceArtworkCache) {
        NSDate *date = self.sourceArtworkCache[source][@"lastAccess"];
        NSDate *previous = oldest ? self.sourceArtworkCache[oldest][@"lastAccess"] : nil;
        if (!oldest || [date compare:previous] == NSOrderedAscending ||
            ([date isEqual:previous] && [source compare:oldest] == NSOrderedAscending)) oldest = source;
    }
    if (oldest) [self.sourceArtworkCache removeObjectForKey:oldest];
}

- (void)pruneSourceArtworkCache {
    NSMutableDictionary *valid = [NSMutableDictionary dictionary];
    NSDate *now = NSDate.date;
    if ([self.sourceArtworkCache isKindOfClass:NSDictionary.class] && !Preferences.isScreenSaverHost && !self.usesSharedSnapshot) {
        for (id source in self.sourceArtworkCache) {
            id value = self.sourceArtworkCache[source];
            if (![Preferences validArtworkCacheSource:source] || ![value isKindOfClass:NSDictionary.class]) continue;
            NSArray *artworks = value[@"artworks"];
            NSDate *fetched = value[@"fetchedAt"], *accessed = value[@"lastAccess"];
            if (!FiniteArtworkCacheDate(fetched) || [fetched timeIntervalSinceDate:now] > 60 ||
                ![Preferences validArtworkCacheRecords:artworks]) continue;
            if (!FiniteArtworkCacheDate(accessed) || [accessed timeIntervalSinceDate:now] > 60) accessed = fetched;
            valid[source] = @{@"artworks": artworks.copy, @"fetchedAt": fetched, @"lastAccess": accessed};
        }
    }
    self.sourceArtworkCache = valid;
    for (;;) {
        NSUInteger records = 0, bytes = 0;
        for (NSString *source in self.sourceArtworkCache) {
            NSArray *artworks = self.sourceArtworkCache[source][@"artworks"];
            records += artworks.count;
            bytes += [source lengthOfBytesUsingEncoding:NSUTF8StringEncoding] + [Preferences estimatedArtworkCacheBytes:artworks];
        }
        if (self.sourceArtworkCache.count <= MaximumSourceCacheEntries && records <= MaximumSourceCacheRecords && bytes <= MaximumSourceCacheEstimatedBytes) break;
        [self removeLeastRecentlyUsedSourceCacheEntry];
    }
}

+ (BOOL)cachedArtworkFilesAreAvailable:(NSArray *)artworks {
    BOOL needsFiles = NO;
    for (Artwork *artwork in artworks) if (artwork.artworkUrl.isFileURL) { needsFiles = YES; break; }
    if (!needsFiles) return YES;
    int parent = [self openDirectoryForWriting:NO error:nil];
    if (parent < 0) return NO;
    int directory = openat(parent, "artwork", O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    close(parent);
    struct stat info;
    if (directory < 0 || fstat(directory, &info) != 0 || !S_ISDIR(info.st_mode) || info.st_uid != geteuid() || (info.st_mode & 0077)) {
        if (directory >= 0) close(directory);
        return NO;
    }
    NSString *expectedParent = [[self.sharedSnapshotURL.URLByDeletingLastPathComponent.path stringByAppendingPathComponent:@"artwork"] stringByStandardizingPath];
    BOOL valid = YES;
    NSUInteger verifiedBytes = 0;
    NSMutableSet<NSString *> *verifiedNames = [NSMutableSet set];
    for (Artwork *artwork in artworks) {
        NSURL *url = artwork.artworkUrl;
        if (!url.isFileURL) continue;
        NSString *name = url.lastPathComponent;
        if (!name.length || ![url.URLByDeletingLastPathComponent.path.stringByStandardizingPath isEqualToString:expectedParent] ||
            fstatat(directory, name.fileSystemRepresentation, &info, AT_SYMLINK_NOFOLLOW) != 0 ||
            !S_ISREG(info.st_mode) || info.st_uid != geteuid() || (info.st_mode & 0077) ||
            info.st_nlink != 1 || info.st_size < 1 || info.st_size > 4 * 1024 * 1024) { valid = NO; break; }
        if ([verifiedNames containsObject:name]) continue;
        verifiedBytes += (NSUInteger)info.st_size;
        if (verifiedBytes > 512ULL * 1024 * 1024) { valid = NO; break; }
        NSString *stem = name.stringByDeletingPathExtension;
        NSCharacterSet *notHex = [[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"] invertedSet];
        if (![name.pathExtension isEqualToString:@"jpg"] || stem.length != CC_SHA256_DIGEST_LENGTH * 2 ||
            [stem rangeOfCharacterFromSet:notHex].location != NSNotFound) { valid = NO; break; }
        int file = openat(directory, name.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC);
        struct stat opened;
        if (file < 0 || fstat(file, &opened) != 0 || opened.st_dev != info.st_dev || opened.st_ino != info.st_ino ||
            opened.st_size != info.st_size || !S_ISREG(opened.st_mode) || opened.st_uid != geteuid() ||
            (opened.st_mode & 0077) || opened.st_nlink != 1) {
            if (file >= 0) close(file); valid = NO; break;
        }
        CC_SHA256_CTX hash;
        CC_SHA256_Init(&hash);
        unsigned char buffer[16384];
        ssize_t count; off_t bytes = 0;
        while ((count = read(file, buffer, sizeof(buffer))) != 0) {
            if (count < 0 && errno == EINTR) continue;
            if (count < 0) break;
            bytes += count;
            if (bytes > opened.st_size) break;
            CC_SHA256_Update(&hash, buffer, (CC_LONG)count);
        }
        close(file);
        if (count < 0 || bytes != opened.st_size) { valid = NO; break; }
        unsigned char digest[CC_SHA256_DIGEST_LENGTH];
        CC_SHA256_Final(digest, &hash);
        NSMutableString *actual = [NSMutableString string];
        for (NSUInteger index = 0; index < sizeof(digest); index++) [actual appendFormat:@"%02x", digest[index]];
        if (![actual isEqualToString:stem]) { valid = NO; break; }
        [verifiedNames addObject:name];
    }
    close(directory);
    return valid;
}

- (NSArray *)cachedArtworkForSourceIdentifier:(NSString *)source {
    if (![Preferences validArtworkCacheSource:source] || self.usesSharedSnapshot || Preferences.isScreenSaverHost) return nil;
    NSDictionary *entry = self.sourceArtworkCache[source];
    NSArray *artworks = entry[@"artworks"];
    if (!entry || ![Preferences cachedArtworkFilesAreAvailable:artworks]) return nil;
    NSMutableDictionary *accessed = entry.mutableCopy;
    accessed[@"lastAccess"] = NSDate.date;
    self.sourceArtworkCache[source] = accessed.copy;
    return artworks;
}

- (NSArray *)freshArtworkForSourceIdentifier:(NSString *)source now:(NSDate *)now {
    NSDate *fetched = [self artworkLastSuccessForSourceIdentifier:source];
    if (!FiniteArtworkCacheDate(now) || !fetched) return nil;
    NSTimeInterval age = [now timeIntervalSinceDate:fetched];
    if (age < -60 || age >= ArtworkFreshnessInterval) return nil;
    return [self cachedArtworkForSourceIdentifier:source];
}

- (NSDate *)artworkLastSuccessForSourceIdentifier:(NSString *)source {
    if (![Preferences validArtworkCacheSource:source] || self.usesSharedSnapshot || Preferences.isScreenSaverHost) return nil;
    NSDate *date = self.sourceArtworkCache[source][@"fetchedAt"];
    return FiniteArtworkCacheDate(date) ? date : nil;
}

- (NSDate *)retryAfterForSourceIdentifier:(NSString *)source now:(NSDate *)now {
    if (![Preferences validArtworkCacheSource:source] || !FiniteArtworkCacheDate(now)) return nil;
    NSDate *failed = self.sourceArtworkFailures[source][@"failedAt"];
    if (!FiniteArtworkCacheDate(failed)) { [self.sourceArtworkFailures removeObjectForKey:source]; return nil; }
    NSTimeInterval age = [now timeIntervalSinceDate:failed];
    if (age < -60 || age >= ArtworkFailureCooldown) { [self.sourceArtworkFailures removeObjectForKey:source]; return nil; }
    return [failed dateByAddingTimeInterval:ArtworkFailureCooldown];
}

- (void)noteArtworkSuccess:(NSArray *)artworks forSourceIdentifier:(NSString *)source atDate:(NSDate *)date {
    if (Preferences.isScreenSaverHost || self.usesSharedSnapshot || ![Preferences validArtworkCacheSource:source] ||
        !FiniteArtworkCacheDate(date) || date.timeIntervalSinceNow > 60 || ![Preferences validArtworkCacheRecords:artworks]) return;
    self.sourceArtworkCache[source] = @{@"artworks": artworks.copy, @"fetchedAt": date, @"lastAccess": NSDate.date};
    [self.sourceArtworkFailures removeObjectForKey:source];
    [self pruneSourceArtworkCache];
}

- (void)noteArtworkFailure:(NSError *)error forSourceIdentifier:(NSString *)source atDate:(NSDate *)date {
    if (Preferences.isScreenSaverHost || self.usesSharedSnapshot || ![error isKindOfClass:NSError.class] ||
        ![Preferences validArtworkCacheSource:source] || !FiniteArtworkCacheDate(date) || date.timeIntervalSinceNow > 60) return;
    if (([error.domain isEqual:NSURLErrorDomain] && error.code == NSURLErrorCancelled) ||
        ([error.domain isEqual:NSCocoaErrorDomain] && error.code == NSUserCancelledError) ||
        ([error.domain isEqual:@"com.obrhoff.MusaicFM.AppleMusicLibrary"] && error.code == 5)) return;
    self.sourceArtworkFailures[source] = @{@"failedAt": date};
    for (NSString *key in self.sourceArtworkFailures.allKeys.copy)
        if (!FiniteArtworkCacheDate(self.sourceArtworkFailures[key][@"failedAt"]) ||
            [date timeIntervalSinceDate:self.sourceArtworkFailures[key][@"failedAt"]] >= ArtworkFailureCooldown) [self.sourceArtworkFailures removeObjectForKey:key];
    while (self.sourceArtworkFailures.count > 32) {
        NSString *oldest = [self.sourceArtworkFailures.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
            return [self.sourceArtworkFailures[a][@"failedAt"] compare:self.sourceArtworkFailures[b][@"failedAt"]];
        }].firstObject;
        [self.sourceArtworkFailures removeObjectForKey:oldest];
    }
}

- (void)invalidateArtworkCacheForSourcePrefix:(NSString *)prefix {
    if (![prefix isKindOfClass:NSString.class] || !prefix.length) return;
    for (NSString *source in self.sourceArtworkCache.allKeys.copy) if ([source hasPrefix:prefix]) [self.sourceArtworkCache removeObjectForKey:source];
    for (NSString *source in self.sourceArtworkFailures.allKeys.copy) if ([source hasPrefix:prefix]) [self.sourceArtworkFailures removeObjectForKey:source];
}

- (BOOL)saveRefreshedArtworks:(NSArray *)artworks forSourceIdentifier:(NSString *)source atDate:(NSDate *)date error:(NSError **)error {
    if (Preferences.isScreenSaverHost || self.usesSharedSnapshot || ![source isEqual:self.selectedSourceIdentifier]) {
        if (error) *error = [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil];
        return NO;
    }
    // A later snapshot or credential failure can follow a successful helper
    // archive write. Capture both nonsecret stores before this transaction so
    // a failed refresh cannot leave a newly fresh cache on disk.
    NSError *captureError;
    NSData *previousArchive;
    id previousDefaults;
    if (Preferences.testDirectory) previousArchive = [Preferences readPrivateFile:@"legacy-settings.archive" error:&captureError];
    else previousDefaults = [[ScreenSaverDefaults defaultsForModuleWithName:ModuleName] objectForKey:@"settings"];
    NSData *previousSnapshot = [Preferences readPrivateFile:@"settings.plist" error:&captureError];
    if (captureError) { if (error) *error = captureError; return NO; }
    NSArray *previousArtworks = self.artworks;
    NSString *previousSource = self.artworkSourceIdentifier;
    NSDictionary *previousCache = self.sourceArtworkCache.copy, *previousFailures = self.sourceArtworkFailures.copy;
    self.artworks = artworks;
    self.artworkSourceIdentifier = source;
    [self noteArtworkSuccess:artworks forSourceIdentifier:source atDate:date];
    NSError *saveError;
    if ([self save:&saveError]) return YES;
    self.artworks = previousArtworks; self.artworkSourceIdentifier = previousSource;
    self.sourceArtworkCache = previousCache.mutableCopy; self.sourceArtworkFailures = previousFailures.mutableCopy;
    NSError *restoreError;
    BOOL restoredArchive;
    if (Preferences.testDirectory) restoredArchive = [Preferences restorePrivateData:previousArchive replacingWrittenData:self.lastWrittenHelperArchive name:@"legacy-settings.archive" error:&restoreError];
    else {
        ScreenSaverDefaults *defaults = [ScreenSaverDefaults defaultsForModuleWithName:ModuleName];
        id current = [defaults objectForKey:@"settings"];
        restoredArchive = !self.lastWrittenHelperArchive || [current isEqual:previousDefaults];
        if (!restoredArchive && [current isEqual:self.lastWrittenHelperArchive]) {
            if (previousDefaults) [defaults setObject:previousDefaults forKey:@"settings"];
            else [defaults removeObjectForKey:@"settings"];
            restoredArchive = [defaults synchronize];
        }
    }
    BOOL restoredSnapshot = [Preferences restorePrivateData:previousSnapshot replacingWrittenData:self.lastWrittenSnapshot name:@"settings.plist" error:&restoreError];
    self.lastPersistenceError = restoredArchive && restoredSnapshot ? saveError : restoreError ?:
        [Preferences storageError:@"The refresh failed and previous settings could not be restored completely. Reopen Preferences before saving again." code:EIO];
    if (error) *error = self.lastPersistenceError;
    return NO;
}

- (NSDictionary *)snapshot {
    NSMutableArray *artwork = [NSMutableArray new];
    for (Artwork *item in self.artworks) {
        [artwork addObject:@{@"image": item.artworkUrl.absoluteString,
                             @"album": [item.album isKindOfClass:NSString.class] ? item.album : @"",
                             @"artist": [item.artist isKindOfClass:NSString.class] ? item.artist : @""}];
    }
    return @{@"schemaVersion": @1, @"updatedAt": NSDate.date,
             @"rows": @(self.rows), @"delays": @(self.delays), @"mode": @(self.mode),
             @"artworkChangesMinimum": @(self.artworkChangesMinimum), @"artworkChangesMaximum": @(self.artworkChangesMaximum),
             @"artworkTransitionStyles": @(self.artworkTransitionStyles),
             @"lastfmWeekly": @(self.lastfmWeekly), @"lastfmUser": self.lastfmUser,
             @"lastfmTag": self.lastfmTag, @"artworks": artwork,
             @"artworkSource": self.artworkSourceIdentifier ?: @"",
             @"appleMusicPlaylistID": self.appleMusicPlaylistID, @"appleMusicLibraryID": self.appleMusicLibraryID,
             @"appleMusicLimit": @(self.appleMusicLimit)};
}

- (NSString *)selectedSourceIdentifier {
    if (self.mode == PreferencesModeLastFmUser) return [NSString stringWithFormat:@"lastfm:user:%@:%ld", self.lastfmUser, (long)self.lastfmWeekly];
    if (self.mode == PreferencesModeTag) return [NSString stringWithFormat:@"lastfm:tag:%@", self.lastfmTag];
    if (self.mode >= PreferencesModeAppleMusicLibrary && self.mode <= PreferencesModeAppleMusicRecentlyPlayed)
        return [NSString stringWithFormat:@"applemusic:v1:%lu:%@:%@:%ld", (unsigned long)self.mode,
            self.appleMusicLibraryID ?: @"", self.mode == PreferencesModeAppleMusicPlaylist ? self.appleMusicPlaylistID ?: @"" : @"", (long)self.appleMusicLimit];
    return [NSString stringWithFormat:@"spotify:%lu", (unsigned long)self.mode];
}

- (BOOL)applySnapshot:(NSData *)data {
    if (!data) return NO;
    id object = [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:nil error:nil];
    if (![object isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *dict = object;
    if (![dict[@"schemaVersion"] isEqual:@1]) return NO;
    for (NSString *key in @[@"rows", @"delays", @"mode", @"lastfmWeekly"]) if (![dict[key] isKindOfClass:NSNumber.class]) return NO;
    for (NSString *key in @[@"artworkChangesMinimum", @"artworkChangesMaximum"])
        if (dict[key] && ![dict[key] isKindOfClass:NSNumber.class]) return NO;
    if (dict[@"artworkTransitionStyles"] && ![dict[@"artworkTransitionStyles"] isKindOfClass:NSNumber.class]) return NO;
    if (![dict[@"lastfmUser"] isKindOfClass:NSString.class] || ![dict[@"lastfmTag"] isKindOfClass:NSString.class] ||
        ![dict[@"artworks"] isKindOfClass:NSArray.class]) return NO;
    NSMutableArray *artworks = [NSMutableArray new];
    for (id value in dict[@"artworks"]) {
        if (![value isKindOfClass:NSDictionary.class] || ![value[@"image"] isKindOfClass:NSString.class]) continue;
        Artwork *item = [Artwork new];
        item.artworkUrl = [NSURL URLWithString:value[@"image"]];
        item.album = [value[@"album"] isKindOfClass:NSString.class] ? value[@"album"] : @"";
        item.artist = [value[@"artist"] isKindOfClass:NSString.class] ? value[@"artist"] : @"";
        [artworks addObject:item];
        if (artworks.count == 5000) break;
    }
    self.rows = [dict[@"rows"] integerValue]; self.delays = [dict[@"delays"] integerValue];
    self.artworkChangesMinimum = dict[@"artworkChangesMinimum"] ? [dict[@"artworkChangesMinimum"] integerValue] : 5;
    self.artworkChangesMaximum = dict[@"artworkChangesMaximum"] ? [dict[@"artworkChangesMaximum"] integerValue] : 10;
    self.artworkTransitionStyles = dict[@"artworkTransitionStyles"] ? [dict[@"artworkTransitionStyles"] unsignedIntegerValue] : MusaicArtworkTransitionAll;
    self.mode = [dict[@"mode"] unsignedIntegerValue]; self.lastfmWeekly = [dict[@"lastfmWeekly"] integerValue];
    self.lastfmUser = dict[@"lastfmUser"]; self.lastfmTag = dict[@"lastfmTag"]; self.artworks = artworks;
    self.artworkSourceIdentifier = [dict[@"artworkSource"] isKindOfClass:NSString.class] ? dict[@"artworkSource"] : nil;
    self.appleMusicPlaylistID = [dict[@"appleMusicPlaylistID"] isKindOfClass:NSString.class] ? dict[@"appleMusicPlaylistID"] : @"";
    self.appleMusicLibraryID = [dict[@"appleMusicLibraryID"] isKindOfClass:NSString.class] ? dict[@"appleMusicLibraryID"] : @"";
    self.appleMusicPlaylistName = @"";
    self.appleMusicLimit = [dict[@"appleMusicLimit"] isKindOfClass:NSNumber.class] ? [dict[@"appleMusicLimit"] integerValue] : 5000;
    self.spotifyToken = nil; self.spotifyRefresh = nil; self.spotifyCode = nil;
    self.lastfmAPIKey = nil;
    self.usesSharedSnapshot = YES;
    [self.sourceArtworkCache removeAllObjects];
    [self.sourceArtworkFailures removeAllObjects];
    [self validate];
    return YES;
}

+ (NSMutableDictionary *)credentialQuery {
    return [@{(__bridge id)kSecClass: (__bridge id)kSecClassGenericPassword,
              (__bridge id)kSecAttrService: CredentialService,
              (__bridge id)kSecAttrAccount: @"default"} mutableCopy];
}

- (BOOL)saveCredentials:(NSError **)error {
    // Partial edits must not replace fields we could not read from this shared
    // credential item. Reopen after unlocking Keychain before editing either service.
    if (self.credentialLoadError) {
        if (error) *error = self.credentialLoadError;
        return NO;
    }
    NSDictionary *credentials = @{@"accessToken": self.spotifyToken ?: @"", @"refreshToken": self.spotifyRefresh ?: @"", @"usesPKCE": @(self.spotifyUsesPKCE), @"lastfmAPIKey": self.lastfmAPIKey ?: @""};
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:credentials format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (Preferences.testDirectory) return [Preferences writePrivateData:data name:@"test-credentials.plist" error:error];
    NSMutableDictionary *query = Preferences.credentialQuery;
    if (!self.spotifyToken.length && !self.spotifyRefresh.length && !self.lastfmAPIKey.length) {
        // Failure to read Keychain is not evidence of sign-out. Never erase an
        // inaccessible item as a side effect of changing rows or delay.
        if (!self.credentialsCleared) {
            if (error) *error = self.credentialLoadError;
            return self.credentialLoadError == nil;
        }
        OSStatus status = SecItemDelete((__bridge CFDictionaryRef)query);
        if (status == errSecSuccess || status == errSecItemNotFound) {
            self.credentialsCleared = NO; self.credentialLoadError = nil;
            return YES;
        }
        if (error) *error = [Preferences storageError:@"Could not remove music service credentials from Keychain." code:status];
        return NO;
    }
    NSDictionary *attributes = @{(__bridge id)kSecValueData: data};
    OSStatus status = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attributes);
    if (status == errSecItemNotFound) {
        [query addEntriesFromDictionary:attributes];
        query[(__bridge id)kSecAttrAccessible] = (__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly;
        status = SecItemAdd((__bridge CFDictionaryRef)query, nil);
    }
    if (status == errSecSuccess) { self.credentialLoadError = nil; self.credentialsCleared = NO; return YES; }
    if (error) *error = [Preferences storageError:@"Music service credentials could not be saved in Keychain. Unlock Keychain and try again." code:status];
    return NO;
}

- (void)loadCredentials {
    NSData *data;
    self.credentialLoadError = nil;
    if (Preferences.testDirectory) data = [Preferences readPrivateFile:@"test-credentials.plist" error:nil];
    else {
        NSMutableDictionary *query = Preferences.credentialQuery;
        query[(__bridge id)kSecReturnData] = @YES;
        query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
        LAContext *context = [LAContext new];
        context.interactionNotAllowed = YES;
        query[(__bridge id)kSecUseAuthenticationContext] = context;
        CFTypeRef result = nil;
        OSStatus status = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
        if (status == errSecSuccess) data = CFBridgingRelease(result);
        else if (status != errSecItemNotFound) self.credentialLoadError = [Preferences storageError:@"Music service credentials are unavailable in Keychain. Unlock Keychain, then close and reopen MusaicFM Preferences before saving." code:status];
    }
    id credentials = data ? [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil] : nil;
    if (![credentials isKindOfClass:NSDictionary.class]) return;
    self.spotifyToken = [credentials[@"accessToken"] isKindOfClass:NSString.class] ? credentials[@"accessToken"] : nil;
    self.spotifyRefresh = [credentials[@"refreshToken"] isKindOfClass:NSString.class] ? credentials[@"refreshToken"] : nil;
    self.spotifyUsesPKCE = [credentials[@"usesPKCE"] boolValue];
    self.lastfmAPIKey = [credentials[@"lastfmAPIKey"] isKindOfClass:NSString.class] ? credentials[@"lastfmAPIKey"] : nil;
}

- (void)copySettings:(Preferences *)settings {
    for (NSString *key in @[@"rows", @"delays", @"artworkChangesMinimum", @"artworkChangesMaximum", @"artworkTransitionStyles", @"mode", @"lastfmWeekly", @"lastfmUser", @"lastfmTag", @"artworks", @"artworkSourceIdentifier", @"appleMusicPlaylistID", @"appleMusicPlaylistName", @"appleMusicLibraryID", @"appleMusicLimit", @"spotifyToken", @"spotifyRefresh", @"spotifyCode", @"spotifyUsesPKCE"]) [self setValue:[settings valueForKey:key] forKey:key];
    self.sourceArtworkCache = settings.sourceArtworkCache.mutableCopy ?: [NSMutableDictionary dictionary];
}

- (void)reload {
    if (Preferences.isScreenSaverHost) {
        NSError *error;
        NSData *data = [Preferences readPrivateFile:@"settings.plist" error:&error];
        if ([self applySnapshot:data]) { self.lastPersistenceError = nil; return; }
        if (data && !error) error = [Preferences storageError:@"Saved screensaver settings are not valid. Open MusaicFM Preferences and save again." code:EINVAL];
        self.lastPersistenceError = error;
        if (self.usesSharedSnapshot) return; // Preserve a working snapshot on malformed replacement.
    }
    NSData *archive;
    if (Preferences.testDirectory) archive = [Preferences readPrivateFile:@"legacy-settings.archive" error:nil];
    else {
        ScreenSaverDefaults *defaults = [ScreenSaverDefaults defaultsForModuleWithName:ModuleName];
        [defaults synchronize];
        id stored = [defaults objectForKey:@"settings"];
        if ([stored isKindOfClass:NSData.class]) archive = stored;
    }
    if (archive.length && archive.length <= MaximumSnapshotBytes) {
        NSSet *classes = [NSSet setWithObjects:Preferences.class, Artwork.class, NSArray.class, NSDictionary.class, NSDate.class, NSString.class, NSURL.class, NSNumber.class, nil];
        @try {
            Preferences *settings = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:archive error:nil];
            if ([settings isKindOfClass:Preferences.class]) [self copySettings:settings];
        } @catch (NSException *exception) { /* Preserve defaults on corrupt legacy data. */ }
    }
    if (Preferences.isScreenSaverHost) {
        self.spotifyToken = nil; self.spotifyRefresh = nil; self.spotifyCode = nil;
        self.lastfmAPIKey = nil;
        self.usesSharedSnapshot = YES;
    } else [self loadCredentials];
    [self validate];
}

- (BOOL)save:(NSError **)error {
    self.lastWrittenHelperArchive = nil;
    self.lastWrittenSnapshot = nil;
    [self validate];
    NSError *failure;
    if (!Preferences.isScreenSaverHost && self.credentialLoadError) {
        self.lastPersistenceError = self.credentialLoadError;
        if (error) *error = self.credentialLoadError;
        return NO;
    }
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:self requiringSecureCoding:YES error:&failure];
    while (archive.length > MaximumSnapshotBytes && self.sourceArtworkCache.count) {
        [self removeLeastRecentlyUsedSourceCacheEntry];
        archive = [NSKeyedArchiver archivedDataWithRootObject:self requiringSecureCoding:YES error:&failure];
    }
    if (archive.length > MaximumSnapshotBytes) {
        archive = nil;
        failure = [Preferences storageError:@"Saved settings exceed the supported size." code:EFBIG];
    }
    if (archive) {
        if (Preferences.testDirectory) {
            if ([Preferences writePrivateData:archive name:@"legacy-settings.archive" error:&failure]) self.lastWrittenHelperArchive = archive;
        }
        else {
            ScreenSaverDefaults *defaults = [ScreenSaverDefaults defaultsForModuleWithName:ModuleName];
            [defaults setObject:archive forKey:@"settings"];
            self.lastWrittenHelperArchive = archive;
            if (![defaults synchronize]) failure = [Preferences storageError:@"Could not save local screensaver settings." code:EIO];
        }
    }
    if (!failure && !Preferences.isScreenSaverHost) {
        NSData *snapshot = [NSPropertyListSerialization dataWithPropertyList:self.snapshot format:NSPropertyListBinaryFormat_v1_0 options:0 error:&failure];
        if (snapshot && [Preferences writePrivateData:snapshot name:@"settings.plist" error:&failure]) self.lastWrittenSnapshot = snapshot;
    }
    // A new grant clears prior-account artwork before any new credentials become
    // durable. Never commit a new account's tokens alongside an older snapshot.
    if (!failure && !Preferences.isScreenSaverHost) [self saveCredentials:&failure];
    self.lastPersistenceError = failure;
    if (error) *error = failure;
    return failure == nil;
}

- (void)synchronize { [self save:nil]; }

- (BOOL)saveLastfmAPIKey:(NSString *)apiKey error:(NSError **)error {
    if (Preferences.isScreenSaverHost) {
        if (error) *error = [Preferences storageError:@"Change API credentials in MusaicFM Preferences." code:EPERM];
        return NO;
    }
    NSString *key = [apiKey stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet] ?: @"";
    NSMutableCharacterSet *invalid = NSCharacterSet.whitespaceAndNewlineCharacterSet.mutableCopy;
    [invalid formUnionWithCharacterSet:NSCharacterSet.controlCharacterSet];
    if (key.length > 512 || [key rangeOfCharacterFromSet:invalid].location != NSNotFound) {
        if (error) *error = [Preferences storageError:@"Paste the Last.fm API key without spaces or control characters (up to 512 characters)." code:EINVAL];
        return NO;
    }
    if (self.credentialLoadError) { if (error) *error = self.credentialLoadError; return NO; }
    NSString *previous = self.lastfmAPIKey;
    BOOL previousClear = self.credentialsCleared;
    self.lastfmAPIKey = key;
    if (!key.length) self.credentialsCleared = YES;
    // Credential editing must not publish an unfinished source/settings change.
    NSError *failure;
    if (![self saveCredentials:&failure]) {
        self.lastfmAPIKey = previous; self.credentialsCleared = previousClear;
        self.lastPersistenceError = failure;
        if (error) *error = failure;
        return NO;
    }
    self.lastPersistenceError = nil;
    for (NSString *source in self.sourceArtworkFailures.allKeys.copy)
        if ([source hasPrefix:@"lastfm:"]) [self.sourceArtworkFailures removeObjectForKey:source];
    return YES;
}

- (BOOL)importLegacySettingsFromURL:(NSURL *)url error:(NSError **)error {
    if (Preferences.isScreenSaverHost) return NO;
    int fd = url.isFileURL ? open(url.fileSystemRepresentation, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC) : -1;
    struct stat st;
    if (fd < 0 || fstat(fd, &st) != 0 || !S_ISREG(st.st_mode) || st.st_size < 1 || st.st_size > MaximumSnapshotBytes) {
        if (fd >= 0) close(fd);
        if (error) *error = [Preferences storageError:@"Choose a regular MusaicFM settings file smaller than 8 MB." code:EINVAL];
        return NO;
    }
    NSMutableData *data = [NSMutableData dataWithLength:(NSUInteger)st.st_size];
    NSUInteger offset = 0;
    while (offset < data.length) {
        ssize_t count = read(fd, (char *)data.mutableBytes + offset, data.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        offset += (NSUInteger)count;
    }
    close(fd);
    if (offset != data.length) {
        if (error) *error = [Preferences storageError:@"The settings file could not be read completely." code:EIO];
        return NO;
    }
    NSDictionary *plist = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:nil];
    NSData *archive = [plist isKindOfClass:NSDictionary.class] && [plist[@"settings"] isKindOfClass:NSData.class] ? plist[@"settings"] : data;
    NSSet *classes = [NSSet setWithObjects:Preferences.class, Artwork.class, NSArray.class, NSDictionary.class, NSDate.class, NSString.class, NSURL.class, NSNumber.class, nil];
    Preferences *imported;
    @try { imported = [NSKeyedUnarchiver unarchivedObjectOfClasses:classes fromData:archive error:error]; }
    @catch (NSException *exception) { imported = nil; }
    if (![imported isKindOfClass:Preferences.class]) {
        if (error && !*error) *error = [Preferences storageError:@"This file does not contain MusaicFM settings." code:EINVAL];
        return NO;
    }
    [self copySettings:imported];
    return [self save:error];
}

- (void)clearSpotifyCredentials {
    [self invalidateArtworkCacheForSourcePrefix:@"spotify:"];
    self.spotifyToken = nil; self.spotifyRefresh = nil; self.spotifyCode = nil;
    self.spotifyUsesPKCE = NO;
    self.credentialsCleared = YES;
    [NSNotificationCenter.defaultCenter postNotificationName:MusaicFMSpotifyCredentialsDidChangeNotification object:self];
}

- (void)clear {
    BOOL spotifyMode = self.mode >= PreferencesModeSpotifyUser && self.mode <= PreferencesModeSpotifyLikedSongs;
    if (spotifyMode || [self.artworkSourceIdentifier hasPrefix:@"spotify:"]) {
        self.artworks = @[];
        self.artworkSourceIdentifier = nil;
    }
    [self clearSpotifyCredentials];
    if (spotifyMode) self.mode = PreferencesModeLastFmUser;
}

+ (Preferences *)preferences {
    static Preferences *preferences;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ preferences = [Preferences new]; [preferences reload]; });
    return preferences;
}
@end
