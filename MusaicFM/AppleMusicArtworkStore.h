#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

FOUNDATION_EXPORT NSString *const AppleMusicArtworkStoreErrorDomain;

typedef NS_ENUM(NSInteger, AppleMusicArtworkStoreError) {
    AppleMusicArtworkStoreErrorInvalidImage = 1,
    AppleMusicArtworkStoreErrorUnsafeStorage = 2,
    AppleMusicArtworkStoreErrorWriteFailed = 3,
    AppleMusicArtworkStoreErrorCapacityExceeded = 4,
    AppleMusicArtworkStoreErrorCancelled = 5,
};

// Helper-only, synchronous image storage. Call from the importer's background
// queue. Original Music file paths and image metadata never enter the cache.
@interface AppleMusicArtworkStore : NSObject
@property (nonatomic, readonly, copy) NSURL *directoryURL;
@property (nonatomic, readonly) unsigned long long maximumCacheBytes;

- (instancetype)init;
- (instancetype)initWithDirectory:(NSURL *)directory;
- (instancetype)initWithDirectory:(NSURL *)directory maximumCacheBytes:(unsigned long long)maximumCacheBytes;

- (nullable NSURL *)storeArtworkData:(NSData *)data error:(NSError * _Nullable * _Nullable)error;
// Returning YES from cancellationCheck cancels before publishing a new file.
// Existing files are never removed or replaced, including during cancellation.
- (nullable NSURL *)storeArtworkData:(NSData *)data
                  cancellationCheck:(BOOL (^ _Nullable)(void))cancellationCheck
                              error:(NSError * _Nullable * _Nullable)error;
@end

NS_ASSUME_NONNULL_END
