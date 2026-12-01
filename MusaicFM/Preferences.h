//
//  Preferences.h
//  MusaicFM
//
//  Created by Dennis Oberhoff on 14/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

#import <Foundation/Foundation.h>

typedef NS_ENUM (NSUInteger, PreferencesMode) {
    PreferencesModeLastFmUser = 0,
    PreferencesModeTag = 1,
    PreferencesModeSpotifyUser = 2,
    PreferencesModeSpotifyReleases = 3,
    PreferencesModeSpotifyLikedSongs = 4,
    PreferencesModeSpotifyArtists = 5,
    PreferencesModeAppleMusicLibrary = 6,
    PreferencesModeAppleMusicFavouriteAlbums = 7,
    PreferencesModeAppleMusicFavouriteSongs = 8,
    PreferencesModeAppleMusicPlaylist = 9,
    PreferencesModeAppleMusicRecentlyAdded = 10,
    PreferencesModeAppleMusicRecentlyPlayed = 11,
};

FOUNDATION_EXPORT NSString *const MusaicFMPreferencesDidChangeNotification;
FOUNDATION_EXPORT NSString *const MusaicFMSpotifyCredentialsDidChangeNotification;

typedef NS_OPTIONS(NSUInteger, MusaicArtworkTransitionStyles) {
    MusaicArtworkTransitionFade = 1,
    MusaicArtworkTransitionFlip = 2,
    MusaicArtworkTransitionSlideLeft = 4,
    MusaicArtworkTransitionSlideRight = 8,
    MusaicArtworkTransitionSlideUp = 16,
    MusaicArtworkTransitionSlideDown = 32,
    MusaicArtworkTransitionAll = 63
};

@interface Preferences : NSObject <NSSecureCoding>

@property (nonatomic, readwrite, assign) PreferencesMode mode;

@property (nonatomic, readwrite, strong) NSString *spotifyToken;
@property (nonatomic, readwrite, strong) NSString *spotifyRefresh;
@property (nonatomic, readwrite, strong) NSString *spotifyCode;
@property (nonatomic, readwrite, assign) BOOL spotifyUsesPKCE;

@property (nonatomic, readwrite, strong) NSString *lastfmUser;
@property (nonatomic, readwrite, strong) NSString *lastfmTag;
@property (nonatomic, copy) NSString *lastfmAPIKey;
@property (nonatomic, copy) NSString *appleMusicPlaylistID;
@property (nonatomic, copy) NSString *appleMusicPlaylistName;
@property (nonatomic, copy) NSString *appleMusicLibraryID;
@property (nonatomic) NSInteger appleMusicLimit;

@property (nonatomic, readwrite, assign) NSInteger rows;
@property (nonatomic, readwrite, assign) NSInteger delays;
@property (nonatomic) NSInteger artworkChangesMinimum;
@property (nonatomic) NSInteger artworkChangesMaximum;
@property (nonatomic) NSUInteger artworkTransitionStyles;
@property (nonatomic, readwrite, assign) NSInteger lastfmWeekly;

@property (nonatomic, readwrite, strong) NSArray *artworks;
@property (nonatomic, copy) NSString *artworkSourceIdentifier;
@property (nonatomic, readonly) BOOL usesSharedSnapshot;
@property (nonatomic, readonly, strong) NSError *lastPersistenceError;

- (void)synchronize;
- (BOOL)save:(NSError **)error;
- (void)reload;
- (void)validate;
- (NSString *)selectedSourceIdentifier;
// Helper-only source history. Nil means unknown/stale; an empty array is a
// valid successful result. Freshness is measured from the provider success,
// never from saving a row, delay, or transition change.
- (NSArray *)cachedArtworkForSourceIdentifier:(NSString *)source;
- (NSArray *)freshArtworkForSourceIdentifier:(NSString *)source now:(NSDate *)now;
- (NSDate *)artworkLastSuccessForSourceIdentifier:(NSString *)source;
- (NSDate *)retryAfterForSourceIdentifier:(NSString *)source now:(NSDate *)now;
- (void)noteArtworkSuccess:(NSArray *)artworks forSourceIdentifier:(NSString *)source atDate:(NSDate *)date;
- (void)noteArtworkFailure:(NSError *)error forSourceIdentifier:(NSString *)source atDate:(NSDate *)date;
- (void)invalidateArtworkCacheForSourcePrefix:(NSString *)prefix;
- (BOOL)saveRefreshedArtworks:(NSArray *)artworks forSourceIdentifier:(NSString *)source
                      atDate:(NSDate *)date error:(NSError **)error;
- (BOOL)importLegacySettingsFromURL:(NSURL *)url error:(NSError **)error;
- (void)clear;
- (void)clearSpotifyCredentials;
- (BOOL)saveLastfmAPIKey:(NSString *)apiKey error:(NSError **)error;
+ (Preferences *)preferences;
+ (NSURL *)sharedSnapshotURL;
+ (BOOL)isScreenSaverHost;

@end
