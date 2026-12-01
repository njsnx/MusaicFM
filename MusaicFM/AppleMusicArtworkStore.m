#import "AppleMusicArtworkStore.h"
#import "Preferences.h"
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/stat.h>
#import <sys/file.h>
#import <sys/stdio.h>
#import <fcntl.h>
#import <unistd.h>
#import <dirent.h>
#import <errno.h>
#import <limits.h>
#import <math.h>

NSString *const AppleMusicArtworkStoreErrorDomain = @"com.obrhoff.MusaicFM.AppleMusicArtworkStore";
static const NSUInteger MaximumInputBytes = 16 * 1024 * 1024;
static const NSUInteger MaximumImageBytes = 4 * 1024 * 1024;
static const unsigned long long DefaultMaximumCacheBytes = 512ULL * 1024 * 1024;
static const NSUInteger MaximumImageSide = 600;

static BOOL StoreFailure(NSError **error, AppleMusicArtworkStoreError code, NSString *message)
{
    if (error) *error = [NSError errorWithDomain:AppleMusicArtworkStoreErrorDomain code:code
                                      userInfo:@{NSLocalizedDescriptionKey: message}];
    return NO;
}

static BOOL IsCancelled(BOOL (^check)(void), NSError **error)
{
    if (check && check()) {
        StoreFailure(error, AppleMusicArtworkStoreErrorCancelled, @"The Apple Music artwork import was cancelled.");
        return YES;
    }
    return NO;
}

static BOOL PrivateDirectory(struct stat info)
{
    return S_ISDIR(info.st_mode) && info.st_uid == geteuid() && (info.st_mode & 0077) == 0;
}

static BOOL PrivateFile(struct stat info)
{
    return S_ISREG(info.st_mode) && info.st_uid == geteuid() &&
        (info.st_mode & 0077) == 0 && info.st_nlink == 1 && info.st_size >= 0;
}

// ImageIO adds technical EXIF even for newly drawn pixels. Remove metadata
// header segments from our own encoded JPEG; retain its fresh sRGB ICC profile.
static NSData *JPEGWithoutMetadata(NSData *data)
{
    const unsigned char *bytes = data.bytes;
    if (data.length < 4 || bytes[0] != 0xff || bytes[1] != 0xd8 ||
        bytes[data.length - 2] != 0xff || bytes[data.length - 1] != 0xd9) return nil;
    NSMutableData *result = [NSMutableData dataWithBytes:bytes length:2];
    NSUInteger cursor = 2;
    while (cursor < data.length) {
        NSUInteger start = cursor;
        if (bytes[cursor] != 0xff) return nil;
        while (cursor < data.length && bytes[cursor] == 0xff) cursor++;
        if (cursor >= data.length) return nil;
        unsigned char marker = bytes[cursor++];
        if (marker == 0 || marker == 0xd8 || marker == 0xd9 ||
            cursor + 2 > data.length) return nil;
        NSUInteger length = ((NSUInteger)bytes[cursor] << 8) | bytes[cursor + 1];
        if (length < 2 || length > data.length - cursor) return nil;
        if (marker == 0xda) {
            // Only header metadata is emitted by the fresh ImageIO encoder.
            [result appendBytes:bytes + start length:data.length - start];
            return result;
        }
        NSUInteger end = cursor + length;
        if (marker != 0xe1 && marker != 0xed && marker != 0xfe)
            [result appendBytes:bytes + start length:end - start];
        cursor = end;
    }
    return nil;
}

@implementation AppleMusicArtworkStore

- (instancetype)init
{
    NSURL *directory = [Preferences.sharedSnapshotURL.URLByDeletingLastPathComponent URLByAppendingPathComponent:@"artwork" isDirectory:YES];
    return [self initWithDirectory:directory];
}

- (instancetype)initWithDirectory:(NSURL *)directory
{
    return [self initWithDirectory:directory maximumCacheBytes:DefaultMaximumCacheBytes];
}

- (instancetype)initWithDirectory:(NSURL *)directory maximumCacheBytes:(unsigned long long)maximumCacheBytes
{
    self = [super init];
    if (self) {
        _directoryURL = [directory copy];
        _maximumCacheBytes = maximumCacheBytes;
    }
    return self;
}

- (NSData *)normalizedArtwork:(NSData *)data error:(NSError **)error
{
    if (![data isKindOfClass:NSData.class] || !data.length || data.length > MaximumInputBytes) {
        StoreFailure(error, AppleMusicArtworkStoreErrorInvalidImage, @"Music artwork is empty or exceeds the supported image size.");
        return nil;
    }
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageSourceShouldCache: @NO});
    if (!source || !CGImageSourceGetCount(source)) {
        if (source) CFRelease(source);
        StoreFailure(error, AppleMusicArtworkStoreErrorInvalidImage, @"Music artwork could not be decoded as an image.");
        return nil;
    }
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, NULL));
    id widthValue = properties[(__bridge NSString *)kCGImagePropertyPixelWidth];
    id heightValue = properties[(__bridge NSString *)kCGImagePropertyPixelHeight];
    double width = [widthValue isKindOfClass:NSNumber.class] ? [widthValue doubleValue] : 0;
    double height = [heightValue isKindOfClass:NSNumber.class] ? [heightValue doubleValue] : 0;
    if (!isfinite(width) || !isfinite(height) || width < 1 || height < 1 ||
        width > 20000 || height > 20000 || width * height > 40000000) {
        CFRelease(source);
        StoreFailure(error, AppleMusicArtworkStoreErrorInvalidImage, @"Music artwork has invalid or unsupported pixel dimensions.");
        return nil;
    }
    CGImageRef thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, (__bridge CFDictionaryRef)@{
        (__bridge NSString *)kCGImageSourceCreateThumbnailFromImageAlways: @YES,
        (__bridge NSString *)kCGImageSourceCreateThumbnailWithTransform: @YES,
        (__bridge NSString *)kCGImageSourceThumbnailMaxPixelSize: @(MaximumImageSide),
        (__bridge NSString *)kCGImageSourceShouldCacheImmediately: @YES});
    CFRelease(source);
    size_t outputWidth = thumbnail ? CGImageGetWidth(thumbnail) : 0;
    size_t outputHeight = thumbnail ? CGImageGetHeight(thumbnail) : 0;
    if (!outputWidth || !outputHeight || outputWidth > MaximumImageSide || outputHeight > MaximumImageSide) {
        if (thumbnail) CGImageRelease(thumbnail);
        StoreFailure(error, AppleMusicArtworkStoreErrorInvalidImage, @"Music artwork could not be normalized safely.");
        return nil;
    }
    // Drawing fresh pixels strips EXIF, GPS, comments and source color profiles.
    CGColorSpaceRef colorSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef context = CGBitmapContextCreate(NULL, outputWidth, outputHeight, 8, 0, colorSpace,
        (CGBitmapInfo)kCGImageAlphaNoneSkipLast | kCGBitmapByteOrder32Big);
    CGColorSpaceRelease(colorSpace);
    if (!context) {
        CGImageRelease(thumbnail);
        StoreFailure(error, AppleMusicArtworkStoreErrorInvalidImage, @"Music artwork could not be normalized safely.");
        return nil;
    }
    CGContextSetRGBFillColor(context, 0, 0, 0, 1);
    CGContextFillRect(context, CGRectMake(0, 0, outputWidth, outputHeight));
    CGContextSetInterpolationQuality(context, kCGInterpolationHigh);
    CGContextDrawImage(context, CGRectMake(0, 0, outputWidth, outputHeight), thumbnail);
    CGImageRelease(thumbnail);
    CGImageRef normalized = CGBitmapContextCreateImage(context);
    CGContextRelease(context);
    NSMutableData *encoded = [NSMutableData new];
    CGImageDestinationRef destination = normalized ? CGImageDestinationCreateWithData((__bridge CFMutableDataRef)encoded, CFSTR("public.jpeg"), 1, NULL) : NULL;
    if (destination) CGImageDestinationAddImage(destination, normalized,
        (__bridge CFDictionaryRef)@{(__bridge NSString *)kCGImageDestinationLossyCompressionQuality: @0.9});
    BOOL finalized = destination && CGImageDestinationFinalize(destination);
    if (destination) CFRelease(destination);
    if (normalized) CGImageRelease(normalized);
    if (!finalized || !encoded.length || encoded.length > MaximumImageBytes) {
        StoreFailure(error, AppleMusicArtworkStoreErrorInvalidImage, @"Music artwork could not be encoded within the supported image size.");
        return nil;
    }
    NSData *stripped = JPEGWithoutMetadata(encoded);
    if (!stripped.length) {
        StoreFailure(error, AppleMusicArtworkStoreErrorInvalidImage, @"Music artwork metadata could not be removed safely.");
        return nil;
    }
    return stripped;
}

- (int)openCacheDirectory:(NSError **)error
{
    NSURL *directory = self.directoryURL;
    NSString *name = directory.lastPathComponent;
    NSString *parent = directory.URLByDeletingLastPathComponent.path;
    if (!directory.isFileURL || !directory.path.isAbsolutePath || !name.length ||
        [name isEqual:@"."] || [name isEqual:@".."] || !parent.length) {
        StoreFailure(error, AppleMusicArtworkStoreErrorUnsafeStorage, @"The Apple Music artwork cache location is invalid.");
        return -1;
    }
    // The shared snapshot parent may not exist on the helper's first import.
    if (mkdir(parent.fileSystemRepresentation, 0700) != 0 && errno != EEXIST) {
        StoreFailure(error, AppleMusicArtworkStoreErrorWriteFailed, @"The private Apple Music artwork folder could not be created.");
        return -1;
    }
    int parentFD = open(parent.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    struct stat parentInfo;
    if (parentFD < 0 || fstat(parentFD, &parentInfo) != 0 || !PrivateDirectory(parentInfo)) {
        if (parentFD >= 0) close(parentFD);
        StoreFailure(error, AppleMusicArtworkStoreErrorUnsafeStorage, @"The Apple Music artwork folder has an unexpected owner, permissions or symbolic link.");
        return -1;
    }
    if (mkdirat(parentFD, name.fileSystemRepresentation, 0700) != 0 && errno != EEXIST) {
        close(parentFD);
        StoreFailure(error, AppleMusicArtworkStoreErrorWriteFailed, @"The private Apple Music artwork cache could not be created.");
        return -1;
    }
    int directoryFD = openat(parentFD, name.fileSystemRepresentation, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC);
    close(parentFD);
    struct stat info;
    if (directoryFD < 0 || fstat(directoryFD, &info) != 0 || !PrivateDirectory(info)) {
        if (directoryFD >= 0) close(directoryFD);
        StoreFailure(error, AppleMusicArtworkStoreErrorUnsafeStorage, @"The Apple Music artwork cache has an unexpected owner, permissions or symbolic link.");
        return -1;
    }
    return directoryFD;
}

- (BOOL)directoryStillMatches:(int)directoryFD error:(NSError **)error
{
    struct stat opened, current;
    if (fstat(directoryFD, &opened) == 0 && lstat(self.directoryURL.path.fileSystemRepresentation, &current) == 0 &&
        PrivateDirectory(current) && opened.st_dev == current.st_dev && opened.st_ino == current.st_ino)
        return YES;
    return StoreFailure(error, AppleMusicArtworkStoreErrorUnsafeStorage, @"The Apple Music artwork cache changed during the import. Please try again.");
}

- (int)lockDirectory:(int)directoryFD cancellationCheck:(BOOL (^)(void))check error:(NSError **)error
{
    int lockFD = -1;
    // Concurrent first creation can transiently return ENOENT on macOS. Retry
    // only while the opened private directory still has its original identity.
    for (NSUInteger attempt = 0; attempt < 20; attempt++) {
        if (IsCancelled(check, error)) return -1;
        lockFD = openat(directoryFD, ".cache.lock", O_RDWR | O_CREAT | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC, 0600);
        if (lockFD >= 0 || (errno != ENOENT && errno != EINTR)) break;
        if (![self directoryStillMatches:directoryFD error:error]) return -1;
        usleep(1000);
    }
    struct stat info;
    if (lockFD < 0 || fstat(lockFD, &info) != 0 || !PrivateFile(info) || info.st_size != 0) {
        if (lockFD >= 0) close(lockFD);
        StoreFailure(error, AppleMusicArtworkStoreErrorUnsafeStorage, @"The Apple Music artwork cache lock failed validation.");
        return -1;
    }
    for (NSUInteger attempt = 0; attempt < 200; attempt++) {
        if (IsCancelled(check, error)) { close(lockFD); return -1; }
        if (flock(lockFD, LOCK_EX | LOCK_NB) == 0) return lockFD;
        if (errno != EWOULDBLOCK && errno != EAGAIN && errno != EINTR) break;
        usleep(10000);
    }
    close(lockFD);
    StoreFailure(error, AppleMusicArtworkStoreErrorWriteFailed, @"Another Apple Music artwork update is in progress. Please try again.");
    return -1;
}

- (BOOL)cacheSize:(unsigned long long *)size directory:(int)directoryFD cancellationCheck:(BOOL (^)(void))check error:(NSError **)error
{
    int inventoryFD = dup(directoryFD);
    DIR *entries = inventoryFD >= 0 ? fdopendir(inventoryFD) : NULL;
    if (!entries) {
        if (inventoryFD >= 0) close(inventoryFD);
        return StoreFailure(error, AppleMusicArtworkStoreErrorWriteFailed, @"The Apple Music artwork cache could not be checked.");
    }
    unsigned long long total = 0;
    BOOL success = YES;
    errno = 0;
    struct dirent *entry;
    while ((entry = readdir(entries))) {
        if (!strcmp(entry->d_name, ".") || !strcmp(entry->d_name, "..")) continue;
        if (IsCancelled(check, error)) { success = NO; break; }
        struct stat info;
        if (fstatat(directoryFD, entry->d_name, &info, AT_SYMLINK_NOFOLLOW) != 0 || !PrivateFile(info)) {
            success = StoreFailure(error, AppleMusicArtworkStoreErrorUnsafeStorage, @"An Apple Music artwork cache entry has an unexpected owner, type, link or permissions.");
            break;
        }
        unsigned long long bytes = (unsigned long long)info.st_size;
        if (bytes > ULLONG_MAX - total) {
            success = StoreFailure(error, AppleMusicArtworkStoreErrorCapacityExceeded, @"The Apple Music artwork cache exceeds the supported size.");
            break;
        }
        total += bytes;
        errno = 0;
    }
    int inventoryError = errno;
    closedir(entries);
    if (success && inventoryError) success = StoreFailure(error, AppleMusicArtworkStoreErrorWriteFailed, @"The Apple Music artwork cache could not be checked completely.");
    if (success) *size = total;
    return success;
}

// Returns 1 for an identical immutable entry, 0 if absent, -1 if unsafe.
- (int)existingArtwork:(NSString *)name data:(NSData *)data directory:(int)directoryFD error:(NSError **)error
{
    int fd = openat(directoryFD, name.fileSystemRepresentation, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC);
    if (fd < 0 && errno == ENOENT) return 0;
    struct stat info;
    BOOL valid = fd >= 0 && fstat(fd, &info) == 0 && PrivateFile(info) && (unsigned long long)info.st_size == data.length;
    NSMutableData *existing = valid ? [NSMutableData dataWithLength:data.length] : nil;
    NSUInteger offset = 0;
    while (valid && offset < existing.length) {
        ssize_t count = read(fd, (char *)existing.mutableBytes + offset, existing.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) { valid = NO; break; }
        offset += (NSUInteger)count;
    }
    if (fd >= 0) close(fd);
    if (valid && [existing isEqual:data]) return 1;
    StoreFailure(error, AppleMusicArtworkStoreErrorUnsafeStorage, @"An existing Apple Music artwork file failed validation. It was preserved without modification.");
    return -1;
}

- (NSURL *)storeArtworkData:(NSData *)data error:(NSError **)error
{
    return [self storeArtworkData:data cancellationCheck:nil error:error];
}

- (NSURL *)storeArtworkData:(NSData *)data cancellationCheck:(BOOL (^)(void))check error:(NSError **)error
{
    if (IsCancelled(check, error)) return nil;
    NSData *normalized = [self normalizedArtwork:data error:error];
    if (!normalized || IsCancelled(check, error)) return nil;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(normalized.bytes, (CC_LONG)normalized.length, digest);
    NSMutableString *name = [NSMutableString new];
    for (NSUInteger index = 0; index < sizeof(digest); index++) [name appendFormat:@"%02x", digest[index]];
    [name appendString:@".jpg"];
    int directoryFD = [self openCacheDirectory:error];
    if (directoryFD < 0) return nil;
    int lockFD = [self lockDirectory:directoryFD cancellationCheck:check error:error];
    if (lockFD < 0) { close(directoryFD); return nil; }
    NSURL *result;
    NSString *temporary;
    unsigned long long currentSize = 0;
    if (![self directoryStillMatches:directoryFD error:error] ||
        ![self cacheSize:&currentSize directory:directoryFD cancellationCheck:check error:error]) goto cleanup;
    int existing = [self existingArtwork:name data:normalized directory:directoryFD error:error];
    if (existing < 0) goto cleanup;
    if (existing > 0) {
        if (!IsCancelled(check, error) && [self directoryStillMatches:directoryFD error:error])
            result = [self.directoryURL URLByAppendingPathComponent:name];
        goto cleanup;
    }
    if (normalized.length > self.maximumCacheBytes || currentSize > self.maximumCacheBytes - normalized.length) {
        StoreFailure(error, AppleMusicArtworkStoreErrorCapacityExceeded,
            @"The Apple Music artwork cache has reached its size limit. Existing artwork is preserved. Reset the cache after closing MusaicFM and the screensaver before importing more albums.");
        goto cleanup;
    }
    if (IsCancelled(check, error)) goto cleanup;
    temporary = [@".artwork-" stringByAppendingString:NSUUID.UUID.UUIDString];
    int fd = openat(directoryFD, temporary.fileSystemRepresentation, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0600);
    if (fd < 0) {
        StoreFailure(error, AppleMusicArtworkStoreErrorWriteFailed, @"A private Apple Music artwork file could not be prepared.");
        goto cleanup;
    }
    NSUInteger offset = 0;
    while (offset < normalized.length) {
        ssize_t count = write(fd, (const char *)normalized.bytes + offset, normalized.length - offset);
        if (count < 0 && errno == EINTR) continue;
        if (count <= 0) break;
        offset += (NSUInteger)count;
    }
    struct stat written;
    BOOL complete = offset == normalized.length && fsync(fd) == 0 && fstat(fd, &written) == 0 && PrivateFile(written);
    close(fd);
    if (!complete) {
        StoreFailure(error, AppleMusicArtworkStoreErrorWriteFailed, @"Apple Music artwork could not be saved completely. Existing artwork is preserved.");
        goto cleanup;
    }
    if (IsCancelled(check, error) || ![self directoryStillMatches:directoryFD error:error]) goto cleanup;
    // RENAME_EXCL publishes complete bytes atomically without replacing an entry.
    if (renameatx_np(directoryFD, temporary.fileSystemRepresentation, directoryFD, name.fileSystemRepresentation, RENAME_EXCL) == 0) {
        temporary = nil;
        result = [self.directoryURL URLByAppendingPathComponent:name];
    } else if (errno == EEXIST) {
        int concurrentEntry = [self existingArtwork:name data:normalized directory:directoryFD error:error];
        if (concurrentEntry == 1) result = [self.directoryURL URLByAppendingPathComponent:name];
        else if (concurrentEntry == 0) StoreFailure(error, AppleMusicArtworkStoreErrorWriteFailed,
            @"Apple Music artwork changed while it was being published. Please try again.");
    } else {
        StoreFailure(error, AppleMusicArtworkStoreErrorWriteFailed, @"Apple Music artwork could not be published. Existing artwork is preserved.");
    }
cleanup:
    if (temporary) unlinkat(directoryFD, temporary.fileSystemRepresentation, 0);
    flock(lockFD, LOCK_UN);
    close(lockFD);
    close(directoryFD);
    return result;
}

@end
