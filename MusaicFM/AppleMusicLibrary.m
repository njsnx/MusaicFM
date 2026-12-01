#import "AppleMusicLibrary.h"
#import "AppleMusicArtworkStore.h"
#import "Artwork.h"
#import "MusicScripting.h"
#import "Preferences.h"
#import <CommonCrypto/CommonDigest.h>

NSErrorDomain const AppleMusicLibraryErrorDomain = @"com.obrhoff.MusaicFM.AppleMusicLibrary";

static NSError *AMError(AppleMusicLibraryError code, NSString *message) {
    return [NSError errorWithDomain:AppleMusicLibraryErrorDomain code:code
        userInfo:@{NSLocalizedDescriptionKey: message}];
}
static NSError *AMCancelled(void) {
    return AMError(AppleMusicLibraryErrorCancelled, @"The Apple Music refresh was cancelled.");
}
static NSError *AMDiagnosticError(NSError *error, NSString *stage, NSDictionary *diagnostics) {
    error = error ?: AMError(AppleMusicLibraryErrorInvalidResponse, @"Music returned incomplete library information. Refresh again.");
    NSMutableDictionary *info = [error.userInfo mutableCopy] ?: [NSMutableDictionary dictionary];
    info[@"stage"] = stage;
    if (diagnostics) info[@"diagnostics"] = diagnostics;
    return [NSError errorWithDomain:error.domain code:error.code userInfo:info];
}
static NSString *AMString(id value) {
    if ([value isKindOfClass:NSAppleEventDescriptor.class]) value = [value stringValue];
    return [value isKindOfClass:NSString.class] && [value length] <= 4096 ? value : @"";
}
static NSString *AMNormalized(NSString *value) {
    return [[[value stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet]
        precomposedStringWithCanonicalMapping] lowercaseStringWithLocale:[NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"]];
}
static NSInteger AMInteger(id value) {
    if ([value isKindOfClass:NSAppleEventDescriptor.class]) return [value int32Value];
    return [value respondsToSelector:@selector(integerValue)] ? [value integerValue] : 0;
}
static BOOL AMBool(id value) {
    if ([value isKindOfClass:NSAppleEventDescriptor.class]) return [value booleanValue];
    return [value respondsToSelector:@selector(boolValue)] && [value boolValue];
}
static OSType AMEnumCode(id value) {
    if ([value isKindOfClass:NSAppleEventDescriptor.class]) {
        OSType code = [value enumCodeValue];
        return code ?: [value typeCodeValue];
    }
    if ([value isKindOfClass:NSNumber.class]) return [value unsignedIntValue];
    NSString *text = AMString(value);
    NSDictionary *symbols = @{@"Library": @(MusicESpKLibrary), @"Music": @(MusicESpKMusic),
        @"library": @(MusicESrcLibrary), @"folder": @(MusicESpKFolder), @"none": @(MusicESpKNone),
        @"song": @(MusicEMdKSong), @"subscription": @(MusicEClSSubscription),
        @"matched": @(MusicEClSMatched), @"uploaded": @(MusicEClSUploaded), @"purchased": @(MusicEClSPurchased)};
    if (symbols[text]) return [symbols[text] unsignedIntValue];
    if (text.length == 6 && [text hasPrefix:@"'"] && [text hasSuffix:@"'"]) text = [text substringWithRange:NSMakeRange(1, 4)];
    NSData *bytes = [text dataUsingEncoding:NSMacOSRomanStringEncoding];
    if (text.length == 4 && bytes.length == 4) {
        const unsigned char *b = bytes.bytes;
        return ((OSType)b[0] << 24) | ((OSType)b[1] << 16) | ((OSType)b[2] << 8) | b[3];
    }
    return 0;
}
static NSDictionary *AMEnumDiagnostics(NSArray *values) {
    NSMutableSet *types = [NSMutableSet set];
    NSMutableSet *codes = [NSMutableSet set];
    for (id value in values) { [types addObject:NSStringFromClass([value class])]; [codes addObject:@(AMEnumCode(value))]; }
    return @{@"count": @(values.count), @"types": [types.allObjects sortedArrayUsingSelector:@selector(compare:)],
        @"enumCodes": [codes.allObjects sortedArrayUsingSelector:@selector(compare:)]};
}
static NSString *AMHash(NSString *value) {
    NSData *data = [value dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *result = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [result appendFormat:@"%02x", digest[i]];
    return result;
}
static BOOL AMIsCloud(NSDictionary *track) {
    switch (AMEnumCode(track[@"cloudStatus"])) {
        case MusicEClSPurchased: case MusicEClSMatched: case MusicEClSUploaded:
        case MusicEClSSubscription: case MusicEClSPrerelease: return YES;
        default: return NO;
    }
}

@class AMMusicSource;
@interface AMMusicErrorDelegate : NSObject <SBApplicationDelegate>
@property (nonatomic, weak) AMMusicSource *owner;
@end
@interface AMMusicSource : NSObject <AppleMusicLibraryDataSource>
@property (nonatomic, strong) MusicApplication *application;
@property (nonatomic, strong) NSError *eventError;
@property (nonatomic, copy) BOOL (^cancellationCheck)(void);
@property (nonatomic, assign) NSInteger queryMode;
@property (atomic, copy) NSDictionary<NSString *, id> *diagnosticInfo;
@property (nonatomic, strong) NSMutableDictionary<NSString *, id> *diagnosticState;
@property (nonatomic, assign) NSTimeInterval queryStartedAt;
@property (nonatomic, strong) NSMutableDictionary<NSString *, MusicTrack *> *tracksByID;
@end
@implementation AMMusicErrorDelegate
- (id)eventDidFail:(const AppleEvent *)event withError:(NSError *)error {
    self.owner.eventError = error;
    return nil;
}
@end

@implementation AMMusicSource
- (instancetype)init {
    if ((self = [super init])) _tracksByID = [NSMutableDictionary dictionary];
    return self;
}
- (void)setQueryMode:(NSInteger)queryMode {
    _queryMode = queryMode;
    self.queryStartedAt = NSProcessInfo.processInfo.systemUptime;
    self.diagnosticState = [@{@"queryMode": @(queryMode), @"getterBatches": @0, @"fallbackReads": @0} mutableCopy];
    [self recordStage:@"query.configured" details:nil];
}
- (void)recordStage:(NSString *)stage details:(NSDictionary *)details {
    if (!self.diagnosticState) {
        self.queryStartedAt = NSProcessInfo.processInfo.systemUptime;
        self.diagnosticState = [@{@"queryMode": @(self.queryMode), @"getterBatches": @0, @"fallbackReads": @0} mutableCopy];
    }
    self.diagnosticState[@"stage"] = stage;
    self.diagnosticState[@"elapsedMs"] = @((NSProcessInfo.processInfo.systemUptime - self.queryStartedAt) * 1000);
    [self.diagnosticState addEntriesFromDictionary:details ?: @{}];
    self.diagnosticInfo = self.diagnosticState.copy;
}
- (MusicApplication *)application {
    if (!_application) {
        // The factory returns a shared instance. Each independent provider
        // needs its own context/delegate so playlist discovery cannot steal
        // error callbacks from an overlapping artwork scan.
        _application = (MusicApplication *)[[SBApplication alloc] initWithBundleIdentifier:@"com.apple.Music"];
        AMMusicErrorDelegate *delegate = [AMMusicErrorDelegate new];
        delegate.owner = self;
        _application.delegate = delegate;
        _application.sendMode = kAEWaitReply | kAENeverInteract | kAEDontRecord;
        _application.timeout = 15 * 60; // Apple Event timeout uses ticks (60 per second).
        _application.launchFlags = kLSLaunchDontSwitch;
    }
    return _application;
}
- (NSError *)sanitizedEventError {
    NSInteger code = self.eventError.code;
    if (code == -1743) return AMError(AppleMusicLibraryErrorPermissionDenied,
        @"Allow MusaicFM Settings to read Music in System Settings → Privacy & Security → Automation, then refresh again.");
    if (code == -1712) return AMError(AppleMusicLibraryErrorTimedOut,
        @"Music did not respond in time. Open Music, let your library finish loading, and refresh again.");
    return AMError(AppleMusicLibraryErrorUnavailable, @"The Music library could not be read. Open Music and refresh again.");
}
- (BOOL)checkCancelled:(NSError **)error {
    if (self.cancellationCheck && self.cancellationCheck()) {
        if (error) *error = AMCancelled();
        return YES;
    }
    return NO;
}
- (BOOL)isMissingObjectError {
    return self.eventError.code == -1728; // A track can expose no artwork object.
}
- (NSArray *)valuesFrom:(SBElementArray *)elements selector:(SEL)selector error:(NSError **)error {
    if ([self checkCancelled:error]) return nil;
    self.eventError = nil;
    NSString *stage = [@"values." stringByAppendingString:NSStringFromSelector(selector)];
    NSTimeInterval started = NSProcessInfo.processInfo.systemUptime;
    BOOL hasBatchSelector = [elements respondsToSelector:@selector(arrayByApplyingSelector:)];
    [self recordStage:stage details:@{@"collectionType": elements ? NSStringFromClass([elements class]) : @"nil",
        @"getterStrategy": hasBatchSelector ? @"arrayByApplyingSelector" : @"arrayValueForKey",
        @"getterBatches": @([self.diagnosticState[@"getterBatches"] unsignedIntegerValue] + 1)}];
    @try {
        id values = hasBatchSelector ? [elements arrayByApplyingSelector:selector] : [(NSArray *)elements valueForKey:NSStringFromSelector(selector)];
        [self recordStage:stage details:@{@"batchElapsedMs": @((NSProcessInfo.processInfo.systemUptime - started) * 1000),
            @"valueCount": @([values isKindOfClass:NSArray.class] ? [values count] : 0), @"eventErrorCode": @(self.eventError.code)}];
        if (self.eventError || ![values isKindOfClass:NSArray.class]) {
            if (error) *error = AMDiagnosticError([self sanitizedEventError], [@"values." stringByAppendingString:NSStringFromSelector(selector)],
                @{@"resultType": values ? NSStringFromClass([values class]) : @"nil", @"eventErrorCode": @(self.eventError.code)});
            return nil;
        }
        if (selector == @selector(persistentID)) {
            NSMutableArray *identifiers = [NSMutableArray arrayWithCapacity:[values count]];
            for (id value in values) [identifiers addObject:AMString(value)];
            return identifiers.copy;
        }
        return values;
    } @catch (__unused NSException *exception) {
        [self recordStage:stage details:@{@"batchElapsedMs": @((NSProcessInfo.processInfo.systemUptime - started) * 1000),
            @"exceptionType": exception.name ?: @"NSException", @"eventErrorCode": @(self.eventError.code)}];
        if (error) *error = AMDiagnosticError([self sanitizedEventError], [@"values." stringByAppendingString:NSStringFromSelector(selector)],
            @{@"eventErrorCode": @(self.eventError.code)});
        return nil;
    }
}
- (NSString *)libraryIdentifierWithError:(NSError **)error {
    if ([self checkCancelled:error]) return nil;
    SBElementArray *playlists = self.application.playlists;
    NSArray *ids = [self valuesFrom:playlists selector:@selector(persistentID) error:error];
    if (!ids) return nil;
    NSArray *kinds = [self valuesFrom:playlists selector:@selector(specialKind) error:error];
    if (!kinds || ids.count != kinds.count) {
        if (error && !*error) *error = AMDiagnosticError(nil, @"library.playlistColumnCounts",
            @{@"idCount": @(ids.count), @"kindCount": @(kinds.count)});
        return nil;
    }
    NSArray *verifiedIDs = [self valuesFrom:playlists selector:@selector(persistentID) error:error];
    if (![ids isEqualToArray:verifiedIDs]) {
        if (error && !*error) *error = AMError(AppleMusicLibraryErrorLibraryChanged, @"Music changed while its library was being read. Refresh again.");
        return nil;
    }
    NSString *musicID;
    for (NSUInteger i = 0; i < ids.count; i++) {
        NSString *identifier = AMString(ids[i]);
        if (!identifier.length) continue;
        OSType kind = AMEnumCode(kinds[i]);
        if (kind == MusicESpKLibrary) return AMHash([@"MusicLibrary:" stringByAppendingString:identifier]);
        if (kind == MusicESpKMusic) musicID = identifier;
    }
    if (musicID.length) return AMHash([@"MusicLibrary:" stringByAppendingString:musicID]);
    // The scripting dictionary formally nests library playlists in a source;
    // the application's general playlist collection need not expose that class.
    SBElementArray *sources = self.application.sources;
    NSArray *sourceIDs = [self valuesFrom:sources selector:@selector(persistentID) error:error];
    NSArray *sourceKinds = sourceIDs ? [self valuesFrom:sources selector:@selector(kind) error:error] : nil;
    if (!sourceIDs || !sourceKinds || sourceIDs.count != sourceKinds.count) {
        if (error) *error = AMDiagnosticError(*error, @"library.sources",
            @{@"playlistKinds": AMEnumDiagnostics(kinds), @"sourceIDCount": @(sourceIDs.count), @"sourceKindCount": @(sourceKinds.count)});
        return nil;
    }
    for (NSUInteger i = 0; i < sourceIDs.count; i++) {
        if (AMEnumCode(sourceKinds[i]) != MusicESrcLibrary) continue;
        MusicSource *source = [sources objectAtIndex:i];
        if (![AMString(source.persistentID) isEqualToString:sourceIDs[i]]) {
            if (error) *error = AMDiagnosticError(AMError(AppleMusicLibraryErrorLibraryChanged,
                @"Music changed while its library source was being read. Refresh again."), @"library.sourceIdentity", nil);
            return nil;
        }
        NSArray *libraryIDs = [self valuesFrom:source.libraryPlaylists selector:@selector(persistentID) error:error];
        if (!libraryIDs) {
            if (error) *error = AMDiagnosticError(*error, @"library.sourcePlaylists", nil);
            return nil;
        }
        for (NSString *libraryID in libraryIDs) {
            if (libraryID.length) return AMHash([@"MusicLibrary:" stringByAppendingString:libraryID]);
        }
    }
    if (error) *error = AMDiagnosticError(AMError(AppleMusicLibraryErrorInvalidResponse,
        @"Music did not expose a stable library identifier. Open Music and refresh again."), @"library.noPrimaryPlaylist",
        @{@"playlistKinds": AMEnumDiagnostics(kinds), @"sourceKinds": AMEnumDiagnostics(sourceKinds), @"sourceCount": @(sourceIDs.count)});
    return nil;
}
- (NSArray<NSDictionary *> *)playlistsWithError:(NSError **)error {
    SBElementArray *playlists = self.application.playlists;
    NSArray *ids = [self valuesFrom:playlists selector:@selector(persistentID) error:error];
    if (!ids) return nil;
    NSArray *names = [self valuesFrom:playlists selector:@selector(name) error:error];
    NSArray *kinds = names ? [self valuesFrom:playlists selector:@selector(specialKind) error:error] : nil;
    if (!names || !kinds || names.count != ids.count || kinds.count != ids.count) {
        if (error && !*error) *error = AMDiagnosticError(nil, @"playlists.columnCounts",
            @{@"idCount": @(ids.count), @"nameCount": @(names.count), @"kindCount": @(kinds.count)});
        return nil;
    }
    NSArray *verifiedIDs = [self valuesFrom:playlists selector:@selector(persistentID) error:error];
    if (![ids isEqualToArray:verifiedIDs]) {
        if (error && !*error) *error = AMError(AppleMusicLibraryErrorLibraryChanged, @"Music changed while its playlists were being read. Refresh again.");
        return nil;
    }
    NSMutableArray *result = [NSMutableArray array];
    for (NSUInteger i = 0; i < ids.count; i++) {
        NSString *identifier = AMString(ids[i]), *name = AMString(names[i]);
        OSType kind = AMEnumCode(kinds[i]);
        if (!identifier.length || !name.length || kind == MusicESpKFolder || kind == MusicESpKLibrary) continue;
        [result addObject:@{@"id": identifier, @"name": name}];
    }
    return [result sortedArrayUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        return [a[@"name"] localizedStandardCompare:b[@"name"]];
    }];
}
- (NSArray<NSDictionary *> *)tracksForPlaylistIdentifier:(NSString *)identifier error:(NSError **)error {
    if ([self checkCancelled:error]) return nil;
    SBElementArray *tracks;
    @try {
        if (identifier.length) {
            SBElementArray *playlists = self.application.playlists;
            NSArray *identifiers = [self valuesFrom:playlists selector:@selector(persistentID) error:error];
            NSUInteger index = [identifiers indexOfObject:identifier];
            if (!identifiers || index == NSNotFound) {
                if (error && !*error) *error = AMError(AppleMusicLibraryErrorInvalidResponse, @"The selected Music playlist is no longer available. Choose it again.");
                return nil;
            }
            MusicPlaylist *playlist = [playlists objectAtIndex:index];
            if (![AMString(playlist.persistentID) isEqualToString:identifier]) {
                if (error) *error = self.eventError ? [self sanitizedEventError] : AMError(AppleMusicLibraryErrorLibraryChanged,
                    @"Music changed while the selected playlist was being read. Refresh again.");
                return nil;
            }
            tracks = playlist.tracks;
        } else tracks = self.application.tracks;
    } @catch (__unused NSException *exception) {
        if (error) *error = [self sanitizedEventError];
        return nil;
    }
    NSArray *ids = [self valuesFrom:tracks selector:@selector(persistentID) error:error];
    if (!ids) return nil;
    if (ids.count > 200000) {
        if (error) *error = AMError(AppleMusicLibraryErrorInvalidResponse, @"This Music library is too large to scan safely. Choose a smaller playlist.");
        return nil;
    }
    NSMutableDictionary<NSString *, NSArray *> *columns = [NSMutableDictionary dictionaryWithObject:ids forKey:@"id"];
    NSDictionary<NSString *, NSString *> *properties = @{
        @"album": @"album", @"albumArtist": @"albumArtist", @"artist": @"artist",
        @"compilation": @"compilation", @"year": @"year", @"favorited": @"favorited",
        @"albumFavorited": @"albumFavorited", @"cloudStatus": @"cloudStatus", @"mediaKind": @"mediaKind"
    };
    for (NSString *key in [[properties allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        NSArray *values = [self valuesFrom:tracks selector:NSSelectorFromString(properties[key]) error:error];
        if (!values || values.count != ids.count) {
            if (error && !*error) *error = AMDiagnosticError(nil, [@"tracks.columnCounts." stringByAppendingString:key],
                @{@"idCount": @(ids.count), @"valueCount": @(values.count)});
            return nil;
        }
        columns[key] = values;
    }
    NSDictionary<NSString *, NSDate *> *optionalDates;
    NSString *dateKey;
    if (self.queryMode == 11) {
        dateKey = @"playedDate";
        optionalDates = [self playedDatesForTracks:tracks error:error];
        if (!optionalDates) return nil;
    } else if (self.queryMode == 10) {
        dateKey = @"dateAdded";
        optionalDates = [self optionalDatesForTracks:tracks selector:@selector(dateAdded) error:error];
        if (!optionalDates) return nil;
    }
    NSArray *verifiedIDs = [self valuesFrom:tracks selector:@selector(persistentID) error:error];
    if (![ids isEqualToArray:verifiedIDs]) {
        if (error && !*error) *error = AMError(AppleMusicLibraryErrorLibraryChanged, @"Music changed while its tracks were being read. Refresh again.");
        return nil;
    }
    [self.tracksByID removeAllObjects];
    NSMutableArray *result = [NSMutableArray arrayWithCapacity:ids.count];
    for (NSUInteger i = 0; i < ids.count; i++) {
        NSString *trackID = AMString(ids[i]);
        if (!trackID.length) continue;
        NSMutableDictionary *track = [NSMutableDictionary dictionary];
        for (NSString *key in columns) track[key] = columns[key][i];
        track[@"id"] = trackID;
        if (dateKey && optionalDates[trackID]) track[dateKey] = optionalDates[trackID];
        self.tracksByID[trackID] = [tracks objectAtIndex:i];
        [result addObject:track.copy];
    }
    return result.copy;
}
- (NSDictionary<NSString *, NSDate *> *)playedDatesForTracks:(SBElementArray *)tracks error:(NSError **)error {
    if ([self checkCancelled:error]) return nil;
    self.eventError = nil;
    @try {
        [self recordStage:@"played.filter" details:nil];
        SBElementArray *playedTracks = (id)[tracks filteredArrayUsingPredicate:
            [NSPredicate predicateWithFormat:@"playedCount > 0"]];
        [self recordStage:@"played.filtered" details:@{@"filteredCollectionType": playedTracks ? NSStringFromClass([playedTracks class]) : @"nil"}];
        return [self optionalDatesForTracks:playedTracks selector:@selector(playedDate) error:error];
    } @catch (__unused NSException *exception) {
        if (error) *error = AMDiagnosticError([self sanitizedEventError], @"tracks.playedDateCandidates", nil);
        return nil;
    }
}
- (NSDictionary<NSString *, NSDate *> *)optionalDatesForTracks:(SBElementArray *)tracks selector:(SEL)selector error:(NSError **)error {
    if ([self checkCancelled:error]) return nil;
    self.eventError = nil;
    NSString *field = NSStringFromSelector(selector);
    @try {
        // Music may omit optional dates from bulk results. Join only complete
        // date vectors to their own verified IDs; otherwise read each candidate.
        NSArray<NSString *> *ids = [self valuesFrom:tracks selector:@selector(persistentID) error:error];
        if (!ids) return nil;
        if (!ids.count) return @{};
        NSArray *dates = [self valuesFrom:tracks selector:selector error:error];
        if (!dates) {
            if ([self isMissingObjectError]) { dates = @[]; self.eventError = nil; if (error) *error = nil; }
            else return nil;
        }
        NSArray *verifiedIDs = [self valuesFrom:tracks selector:@selector(persistentID) error:error];
        if (![ids isEqualToArray:verifiedIDs]) {
            if (error) *error = AMDiagnosticError(AMError(AppleMusicLibraryErrorLibraryChanged,
                @"Music changed while dates were being read. Refresh again."), [@"tracks.dateIdentity." stringByAppendingString:field], nil);
            return nil;
        }
        [self recordStage:[@"dates.vector." stringByAppendingString:field]
            details:@{@"dateIDCount": @(ids.count), @"dateValueCount": @(dates.count)}];
        NSMutableDictionary *result = [NSMutableDictionary dictionary];
        if (dates.count == ids.count) {
            for (NSUInteger i = 0; i < ids.count; i++) {
                id date = dates[i];
                if ([date isKindOfClass:NSAppleEventDescriptor.class]) date = [date dateValue];
                if ([date isKindOfClass:NSDate.class] && ids[i].length) result[ids[i]] = date;
            }
            return result.copy;
        }
        // Canonicalize once before individual getters. Index references into a
        // filtered query can otherwise re-evaluate that query on every access.
        [self recordStage:[@"dates.canonicalize." stringByAppendingString:field] details:nil];
        id resolved = [tracks respondsToSelector:@selector(get)] ? [tracks get] : tracks;
        if (self.eventError || ![resolved isKindOfClass:NSArray.class] || [resolved count] != ids.count) {
            if (error) *error = AMDiagnosticError(self.eventError ? [self sanitizedEventError] : nil,
                [@"dates.canonicalize." stringByAppendingString:field],
                @{@"expectedCount": @(ids.count), @"resolvedCount": @([resolved respondsToSelector:@selector(count)] ? [resolved count] : 0)});
            return nil;
        }
        NSArray *canonicalTracks = resolved;
        for (NSUInteger i = 0; i < ids.count; i++) {
            if ([self checkCancelled:error]) return nil;
            MusicTrack *track = canonicalTracks[i];
            self.eventError = nil;
            [self recordStage:[@"dates.individualIdentity." stringByAppendingString:field]
                details:@{@"fallbackReads": @(i), @"dateIDCount": @(ids.count)}];
            if (![AMString(track.persistentID) isEqualToString:ids[i]]) {
                if (error) *error = self.eventError ? [self sanitizedEventError] : AMError(AppleMusicLibraryErrorLibraryChanged,
                    @"Music changed while dates were being read. Refresh again.");
                return nil;
            }
            [self recordStage:[@"dates.individualValue." stringByAppendingString:field] details:@{@"fallbackReads": @(i + 1)}];
            id date = selector == @selector(dateAdded) ? track.dateAdded : track.playedDate;
            if (self.eventError) {
                if ([self isMissingObjectError]) { self.eventError = nil; continue; }
                if (error) *error = AMDiagnosticError([self sanitizedEventError], [@"tracks.dateIndividual." stringByAppendingString:field], nil);
                return nil;
            }
            if ([date isKindOfClass:NSAppleEventDescriptor.class]) date = [date dateValue];
            if ([date isKindOfClass:NSDate.class] && ids[i].length) result[ids[i]] = date;
            if (![AMString(track.persistentID) isEqualToString:ids[i]]) {
                if (error) *error = AMError(AppleMusicLibraryErrorLibraryChanged, @"Music changed while dates were being read. Refresh again.");
                return nil;
            }
        }
        return result.copy;
    } @catch (__unused NSException *exception) {
        if (error) *error = AMDiagnosticError([self sanitizedEventError], [@"tracks.dateCandidates." stringByAppendingString:field], nil);
        return nil;
    }
}
- (NSData *)artworkDataForTrackIdentifier:(NSString *)identifier error:(NSError **)error {
    if ([self checkCancelled:error]) return nil;
    MusicTrack *track = self.tracksByID[identifier];
    if (!track) return nil;
    self.eventError = nil;
    @try {
        if (![AMString(track.persistentID) isEqualToString:identifier]) {
            if (error) *error = self.eventError ? [self sanitizedEventError] : AMError(AppleMusicLibraryErrorLibraryChanged,
                @"Music changed while artwork was being read. Refresh again.");
            return nil;
        }
        id resolved = [track.artworks get];
        if (self.eventError) {
            if (error && ![self isMissingObjectError]) *error = [self sanitizedEventError];
            return nil;
        }
        if (![resolved isKindOfClass:NSArray.class]) return nil;
        NSArray<MusicArtwork *> *artworks = resolved;
        NSUInteger count = MIN(artworks.count, 3);
        for (NSUInteger i = 0; i < count; i++) {
            if ([self checkCancelled:error]) return nil;
            MusicArtwork *artwork = artworks[i];
            id raw = artwork.rawData;
            if (self.eventError) {
                if (error && ![self isMissingObjectError]) *error = [self sanitizedEventError];
                return nil;
            }
            if ([raw isKindOfClass:NSData.class] && [raw length]) return raw;
            if ([raw isKindOfClass:NSAppleEventDescriptor.class] && [raw data].length) return [raw data];
            NSImage *image = artwork.data;
            if (self.eventError) {
                if (error && ![self isMissingObjectError]) *error = [self sanitizedEventError];
                return nil;
            }
            if ([image isKindOfClass:NSImage.class] && image.TIFFRepresentation.length) return image.TIFFRepresentation;
        }
    } @catch (__unused NSException *exception) {
        if (error) *error = [self sanitizedEventError];
    }
    return nil;
}
- (BOOL)trackHasLocalLocation:(NSString *)identifier known:(BOOL *)known {
    if (known) *known = NO;
    if (self.cancellationCheck && self.cancellationCheck()) return NO;
    MusicTrack *track = self.tracksByID[identifier];
    if (!track || ![track respondsToSelector:@selector(location)]) return NO;
    self.eventError = nil;
    @try {
        if (![AMString(track.persistentID) isEqualToString:identifier] || self.eventError) return NO;
        // Inspect only existence/type. Never resolve, stat, read, copy, persist,
        // or log an original audio location.
        id location = [(MusicFileTrack *)track location];
        if (self.eventError) return NO;
        if (!location || location == NSNull.null) { if (known) *known = YES; return NO; }
        if ([location isKindOfClass:NSURL.class]) { if (known) *known = YES; return [location isFileURL]; }
        if ([location isKindOfClass:NSAppleEventDescriptor.class]) {
            DescType type = [location descriptorType];
            if (type == typeNull || (type == typeType && [location typeCodeValue] == 'msng')) {
                if (known) *known = YES; return NO;
            }
            if (type == typeAlias || type == typeFileURL) { if (known) *known = YES; return YES; }
        }
    } @catch (__unused NSException *exception) { /* Unsupported location is unknown. */ }
    return NO;
}
@end

@interface AppleMusicLibrary ()
@property (nonatomic, strong) Preferences *preferences;
@property (nonatomic, strong) id<AppleMusicLibraryDataSource> source;
@property (nonatomic, strong) AppleMusicArtworkStore *artworkStore;
@property (nonatomic, strong) NSLock *stateLock;
@property (nonatomic, strong) dispatch_queue_t queue;
@property (nonatomic, assign) NSUInteger generation;
@property (nonatomic, copy) void (^pendingCompletion)(id result, NSError *error);
@property (atomic, copy, readwrite) NSString *libraryIdentifier;
@property (atomic, copy, readwrite) NSDictionary<NSString *, NSNumber *> *statistics;
@end

@implementation AppleMusicLibrary
- (NSDictionary<NSString *, id> *)debugInfo {
    if ([self.source respondsToSelector:@selector(diagnosticInfo)]) return [self.source diagnosticInfo] ?: @{};
    return @{};
}
- (instancetype)initWithPreferences:(Preferences *)preferences {
    return [self initWithPreferences:preferences source:[AMMusicSource new] artworkStore:[AppleMusicArtworkStore new]];
}
- (instancetype)initWithPreferences:(Preferences *)preferences source:(id<AppleMusicLibraryDataSource>)source artworkStore:(AppleMusicArtworkStore *)artworkStore {
    if ((self = [super init])) {
        _preferences = preferences; _source = source; _artworkStore = artworkStore;
        _stateLock = [NSLock new]; _queue = dispatch_queue_create("com.obrhoff.MusaicFM.AppleMusicLibrary", DISPATCH_QUEUE_SERIAL);
        _statistics = @{};
    }
    return self;
}
- (BOOL)isCancelled:(NSUInteger)generation {
    [self.stateLock lock]; BOOL cancelled = generation != self.generation; [self.stateLock unlock];
    return cancelled;
}
- (NSUInteger)beginOperation:(void (^)(id, NSError *))completion {
    [self.stateLock lock];
    NSUInteger generation = ++self.generation;
    void (^previous)(id, NSError *) = self.pendingCompletion;
    self.pendingCompletion = completion;
    [self.stateLock unlock];
    if (previous) dispatch_async(dispatch_get_main_queue(), ^{ previous(nil, AMCancelled()); });
    return generation;
}
- (void)finish:(NSUInteger)generation result:(id)result error:(NSError *)error {
    NSDictionary *query = self.debugInfo;
    if (error && query.count) {
        NSMutableDictionary *diagnostics = [error.userInfo[@"diagnostics"] mutableCopy] ?: [NSMutableDictionary dictionary];
        diagnostics[@"sourceQuery"] = query;
        error = AMDiagnosticError(error, error.userInfo[@"stage"] ?: query[@"stage"] ?: @"provider.operation", diagnostics);
    }
    [self.stateLock lock];
    void (^completion)(id, NSError *) = nil;
    if (generation == self.generation) { completion = self.pendingCompletion; self.pendingCompletion = nil; }
    [self.stateLock unlock];
    if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(result, error); });
}
- (void)cancel {
    [self.stateLock lock]; self.generation += 1;
    void (^completion)(id, NSError *) = self.pendingCompletion; self.pendingCompletion = nil;
    [self.stateLock unlock];
    if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(nil, AMCancelled()); });
}
- (void)configureCancellationForGeneration:(NSUInteger)generation {
    if ([self.source respondsToSelector:@selector(setCancellationCheck:)]) {
        __weak typeof(self) weakSelf = self;
        [self.source setCancellationCheck:^BOOL { return !weakSelf || [weakSelf isCancelled:generation]; }];
    }
}
- (void)configureQueryMode:(NSInteger)mode {
    if ([self.source respondsToSelector:@selector(setQueryMode:)]) [self.source setQueryMode:mode];
}
- (BOOL)verifyLibrary:(NSString *)identifier generation:(NSUInteger)generation error:(NSError **)error {
    if ([self isCancelled:generation]) { if (error) *error = AMCancelled(); return NO; }
    NSString *current = [self.source libraryIdentifierWithError:error];
    if (!current) {
        if (error && !*error) *error = AMError(AppleMusicLibraryErrorInvalidResponse, @"The Music library could not be verified. Refresh again.");
        return NO;
    }
    if (![current isEqualToString:identifier]) {
        if (error) *error = AMError(AppleMusicLibraryErrorLibraryChanged, @"The selected Music library changed during the refresh. Refresh again before saving.");
        return NO;
    }
    return YES;
}
- (NSArray<NSMutableDictionary *> *)albumGroups:(NSArray<NSDictionary *> *)tracks mode:(NSInteger)mode limit:(NSUInteger)limit {
    NSMutableDictionary<NSString *, NSMutableDictionary *> *groups = [NSMutableDictionary dictionary];
    for (NSDictionary *track in tracks) {
        if (AMEnumCode(track[@"mediaKind"]) != MusicEMdKSong) continue;
        NSString *album = AMString(track[@"album"]), *trackID = AMString(track[@"id"]);
        if (!album.length || !trackID.length) continue;
        BOOL compilation = AMBool(track[@"compilation"]);
        NSString *artist = AMString(track[@"albumArtist"]);
        if (!artist.length) artist = compilation ? @"Various Artists" : AMString(track[@"artist"]);
        NSInteger year = AMInteger(track[@"year"]);
        NSString *key = [@[AMNormalized(artist), AMNormalized(album), @(compilation).stringValue, @(year).stringValue] description];
        NSMutableDictionary *group = groups[key];
        if (!group) {
            group = [@{@"key": key, @"album": album, @"artist": artist, @"tracks": [NSMutableArray array],
                @"albumFavorited": @NO, @"songFavorited": @NO, @"dateAdded": NSDate.distantPast, @"playedDate": NSDate.distantPast} mutableCopy];
            groups[key] = group;
        }
        [group[@"tracks"] addObject:track];
        if (AMBool(track[@"albumFavorited"])) group[@"albumFavorited"] = @YES;
        if (AMBool(track[@"favorited"])) group[@"songFavorited"] = @YES;
        for (NSString *dateKey in @[@"dateAdded", @"playedDate"]) {
            id date = track[dateKey];
            if ([date isKindOfClass:NSAppleEventDescriptor.class]) date = [date dateValue];
            if ([date isKindOfClass:NSDate.class] && [date compare:group[dateKey]] == NSOrderedDescending) group[dateKey] = date;
        }
    }
    NSDate *cutoff = [NSDate dateWithTimeIntervalSinceNow:-90 * 24 * 60 * 60];
    NSMutableArray *selected = [NSMutableArray array];
    for (NSMutableDictionary *group in groups.allValues) {
        if (mode == 7 && ![group[@"albumFavorited"] boolValue]) continue;
        if (mode == 8 && ![group[@"songFavorited"] boolValue]) continue;
        if (mode == 10 && [group[@"dateAdded"] compare:cutoff] == NSOrderedAscending) continue;
        if (mode == 11 && [group[@"playedDate"] compare:cutoff] == NSOrderedAscending) continue;
        [selected addObject:group];
    }
    [selected sortUsingComparator:^NSComparisonResult(NSDictionary *a, NSDictionary *b) {
        if (mode == 10 || mode == 11) {
            NSString *dateKey = mode == 10 ? @"dateAdded" : @"playedDate";
            NSComparisonResult dates = [b[dateKey] compare:a[dateKey]];
            if (dates != NSOrderedSame) return dates;
        }
        return [a[@"key"] compare:b[@"key"]];
    }];
    if (selected.count > limit) [selected removeObjectsInRange:NSMakeRange(limit, selected.count - limit)];
    return selected.copy;
}
- (void)loadPlaylistsWithCompletion:(void (^)(NSArray<NSDictionary *> *, NSError *))completion {
    NSUInteger generation = [self beginOperation:^(id result, NSError *error) { completion(result, error); }];
    dispatch_async(self.queue, ^{
        @autoreleasepool {
            [self configureCancellationForGeneration:generation];
            [self configureQueryMode:6];
            NSError *error;
            NSString *identifier = [self.source libraryIdentifierWithError:&error];
            NSArray *playlists = identifier ? [self.source playlistsWithError:&error] : nil;
            if (playlists && [self verifyLibrary:identifier generation:generation error:&error]) {
                self.libraryIdentifier = identifier;
                [self finish:generation result:playlists error:nil];
            } else [self finish:generation result:nil error:error ?: AMError(AppleMusicLibraryErrorInvalidResponse, @"The Music playlists could not be read.")];
        }
    });
}
- (void)fetchArtworkWithProgress:(void (^)(NSUInteger, NSUInteger))progress completion:(void (^)(NSArray<Artwork *> *, NSError *))completion {
    NSInteger mode = self.preferences.mode;
    NSString *playlistID = [self.preferences.appleMusicPlaylistID copy];
    NSUInteger limit = (NSUInteger)MAX(1, MIN(5000, self.preferences.appleMusicLimit));
    NSUInteger generation = [self beginOperation:^(id result, NSError *error) { completion(result, error); }];
    dispatch_async(self.queue, ^{
        @autoreleasepool {
            [self configureCancellationForGeneration:generation];
            [self configureQueryMode:mode];
            NSError *error;
            if (mode < 6 || mode > 11 || (mode == 9 && !playlistID.length)) {
                [self finish:generation result:nil error:AMError(AppleMusicLibraryErrorInvalidResponse, @"Choose an Apple Music source and playlist before refreshing.")]; return;
            }
            NSString *identifier = [self.source libraryIdentifierWithError:&error];
            NSArray *tracks = identifier ? [self.source tracksForPlaylistIdentifier:mode == 9 ? playlistID : nil error:&error] : nil;
            if (!tracks) { [self finish:generation result:nil error:error ?: AMError(AppleMusicLibraryErrorInvalidResponse, @"The Music tracks could not be read.")]; return; }
            NSArray<NSDictionary *> *groups = [self albumGroups:tracks mode:mode limit:limit];
            NSMutableArray<Artwork *> *artworks = [NSMutableArray array];
            NSUInteger completed = 0, missing = 0, cloudCount = 0;
            for (NSDictionary *track in tracks) if (AMIsCloud(track)) cloudCount++;
            __weak typeof(self) weakSelf = self;
            BOOL (^cancelled)(void) = ^BOOL { return !weakSelf || [weakSelf isCancelled:generation]; };
            if (progress) dispatch_async(dispatch_get_main_queue(), ^{ if (!cancelled()) progress(0, groups.count); });
            for (NSDictionary *group in groups) {
                if (cancelled()) return;
                NSURL *url;
                for (NSDictionary *track in group[@"tracks"]) {
                    if (cancelled()) return;
                    error = nil;
                    NSData *data = [self.source artworkDataForTrackIdentifier:track[@"id"] error:&error];
                    if (error) { [self finish:generation result:nil error:error]; return; }
                    if (!data.length) continue;
                    url = [self.artworkStore storeArtworkData:data cancellationCheck:cancelled error:&error];
                    if (url) break;
                    if (![error.domain isEqualToString:AppleMusicArtworkStoreErrorDomain] || error.code != AppleMusicArtworkStoreErrorInvalidImage) {
                        [self finish:generation result:nil error:error ?: AMError(AppleMusicLibraryErrorArtworkUnavailable, @"Album artwork could not be cached safely.")]; return;
                    }
                }
                if (url) {
                    Artwork *artwork = [Artwork new]; artwork.album = group[@"album"]; artwork.artist = group[@"artist"]; artwork.artworkUrl = url;
                    [artworks addObject:artwork];
                } else missing++;
                completed++;
                if (progress && (completed == groups.count || completed % 10 == 0)) {
                    NSUInteger value = completed;
                    dispatch_async(dispatch_get_main_queue(), ^{ if (!cancelled()) progress(value, groups.count); });
                }
            }
            if (![self verifyLibrary:identifier generation:generation error:&error]) { [self finish:generation result:nil error:error]; return; }
            if (groups.count && !artworks.count) {
                [self finish:generation result:nil error:AMError(AppleMusicLibraryErrorArtworkUnavailable,
                    @"Music exposed albums but no readable artwork. Open those albums in Music, allow artwork to load, and refresh again.")]; return;
            }
            self.libraryIdentifier = identifier;
            self.statistics = @{@"tracks": @(tracks.count), @"albums": @(groups.count), @"cloudTracks": @(cloudCount),
                @"artworks": @(artworks.count), @"missingArtworkAlbums": @(missing)};
            [self finish:generation result:artworks.copy error:nil];
        }
    });
}
- (void)probeLibraryWithCompletion:(void (^)(NSDictionary<NSString *, NSNumber *> *, NSError *))completion {
    NSInteger mode = self.preferences.mode >= 6 && self.preferences.mode <= 11 ? self.preferences.mode : 6;
    NSString *playlistID = [self.preferences.appleMusicPlaylistID copy];
    NSUInteger generation = [self beginOperation:^(id result, NSError *error) { completion(result, error); }];
    dispatch_async(self.queue, ^{
        @autoreleasepool {
            [self configureCancellationForGeneration:generation];
            [self configureQueryMode:mode];
            NSError *error;
            NSString *identifier = [self.source libraryIdentifierWithError:&error];
            if (!identifier) {
                [self finish:generation result:nil error:error.userInfo[@"stage"] ? error : AMDiagnosticError(error, @"probe.libraryIdentifier", nil)]; return;
            }
            NSArray *playlists = [self.source playlistsWithError:&error];
            if (!playlists) {
                [self finish:generation result:nil error:error.userInfo[@"stage"] ? error : AMDiagnosticError(error, @"probe.playlists", nil)]; return;
            }
            if (mode == 9 && !playlistID.length) {
                [self finish:generation result:nil error:AMDiagnosticError(AMError(AppleMusicLibraryErrorInvalidResponse,
                    @"Choose a Music playlist before inspecting this source."), @"probe.playlistSelection", nil)]; return;
            }
            NSArray<NSDictionary *> *tracks = [self.source tracksForPlaylistIdentifier:mode == 9 ? playlistID : nil error:&error];
            if (!tracks) {
                [self finish:generation result:nil error:error.userInfo[@"stage"] ? error : AMDiagnosticError(error, @"probe.tracks", nil)]; return;
            }
            NSUInteger cloud = 0, samples = 0, readable = 0;
            NSUInteger cloudWithoutLocalAudio = 0, readableWithoutLocalAudio = 0, locationUnknown = 0;
            NSMutableArray *candidates = [NSMutableArray array];
            NSArray<NSDictionary *> *groups = [self albumGroups:tracks mode:mode limit:NSUIntegerMax];
            NSMutableArray<NSDictionary *> *selectedTracks = [NSMutableArray array];
            for (NSDictionary *group in groups) [selectedTracks addObjectsFromArray:group[@"tracks"]];
            for (NSDictionary *track in tracks) if (AMIsCloud(track)) cloud++;
            for (NSDictionary *track in selectedTracks) if (AMIsCloud(track)) [candidates addObject:track];
            for (NSDictionary *track in selectedTracks) if (!AMIsCloud(track)) [candidates addObject:track];
            for (NSDictionary *track in candidates) {
                if ([self isCancelled:generation]) return;
                if (samples == 5) break;
                NSData *data = [self.source artworkDataForTrackIdentifier:track[@"id"] error:&error];
                if (error) { [self finish:generation result:nil error:AMDiagnosticError(error, @"probe.artwork", @{@"samplesAttempted": @(samples)})]; return; }
                samples++;
                if (data.length) readable++;
                BOOL known = NO, hasLocalAudio = NO;
                if ([self.source respondsToSelector:@selector(trackHasLocalLocation:known:)])
                    hasLocalAudio = [self.source trackHasLocalLocation:track[@"id"] known:&known];
                if (!known) locationUnknown++;
                else if (AMIsCloud(track) && !hasLocalAudio) {
                    cloudWithoutLocalAudio++;
                    if (data.length) readableWithoutLocalAudio++;
                }
            }
            if (![self verifyLibrary:identifier generation:generation error:&error]) {
                [self finish:generation result:nil error:error.userInfo[@"stage"] ? error : AMDiagnosticError(error, @"probe.verifyLibrary", nil)]; return;
            }
            NSDictionary *counts = @{@"queryMode": @(mode), @"tracks": @(tracks.count), @"albums": @(groups.count), @"selectedTracks": @(selectedTracks.count),
                @"playlists": @(playlists.count), @"cloudTracks": @(cloud), @"artworkSamples": @(samples), @"readableArtworkSamples": @(readable),
                @"cloudSamplesWithoutLocalAudio": @(cloudWithoutLocalAudio), @"readableArtworkWithoutLocalAudio": @(readableWithoutLocalAudio),
                @"audioLocationUnknownSamples": @(locationUnknown)};
            self.libraryIdentifier = identifier; self.statistics = counts;
            [self finish:generation result:counts error:nil];
        }
    });
}
@end
