#import <Foundation/Foundation.h>

@class Artwork, Preferences, AppleMusicArtworkStore;

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSErrorDomain const AppleMusicLibraryErrorDomain;
typedef NS_ERROR_ENUM(AppleMusicLibraryErrorDomain, AppleMusicLibraryError) {
    AppleMusicLibraryErrorPermissionDenied = 1,
    AppleMusicLibraryErrorUnavailable = 2,
    AppleMusicLibraryErrorInvalidResponse = 3,
    AppleMusicLibraryErrorTimedOut = 4,
    AppleMusicLibraryErrorCancelled = 5,
    AppleMusicLibraryErrorArtworkUnavailable = 6,
    AppleMusicLibraryErrorLibraryChanged = 7
};

// Synchronous, read-only seam for isolated tests. Production uses Music's public
// scripting dictionary on the provider's serial queue. Track dictionaries use
// id/album/albumArtist/artist/compilation/year/favorited/albumFavorited/cloudStatus/
// dateAdded/playedDate/mediaKind; playlist dictionaries use id/name.
@protocol AppleMusicLibraryDataSource <NSObject>
- (nullable NSString *)libraryIdentifierWithError:(NSError **)error;
- (nullable NSArray<NSDictionary *> *)playlistsWithError:(NSError **)error;
- (nullable NSArray<NSDictionary *> *)tracksForPlaylistIdentifier:(nullable NSString *)identifier error:(NSError **)error;
- (nullable NSData *)artworkDataForTrackIdentifier:(NSString *)identifier error:(NSError **)error;
@optional
- (void)setCancellationCheck:(BOOL (^)(void))isCancelled;
- (void)setQueryMode:(NSInteger)mode;
// Probe only: absence is distinct from an unsupported/unknown location getter.
- (BOOL)trackHasLocalLocation:(NSString *)identifier known:(BOOL *)known;
// Static stage codes, timings, numeric counts, and class names only.
- (NSDictionary<NSString *, id> *)diagnosticInfo;
@end

@interface AppleMusicLibrary : NSObject
@property (atomic, copy, readonly, nullable) NSString *libraryIdentifier;
@property (atomic, copy, readonly) NSDictionary<NSString *, NSNumber *> *statistics;
@property (atomic, copy, readonly) NSDictionary<NSString *, id> *debugInfo;

- (instancetype)initWithPreferences:(Preferences *)preferences;
- (instancetype)initWithPreferences:(Preferences *)preferences
                             source:(id<AppleMusicLibraryDataSource>)source
                       artworkStore:(AppleMusicArtworkStore *)artworkStore NS_DESIGNATED_INITIALIZER;
- (instancetype)init NS_UNAVAILABLE;

// All completions and progress are delivered on the main thread. Starting any
// operation supersedes its predecessor with one cancellation completion.
- (void)loadPlaylistsWithCompletion:(void (^)(NSArray<NSDictionary *> *_Nullable playlists, NSError *_Nullable error))completion;
- (void)fetchArtworkWithProgress:(nullable void (^)(NSUInteger completed, NSUInteger total))progress
                     completion:(void (^)(NSArray<Artwork *> *_Nullable artworks, NSError *_Nullable error))completion;
// Inspects the configured source (modes 6...11; legacy modes default to 6).
// Counts only; samples at most five artwork records and writes no cache files.
- (void)probeLibraryWithCompletion:(void (^)(NSDictionary<NSString *, NSNumber *> *_Nullable counts, NSError *_Nullable error))completion;
- (void)cancel;
@end

NS_ASSUME_NONNULL_END
