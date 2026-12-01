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
};

FOUNDATION_EXPORT NSString *const MusaicFMPreferencesDidChangeNotification;
FOUNDATION_EXPORT NSString *const MusaicFMSpotifyCredentialsDidChangeNotification;

@interface Preferences : NSObject <NSSecureCoding>

@property (nonatomic, readwrite, assign) PreferencesMode mode;

@property (nonatomic, readwrite, strong) NSString *spotifyToken;
@property (nonatomic, readwrite, strong) NSString *spotifyRefresh;
@property (nonatomic, readwrite, strong) NSString *spotifyCode;
@property (nonatomic, readwrite, assign) BOOL spotifyUsesPKCE;

@property (nonatomic, readwrite, strong) NSString *lastfmUser;
@property (nonatomic, readwrite, strong) NSString *lastfmTag;
@property (nonatomic, copy) NSString *lastfmAPIKey;

@property (nonatomic, readwrite, assign) NSInteger rows;
@property (nonatomic, readwrite, assign) NSInteger delays;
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
- (BOOL)importLegacySettingsFromURL:(NSURL *)url error:(NSError **)error;
- (void)clear;
- (void)clearSpotifyCredentials;
- (BOOL)saveLastfmAPIKey:(NSString *)apiKey error:(NSError **)error;
+ (Preferences *)preferences;
+ (NSURL *)sharedSnapshotURL;
+ (BOOL)isScreenSaverHost;

@end
