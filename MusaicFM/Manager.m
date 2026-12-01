//
//  Manager.m
//  MusaicFM
//
//  Created by Dennis Oberhoff on 13/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

#import "Manager.h"
#import "Parser.h"
#import "Constants.h"
#import "Preferences.h"
#import "Factory.h"
#import "Artwork.h"
#import <math.h>

static NSString *const ProviderErrorDomain = @"com.obrhoff.MusaicFM.Provider";
static NSString *const HTTPStatusKey = @"HTTPStatusCode";
static NSString *const APIErrorKey = @"APIErrorCode";

static NSError *ProviderError(NSInteger code, NSString *message)
{
    return [NSError errorWithDomain:ProviderErrorDomain code:code
                          userInfo:@{NSLocalizedDescriptionKey: message}];
}

static BOOL NonemptyString(id value)
{
    return [value isKindOfClass:NSString.class] && [value length] > 0;
}

typedef NS_ENUM(NSUInteger, SpotifyCollection) {
    SpotifyCollectionAlbums,
    SpotifyCollectionReleases,
    SpotifyCollectionTracks
};

// Keep the helper-only reader out of the saver link graph. The Settings target
// supplies this class; neither Music nor its automation permissions are needed
// merely to display a saved local artwork snapshot in the system host.
@protocol MusaicFMAppleMusicLibrary <NSObject>
- (instancetype)initWithPreferences:(Preferences *)preferences;
@property (nonatomic, readonly, copy) NSString *libraryIdentifier;
- (void)fetchArtworkWithProgress:(void (^)(NSUInteger completed, NSUInteger total))progress
                     completion:(void (^)(NSArray<Artwork *> *artworks, NSError *error))completion;
- (void)cancel;
@end

@interface Manager ()
@property (nonatomic, strong) NSURLSession *session;
@property (nonatomic, strong) Preferences *preferences;
@property (nonatomic, strong) NSMutableSet<NSURLSessionDataTask *> *activeTasks;
@property (nonatomic, strong) NSMutableArray *refreshWaiters;
@property (nonatomic) NSUInteger generation;
@property (nonatomic) BOOL refreshing;
@property (nonatomic) BOOL ownsSession;
@property (nonatomic, strong) id<MusaicFMAppleMusicLibrary> appleMusicLibrary;
@property (nonatomic) NSUInteger musicGeneration;
@end

@implementation Manager

- (instancetype)init
{
    NSURLSessionConfiguration *configuration = NSURLSessionConfiguration.defaultSessionConfiguration;
    configuration.timeoutIntervalForRequest = 20;
    configuration.timeoutIntervalForResource = 60;
    configuration.HTTPMaximumConnectionsPerHost = 2;
    NSURLSession *session = [NSURLSession sessionWithConfiguration:configuration delegate:nil delegateQueue:NSOperationQueue.mainQueue];
    self = [self initWithSession:session preferences:Preferences.preferences];
    if (self)
        self.ownsSession = YES;
    return self;
}

- (instancetype)initWithSession:(NSURLSession *)session preferences:(Preferences *)preferences
{
    self = [super init];
    if (self) {
        _session = session;
        _preferences = preferences;
        _activeTasks = [NSMutableSet new];
        _refreshWaiters = [NSMutableArray new];
    }
    return self;
}

- (void)dealloc
{
    [_appleMusicLibrary cancel];
    if (_ownsSession)
        [_session invalidateAndCancel];
}

- (void)cancelAllRequests
{
    self.generation += 1;
    self.musicGeneration += 1;
    id<MusaicFMAppleMusicLibrary> library = self.appleMusicLibrary;
    self.appleMusicLibrary = nil;
    [library cancel];
    for (NSURLSessionDataTask *task in self.activeTasks.copy)
        [task cancel];
    [self.activeTasks removeAllObjects];
    [self.refreshWaiters removeAllObjects];
    self.refreshing = NO;
}

- (void)performSpotifyUserAlbums:(void (^)(NSArray *))completion andFailure:(void (^)(NSError *))failure
{
    [self performSpotifyCollection:SpotifyCollectionAlbums completion:completion failure:failure];
}

- (void)performSpotifyReleases:(void (^)(NSArray *))completion andFailure:(void (^)(NSError *))failure
{
    [self performSpotifyCollection:SpotifyCollectionReleases completion:completion failure:failure];
}

- (void)performSpotifyLikedSongs:(void (^)(NSArray *))completion andFailure:(void (^)(NSError *))failure
{
    [self performSpotifyCollection:SpotifyCollectionTracks completion:completion failure:failure];
}

- (NSDictionary *)sourceIdentity
{
    return @{@"mode": @(self.preferences.mode),
             @"selectedSource": self.preferences.selectedSourceIdentifier ?: @"",
             @"lastfmUser": [self.preferences.lastfmUser copy] ?: @"",
             @"lastfmTag": [self.preferences.lastfmTag copy] ?: @"",
             @"lastfmWeekly": @(self.preferences.lastfmWeekly)};
}

- (void (^)(NSError *))failureRecordingForSource:(NSString *)source callback:(void (^)(NSError *))callback
{
    return ^(NSError *error) {
        if ([self.preferences respondsToSelector:@selector(noteArtworkFailure:forSourceIdentifier:atDate:)])
            [self.preferences noteArtworkFailure:error forSourceIdentifier:source atDate:NSDate.date];
        if (callback) callback(error);
    };
}

+ (Class)appleMusicLibraryClass
{
    return NSClassFromString(@"AppleMusicLibrary");
}

- (void)performAppleMusicLibraryWithProgress:(void (^)(NSUInteger, NSUInteger))progress
                                 completion:(void (^)(NSArray *))completion
                                 andFailure:(void (^)(NSError *))failure
{
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            Manager *self = weakSelf;
            if (self) [self performAppleMusicLibraryWithProgress:progress completion:completion andFailure:failure];
            else if (failure) failure([NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]);
        });
        return;
    }
    failure = [self failureRecordingForSource:self.preferences.selectedSourceIdentifier callback:failure];
    if (Preferences.isScreenSaverHost || self.preferences.usesSharedSnapshot) {
        if (failure) failure(ProviderError(4, @"Open MusaicFM Settings to refresh Apple Music artwork. The screensaver only reads saved artwork."));
        return;
    }
    if (self.preferences.mode < PreferencesModeAppleMusicLibrary || self.preferences.mode > PreferencesModeAppleMusicRecentlyPlayed) {
        if (failure) failure(ProviderError(4, @"Choose an Apple Music source before refreshing your library."));
        return;
    }
    NSUInteger operation = ++self.musicGeneration;
    id<MusaicFMAppleMusicLibrary> previous = self.appleMusicLibrary;
    self.appleMusicLibrary = nil;
    [previous cancel];
    // A synchronous cancellation callback may initiate a newer scan.
    if (self.musicGeneration != operation) return;
    Class libraryClass = [self.class appleMusicLibraryClass];
    id<MusaicFMAppleMusicLibrary> library = [libraryClass instancesRespondToSelector:@selector(initWithPreferences:)] ?
        [[libraryClass alloc] initWithPreferences:self.preferences] : nil;
    if (!library || ![library respondsToSelector:@selector(fetchArtworkWithProgress:completion:)] ||
        ![library respondsToSelector:@selector(cancel)] || ![library respondsToSelector:@selector(libraryIdentifier)]) {
        if (failure) failure(ProviderError(4, @"Apple Music artwork refresh is available in the MusaicFM Settings app. Open the companion app and try again."));
        return;
    }
    self.appleMusicLibrary = library;
    NSDictionary *source = self.sourceIdentity;
    NSUInteger generation = self.generation;
    __weak typeof(self) weakSelf = self;
    __weak id<MusaicFMAppleMusicLibrary> weakLibrary = library;
    [library fetchArtworkWithProgress:^(NSUInteger completed, NSUInteger total) {
        dispatch_block_t deliver = ^{
            Manager *self = weakSelf;
            id<MusaicFMAppleMusicLibrary> provider = weakLibrary;
            if (!self || !provider || self.generation != generation || self.musicGeneration != operation ||
                self.appleMusicLibrary != provider || ![source isEqual:self.sourceIdentity]) return;
            if (progress) progress(completed, total);
        };
        if (NSThread.isMainThread) deliver(); else dispatch_async(dispatch_get_main_queue(), deliver);
    } completion:^(NSArray<Artwork *> *artworks, NSError *error) {
        dispatch_block_t deliver = ^{
            Manager *self = weakSelf;
            id<MusaicFMAppleMusicLibrary> provider = weakLibrary;
            if (!self || !provider || self.generation != generation || self.musicGeneration != operation ||
                self.appleMusicLibrary != provider || ![source isEqual:self.sourceIdentity]) return;
            self.appleMusicLibrary = nil; // Reject duplicate/late provider callbacks.
            if (error) { if (failure) failure(error); return; }
            BOOL valid = [artworks isKindOfClass:NSArray.class] && artworks.count <= 5000;
            if (valid) for (id artwork in artworks) {
                if (![artwork isKindOfClass:Artwork.class]) { valid = NO; break; }
                NSURL *url = [artwork artworkUrl];
                if (![url isKindOfClass:NSURL.class] || !url.isFileURL || !url.path.length) { valid = NO; break; }
            }
            NSString *identifier = provider.libraryIdentifier;
            if (!valid || !NonemptyString(identifier)) {
                if (failure) failure(ProviderError(1, @"Apple Music returned an invalid artwork snapshot. Your previous artwork is preserved."));
                return;
            }
            NSString *previousIdentifier = self.preferences.appleMusicLibraryID;
            // The discovered library can differ from the last saved library. Apply
            // it only after guarding the user's requested selection, then assign
            // provenance through the normal atomic snapshot persistence path.
            self.preferences.appleMusicLibraryID = identifier;
            [self storeArtworks:artworks completion:completion failure:^(NSError *persistenceError) {
                self.preferences.appleMusicLibraryID = previousIdentifier;
                if (failure) failure(persistenceError);
            }];
        };
        if (NSThread.isMainThread) deliver(); else dispatch_async(dispatch_get_main_queue(), deliver);
    }];
}

- (NSURLRequest *)requestForCollection:(SpotifyCollection)collection offset:(NSUInteger)offset
{
    NSURLComponents *components = collection == SpotifyCollectionReleases ? Factory.spotifyNewReleases :
        (collection == SpotifyCollectionTracks ? Factory.spotifyTracks : Factory.spotifyAlbums);
    components.queryItems = @[[NSURLQueryItem queryItemWithName:@"limit" value:@"50"],
                             [NSURLQueryItem queryItemWithName:@"offset" value:@(offset).stringValue]];
    return [NSURLRequest requestWithURL:components.URL];
}

- (NSDictionary *)pageInResponse:(NSDictionary *)response collection:(SpotifyCollection)collection
{
    id page = collection == SpotifyCollectionReleases ? response[@"albums"] : response;
    if (![page isKindOfClass:NSDictionary.class] || ![page[@"items"] isKindOfClass:NSArray.class] ||
        ![page[@"total"] isKindOfClass:NSNumber.class])
        return nil;
    double total = [page[@"total"] doubleValue];
    // Bound untrusted pagination before allocating requests or starting a large fetch.
    if (!isfinite(total) || total < 0 || floor(total) != total || total > 1000000)
        return nil;
    if ((total > 0 && ![page[@"items"] count]) || (total == 0 && [page[@"items"] count]))
        return nil;
    return page;
}

- (void)performSpotifyCollection:(SpotifyCollection)collection completion:(void (^)(NSArray *))completion failure:(void (^)(NSError *))failure
{
    NSDictionary *source = self.sourceIdentity;
    failure = [self failureRecordingForSource:source[@"selectedSource"] callback:failure];
    void (^currentFailure)(NSError *) = ^(NSError *error) {
        if ([source isEqual:self.sourceIdentity] && failure) failure(error);
    };
    [self performSpotifyTokenRequest:@[[self requestForCollection:collection offset:0]]
               withCompletionHandler:^(NSArray *initialResponses) {
        if (![source isEqual:self.sourceIdentity]) return;
        NSDictionary *initial = [self pageInResponse:initialResponses.firstObject collection:collection];
        if (!initial) {
            if (failure) failure(ProviderError(1, @"The music service returned an invalid album page."));
            return;
        }
        NSMutableArray *requests = [NSMutableArray new];
        NSUInteger total = [initial[@"total"] unsignedIntegerValue];
        for (NSUInteger offset = 50; offset < total; offset += 50)
            [requests addObject:[self requestForCollection:collection offset:offset]];
        [self performSpotifyTokenRequest:requests withCompletionHandler:^(NSArray *remainingResponses) {
            if (![source isEqual:self.sourceIdentity]) return;
            NSMutableArray *responses = initialResponses.mutableCopy;
            [responses addObjectsFromArray:remainingResponses];
            NSMutableArray *albums = [NSMutableArray new];
            NSUInteger sourceCount = 0;
            for (NSDictionary *response in responses) {
                NSDictionary *page = [self pageInResponse:response collection:collection];
                if (!page) {
                    if (failure) failure(ProviderError(1, @"The music service returned an invalid album page."));
                    return;
                }
                sourceCount += [page[@"items"] count];
                for (id item in page[@"items"]) {
                    if (![item isKindOfClass:NSDictionary.class]) continue;
                    id album = item;
                    if (collection == SpotifyCollectionAlbums)
                        album = item[@"album"];
                    else if (collection == SpotifyCollectionTracks) {
                        id track = item[@"track"];
                        album = [track isKindOfClass:NSDictionary.class] ? track[@"album"] : nil;
                    }
                    if ([album isKindOfClass:NSDictionary.class])
                        [albums addObject:album];
                }
            }
            NSArray *artworks = [Parser parseSpotifyItems:albums];
            if (sourceCount && !artworks.count) {
                if (failure) failure(ProviderError(1, @"No usable artwork was returned by the music service."));
                return;
            }
            [self storeArtworks:artworks completion:completion failure:failure];
        } andFailure:currentFailure];
    } andFailure:currentFailure];
}

- (void)storeArtworks:(NSArray *)artworks completion:(void (^)(NSArray *))completion failure:(void (^)(NSError *))failure
{
    if ([self.preferences respondsToSelector:@selector(saveRefreshedArtworks:forSourceIdentifier:atDate:error:)]) {
        NSError *error;
        if (![self.preferences saveRefreshedArtworks:artworks forSourceIdentifier:self.preferences.selectedSourceIdentifier atDate:NSDate.date error:&error]) {
            if (failure) failure(error ?: ProviderError(3, @"Artwork could not be saved for the screensaver."));
        } else if (completion) completion(artworks);
        return;
    }
    NSArray *previousArtworks = self.preferences.artworks;
    NSString *previousSourceIdentifier = self.preferences.artworkSourceIdentifier;
    self.preferences.artworks = artworks;
    self.preferences.artworkSourceIdentifier = self.preferences.selectedSourceIdentifier;
    NSError *error;
    if (![self.preferences save:&error]) {
        self.preferences.artworks = previousArtworks;
        self.preferences.artworkSourceIdentifier = previousSourceIdentifier;
        if (failure) failure(error ?: ProviderError(3, @"Artwork could not be saved for the screensaver."));
        return;
    }
    if (completion) completion(artworks);
}

- (void)performSpotifyToken:(NSString *)code completionHandler:(dispatch_block_t)completion andFailure:(void (^)(NSError *))failure
{
    [self exchangeSpotifyCode:code verifier:nil completion:completion failure:failure];
}

- (void)performSpotifyToken:(NSString *)code codeVerifier:(NSString *)codeVerifier completionHandler:(dispatch_block_t)completion andFailure:(void (^)(NSError *))failure
{
    if (!NonemptyString(codeVerifier)) {
        if (failure) failure(ProviderError(1, @"Spotify sign-in requires a code verifier."));
        return;
    }
    [self exchangeSpotifyCode:code verifier:codeVerifier completion:completion failure:failure];
}

- (void)exchangeSpotifyCode:(NSString *)code verifier:(NSString *)verifier completion:(dispatch_block_t)completion failure:(void (^)(NSError *))failure
{
    if (!NonemptyString(code)) {
        if (failure) failure(ProviderError(1, @"Spotify did not return a sign-in code."));
        return;
    }
    NSMutableDictionary *body = [@{@"grant_type": @"authorization_code", @"code": code,
                                  @"redirect_uri": spotifyRedirectUrl, @"client_id": spotifyClientId} mutableCopy];
    if (verifier)
        body[@"code_verifier"] = verifier;
    else
        body[@"client_secret"] = spotifySecretId;
    [self performRequest:[self tokenRequestWithBody:body] withCompletionHandler:^(NSDictionary *response) {
        if (!NonemptyString(response[@"access_token"]) || !NonemptyString(response[@"refresh_token"])) {
            if (failure) failure(ProviderError(1, @"Spotify returned an invalid sign-in response."));
            return;
        }
        self.preferences.spotifyCode = nil;
        self.preferences.spotifyToken = response[@"access_token"];
        self.preferences.spotifyRefresh = response[@"refresh_token"];
        self.preferences.spotifyUsesPKCE = verifier != nil;
        // A new grant may belong to a different account. Clear its predecessor's
        // artwork before any credentials/settings are persisted together.
        if ([self.preferences respondsToSelector:@selector(invalidateArtworkCacheForSourcePrefix:)])
            [self.preferences invalidateArtworkCacheForSourcePrefix:@"spotify:"];
        BOOL spotifySelected = self.preferences.mode >= PreferencesModeSpotifyUser && self.preferences.mode <= PreferencesModeSpotifyLikedSongs;
        BOOL knownUnrelatedOwner = [self.preferences.artworkSourceIdentifier hasPrefix:@"lastfm:"] ||
            [self.preferences.artworkSourceIdentifier hasPrefix:@"applemusic:"];
        if (spotifySelected || !knownUnrelatedOwner) {
            self.preferences.artworks = @[];
            self.preferences.artworkSourceIdentifier = nil;
        }
        NSError *error;
        if (![self.preferences save:&error]) {
            // Keep remotely issued tokens in memory: a failed snapshot write may
            // follow a successful Keychain update, and old tokens may be invalid.
            if (failure) failure(error ?: ProviderError(3, @"Spotify sign-in could not be saved."));
            return;
        }
        if (completion) completion();
    } andFailure:failure];
}

- (NSMutableURLRequest *)tokenRequestWithBody:(NSDictionary *)body
{
    NSMutableURLRequest *request = [NSMutableURLRequest requestWithURL:Factory.spotifyToken.URL];
    request.HTTPMethod = @"POST";
    request.HTTPBody = [[Manager NSStringFromQueryParameters:body] dataUsingEncoding:NSUTF8StringEncoding];
    [request setValue:@"application/x-www-form-urlencoded; charset=utf-8" forHTTPHeaderField:@"Content-Type"];
    return request;
}

- (void)performLastfmTag:(void (^)(NSArray *))completion andFailure:(void (^)(NSError *))failure
{
    NSArray *items = @[[NSURLQueryItem queryItemWithName:@"tag" value:self.preferences.lastfmTag ?: @""],
                       [NSURLQueryItem queryItemWithName:@"method" value:@"tag.getTopAlbums"],
                       [NSURLQueryItem queryItemWithName:@"limit" value:@"500"]];
    [self performLastfmRequest:[Factory lastFmRequest:items apiKey:self.preferences.lastfmAPIKey] envelope:@"albums" completion:completion failure:failure];
}

- (void)performLastfmWeekly:(void (^)(NSArray *))completion andFailure:(void (^)(NSError *))failure
{
    NSMutableArray *items = [@[[NSURLQueryItem queryItemWithName:@"user" value:self.preferences.lastfmUser ?: @""],
                               [NSURLQueryItem queryItemWithName:@"method" value:@"user.gettopalbums"],
                               [NSURLQueryItem queryItemWithName:@"limit" value:@"500"]] mutableCopy];
    NSArray *periods = @[@"overall", @"7day", @"1month", @"3month", @"6month", @"12month"];
    NSInteger period = self.preferences.lastfmWeekly;
    if (period >= 0 && period < (NSInteger)periods.count)
        [items addObject:[NSURLQueryItem queryItemWithName:@"period" value:periods[period]]];
    [self performLastfmRequest:[Factory lastFmRequest:items apiKey:self.preferences.lastfmAPIKey] envelope:@"topalbums" completion:completion failure:failure];
}

- (void)performLastfmRequest:(NSURLRequest *)request envelope:(NSString *)envelope completion:(void (^)(NSArray *))completion failure:(void (^)(NSError *))failure
{
    NSDictionary *source = self.sourceIdentity;
    failure = [self failureRecordingForSource:source[@"selectedSource"] callback:failure];
    [self performRequest:request withCompletionHandler:^(NSDictionary *response) {
        if (![source isEqual:self.sourceIdentity]) return;
        id page = response[envelope];
        id items = [page isKindOfClass:NSDictionary.class] ? page[@"album"] : nil;
        // Last.fm sometimes represents a single result as an object.
        if ([items isKindOfClass:NSDictionary.class]) items = @[items];
        if (![items isKindOfClass:NSArray.class]) {
            if (failure) failure(ProviderError(1, @"Last.fm returned an invalid album list."));
            return;
        }
        NSArray *artworks = [Parser parseItems:items];
        if ([items count] && !artworks.count) {
            if (failure) failure(ProviderError(1, @"Last.fm returned no usable artwork."));
            return;
        }
        [self storeArtworks:artworks completion:completion failure:failure];
    } andFailure:^(NSError *error) {
        if ([source isEqual:self.sourceIdentity] && failure) failure(error);
    }];
}

- (void)performSpotifyTokenRequest:(NSArray *)requests withCompletionHandler:(void (^)(NSArray *))completion andFailure:(void (^)(NSError *))failure
{
    [self performSpotifyRequests:requests index:0 responses:[NSMutableArray new] completion:completion failure:failure];
}

- (void)performSpotifyRequests:(NSArray *)requests index:(NSUInteger)index responses:(NSMutableArray *)responses completion:(void (^)(NSArray *))completion failure:(void (^)(NSError *))failure
{
    if (index == requests.count) {
        if (completion) completion(responses.copy);
        return;
    }
    // Serial pages avoid firing a whole large library at the API at once.
    [self performSpotifyRequest:requests[index] retried:NO completion:^(NSDictionary *response) {
        [responses addObject:response];
        [self performSpotifyRequests:requests index:index + 1 responses:responses completion:completion failure:failure];
    } failure:failure];
}

- (void)performSpotifyRequest:(NSURLRequest *)request retried:(BOOL)retried completion:(void (^)(NSDictionary *))completion failure:(void (^)(NSError *))failure
{
    NSString *token = self.preferences.spotifyToken;
    if (!NonemptyString(token)) {
        if (retried) {
            if (failure) failure(ProviderError(401, @"Sign in to Spotify again to refresh your artwork."));
            return;
        }
        [self refreshSpotifyToken:^(NSError *error) {
            if (error) { if (failure) failure(error); }
            else [self performSpotifyRequest:request retried:YES completion:completion failure:failure];
        }];
        return;
    }
    NSMutableURLRequest *authenticated = request.mutableCopy;
    [authenticated setValue:[@"Bearer " stringByAppendingString:token] forHTTPHeaderField:@"Authorization"];
    [self performRequest:authenticated withCompletionHandler:completion andFailure:^(NSError *error) {
        if ([error.userInfo[HTTPStatusKey] integerValue] != 401 || retried) {
            if (failure) failure(error);
            return;
        }
        if (![token isEqual:self.preferences.spotifyToken] && NonemptyString(self.preferences.spotifyToken)) {
            [self performSpotifyRequest:request retried:YES completion:completion failure:failure];
            return;
        }
        [self refreshSpotifyToken:^(NSError *refreshError) {
            if (refreshError) { if (failure) failure(refreshError); }
            else [self performSpotifyRequest:request retried:YES completion:completion failure:failure];
        }];
    }];
}

- (void)refreshSpotifyToken:(void (^)(NSError *))completion
{
    [self.refreshWaiters addObject:[completion copy]];
    if (self.refreshing) return;
    self.refreshing = YES;
    if (!NonemptyString(self.preferences.spotifyRefresh)) {
        [self finishRefresh:ProviderError(401, @"Sign in to Spotify again to refresh your artwork.")];
        return;
    }
    NSMutableDictionary *body = [@{@"grant_type": @"refresh_token", @"refresh_token": self.preferences.spotifyRefresh} mutableCopy];
    if (self.preferences.spotifyUsesPKCE)
        body[@"client_id"] = spotifyClientId;
    NSMutableURLRequest *request = [self tokenRequestWithBody:body];
    if (!self.preferences.spotifyUsesPKCE) {
        NSData *data = [[NSString stringWithFormat:@"%@:%@", spotifyClientId, spotifySecretId] dataUsingEncoding:NSUTF8StringEncoding];
        [request setValue:[@"Basic " stringByAppendingString:[data base64EncodedStringWithOptions:0]] forHTTPHeaderField:@"Authorization"];
    }
    [self performRequest:request withCompletionHandler:^(NSDictionary *response) {
        if (!NonemptyString(response[@"access_token"]) ||
            (response[@"refresh_token"] && !NonemptyString(response[@"refresh_token"]))) {
            [self finishRefresh:ProviderError(1, @"Spotify returned an invalid token refresh response.")];
            return;
        }
        self.preferences.spotifyToken = response[@"access_token"];
        if (NonemptyString(response[@"refresh_token"]))
            self.preferences.spotifyRefresh = response[@"refresh_token"];
        NSError *error;
        if (![self.preferences save:&error]) {
            [self finishRefresh:error ?: ProviderError(3, @"Spotify token refresh could not be saved.")];
            return;
        }
        [self finishRefresh:nil];
    } andFailure:^(NSError *error) {
        if ([error.userInfo[APIErrorKey] isEqual:@"invalid_grant"]) {
            // Losing authorization must not destroy the last successful artwork cache.
            [self.preferences clearSpotifyCredentials];
            NSError *persistenceError;
            if (![self.preferences save:&persistenceError] && persistenceError) {
                [self finishRefresh:persistenceError];
                return;
            }
        }
        [self finishRefresh:error];
    }];
}

- (void)finishRefresh:(NSError *)error
{
    NSArray *waiters = self.refreshWaiters.copy;
    [self.refreshWaiters removeAllObjects];
    self.refreshing = NO;
    for (void (^waiter)(NSError *) in waiters)
        waiter(error);
}

- (NSURLSessionDataTask *)performRequest:(NSURLRequest *)request withCompletionHandler:(void (^)(NSDictionary *))completion andFailure:(void (^)(NSError *))failure
{
    NSUInteger generation = self.generation;
    __weak typeof(self) weakSelf = self;
    __block __weak NSURLSessionDataTask *weakTask;
    NSURLSessionDataTask *task = [self.session dataTaskWithRequest:request completionHandler:^(NSData *data, NSURLResponse *response, NSError *transportError) {
        dispatch_block_t deliver = ^{
            Manager *self = weakSelf;
            if (!self) return;
            NSURLSessionDataTask *finishedTask = weakTask;
            if (finishedTask) [self.activeTasks removeObject:finishedTask];
            if (generation != self.generation) return;
            if (transportError) {
                // NSURLSession errors can contain the full failing URL, including
                // a private Last.fm API key. Expose a useful status without it.
                NSString *message = @"The music service could not be reached. Check your connection and try again.";
                if ([transportError.domain isEqual:NSURLErrorDomain] && transportError.code == NSURLErrorTimedOut)
                    message = @"The music service request timed out. Please try again.";
                else if ([transportError.domain isEqual:NSURLErrorDomain] && transportError.code == NSURLErrorCancelled)
                    message = @"The music service request was cancelled.";
                if (failure) failure([NSError errorWithDomain:transportError.domain code:transportError.code
                                                    userInfo:@{NSLocalizedDescriptionKey: message}]);
                return;
            }
            NSHTTPURLResponse *http = [response isKindOfClass:NSHTTPURLResponse.class] ? (id)response : nil;
            NSError *parseError;
            id object = data.length ? [NSJSONSerialization JSONObjectWithData:data options:0 error:&parseError] : nil;
            NSDictionary *dictionary = [object isKindOfClass:NSDictionary.class] ? object : nil;
            id apiError = dictionary[@"error"];
            if (apiError == NSNull.null) apiError = nil;
            if (!http || http.statusCode < 200 || http.statusCode >= 300 || apiError) {
                NSInteger status = http.statusCode;
                NSMutableDictionary *info = [NSMutableDictionary new];
                if ([apiError isKindOfClass:NSDictionary.class]) {
                    id apiStatus = apiError[@"status"];
                    if ([apiStatus isKindOfClass:NSNumber.class]) status = [apiStatus integerValue];
                } else if ([apiError isKindOfClass:NSString.class] || [apiError isKindOfClass:NSNumber.class]) {
                    info[APIErrorKey] = [apiError description];
                }
                info[HTTPStatusKey] = @(status);
                info[NSLocalizedDescriptionKey] = status >= 400 ? [NSString stringWithFormat:@"The music service returned HTTP %ld.", (long)status] : @"The music service rejected the request.";
                if (status == 403 && [request.URL.host.lowercaseString isEqual:@"ws.audioscrobbler.com"] &&
                    [info[APIErrorKey] isEqual:@"33"]) {
                    info[NSLocalizedDescriptionKey] = @"Last.fm requires the API key owner to have Pro. Add your own eligible API key in MusaicFM Preferences.";
                }
                NSString *retryAfter = [http valueForHTTPHeaderField:@"Retry-After"];
                if (retryAfter) info[@"RetryAfter"] = retryAfter;
                if (failure) failure([NSError errorWithDomain:ProviderErrorDomain code:status ?: 2 userInfo:info]);
                return;
            }
            if (parseError || !dictionary) {
                if (failure) failure(ProviderError(1, @"The music service returned invalid JSON."));
                return;
            }
            if (completion) completion(dictionary);
        };
        if (NSThread.isMainThread) deliver();
        else dispatch_async(dispatch_get_main_queue(), deliver);
    }];
    weakTask = task;
    [self.activeTasks addObject:task];
    [task resume];
    return task;
}

+ (NSString *)NSStringFromQueryParameters:(NSDictionary *)queryParameters
{
    NSMutableArray *parts = [NSMutableArray new];
    NSCharacterSet *allowed = [NSCharacterSet characterSetWithCharactersInString:@"ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"];
    for (NSString *key in [[queryParameters allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        NSString *value = [queryParameters[key] description];
        [parts addObject:[NSString stringWithFormat:@"%@=%@", [key stringByAddingPercentEncodingWithAllowedCharacters:allowed], [value stringByAddingPercentEncodingWithAllowedCharacters:allowed]]];
    }
    return [parts componentsJoinedByString:@"&"];
}

@end
