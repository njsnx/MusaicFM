// Read-only subset of Music's public scripting dictionary.
// Selector names and four-character codes match com.apple.Music.sdef on macOS 27.
// This header intentionally declares no playback, download, or mutation commands.

#import <AppKit/AppKit.h>
#import <ScriptingBridge/ScriptingBridge.h>

NS_ASSUME_NONNULL_BEGIN

@class MusicTrack, MusicPlaylist, MusicArtwork, MusicSource;

typedef NS_ENUM(OSType, MusicESrc) { MusicESrcLibrary = 'kLib' };

typedef NS_ENUM(OSType, MusicESpK) {
    MusicESpKNone = 'kNon',
    MusicESpKFolder = 'kSpF',
    MusicESpKGenius = 'kSpG',
    MusicESpKLibrary = 'kSpL',
    MusicESpKMusic = 'kSpZ',
    MusicESpKPurchasedMusic = 'kSpM'
};

typedef NS_ENUM(OSType, MusicEMdK) {
    MusicEMdKSong = 'kMdS',
    MusicEMdKMusicVideo = 'kVdV',
    MusicEMdKMovie = 'kVdM',
    MusicEMdKTVShow = 'kVdT',
    MusicEMdKUnknown = 'kUnk'
};

typedef NS_ENUM(OSType, MusicEClS) {
    MusicEClSUnknown = 'kUnk',
    MusicEClSPurchased = 'kPur',
    MusicEClSMatched = 'kMat',
    MusicEClSUploaded = 'kUpl',
    MusicEClSIneligible = 'kRej',
    MusicEClSRemoved = 'kRem',
    MusicEClSError = 'kErr',
    MusicEClSDuplicate = 'kDup',
    MusicEClSSubscription = 'kSub',
    MusicEClSPrerelease = 'kPrR',
    MusicEClSNoLongerAvailable = 'kRev',
    MusicEClSNotUploaded = 'kUpP'
};

// Obtain the dynamic application through SBApplication; do not instantiate these
// declaration-only scripting classes directly.
@interface MusicApplication : SBApplication
- (SBElementArray<MusicTrack *> *)tracks;
- (SBElementArray<MusicPlaylist *> *)playlists;
- (SBElementArray<MusicSource *> *)sources;
@end

@interface MusicItem : SBObject
@property (nonatomic, copy, readonly, nullable) NSString *persistentID;
@property (nonatomic, copy, readonly, nullable) NSString *name;
@end

@interface MusicTrack : MusicItem
- (SBElementArray<MusicArtwork *> *)artworks;
@property (nonatomic, copy, readonly, nullable) NSString *album;
@property (nonatomic, copy, readonly, nullable) NSString *albumArtist;
@property (nonatomic, copy, readonly, nullable) NSString *artist;
@property (nonatomic, readonly) BOOL compilation;
@property (nonatomic, readonly) NSInteger year;
@property (nonatomic, readonly) BOOL favorited;
@property (nonatomic, readonly) BOOL albumFavorited;
@property (nonatomic, readonly) MusicEClS cloudStatus;
@property (nonatomic, copy, readonly, nullable) NSDate *dateAdded;
@property (nonatomic, copy, readonly, nullable) NSDate *playedDate;
@property (nonatomic, readonly) NSInteger playedCount;
@property (nonatomic, readonly) MusicEMdK mediaKind;
@end

@interface MusicPlaylist : MusicItem
- (SBElementArray<MusicTrack *> *)tracks;
- (SBElementArray<MusicArtwork *> *)artworks;
@property (nonatomic, readonly) BOOL visible;
@property (nonatomic, readonly) BOOL favorited;
@property (nonatomic, readonly) MusicESpK specialKind;
@property (nonatomic, copy, readonly, nullable) MusicPlaylist *parent;
@end

@interface MusicArtwork : MusicItem
// Music's sdef declares raw data as "any"; validate the returned object before
// treating it as NSData. The picture-form getter is an NSImage in sdp output.
@property (nonatomic, copy, readonly, nullable) id rawData;
@property (nonatomic, copy, readonly, nullable) NSImage *data;
@property (nonatomic, readonly) BOOL downloaded;
@end

@interface MusicSource : MusicItem
- (SBElementArray<MusicPlaylist *> *)libraryPlaylists;
@property (nonatomic, readonly) MusicESrc kind;
@end

@interface MusicFileTrack : MusicTrack
@property (nonatomic, copy, readonly, nullable) NSURL *location;
@end

NS_ASSUME_NONNULL_END
