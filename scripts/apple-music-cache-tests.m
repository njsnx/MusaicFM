#import <Foundation/Foundation.h>
#import <ImageIO/ImageIO.h>
#import <CoreGraphics/CoreGraphics.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <CommonCrypto/CommonDigest.h>
#import <sys/stat.h>
#import <fcntl.h>
#import <unistd.h>
#import <errno.h>
#import <limits.h>
#import "AppleMusicArtworkStore.h"

// The production Preferences implementation is deliberately not linked. This
// binary has no Music, Apple Events, UI, defaults, Keychain or network access.
static NSURL *fixtureSettingsURL;
@interface Preferences : NSObject
+ (NSURL *)sharedSnapshotURL;
@end
@implementation Preferences
+ (NSURL *)sharedSnapshotURL { return fixtureSettingsURL; }
@end

static NSUInteger assertions;
static NSUInteger failures;
static NSMutableArray<NSURL *> *scratchDirectories;
static BOOL fixtureFailStagedWrites;
static NSUInteger fixtureStagedWriteCalls;

// Only AppleMusicArtworkStore.m is compiled with write redirected here. All
// ordinary cases forward unchanged; this fixture injects a partial staging-file
// write followed by ENOSPC without altering the application's production code.
ssize_t MusaicFMFixtureWrite(int descriptor, const void *bytes, size_t count) {
    if (fixtureFailStagedWrites) {
        char path[PATH_MAX];
        if (fcntl(descriptor, F_GETPATH, path) == 0) {
            const char *name = strrchr(path, '/');
            name = name ? name + 1 : path;
            if (strncmp(name, ".artwork-", 9) == 0) {
                fixtureStagedWriteCalls++;
                if (fixtureStagedWriteCalls == 1 && count > 1) return write(descriptor, bytes, count / 2);
                errno = ENOSPC;
                return -1;
            }
        }
    }
    return write(descriptor, bytes, count);
}
static void Check(BOOL condition, NSString *message) {
    assertions++;
    if (!condition) { failures++; fprintf(stderr, "FAIL: %s\n", message.UTF8String); }
}
static NSURL *Scratch(void) {
    NSString *pattern = [NSTemporaryDirectory() stringByAppendingPathComponent:@"musaicfm-artwork-fixture.XXXXXX"];
    char *buffer = strdup(pattern.fileSystemRepresentation);
    char *result = mkdtemp(buffer);
    if (!result) { perror("mkdtemp"); free(buffer); exit(2); }
    NSURL *url = [NSURL fileURLWithFileSystemRepresentation:result isDirectory:YES relativeToURL:nil];
    free(buffer);
    [scratchDirectories addObject:url];
    return url;
}
static NSURL *Directory(NSURL *parent, NSString *name, mode_t mode) {
    NSURL *url = [parent URLByAppendingPathComponent:name isDirectory:YES];
    Check(mkdir(url.fileSystemRepresentation, mode) == 0, @"fixture creates its isolated directory");
    Check(chmod(url.fileSystemRepresentation, mode) == 0, @"fixture assigns its requested directory permissions");
    return url;
}
static BOOL WriteFile(NSURL *url, NSData *data, mode_t mode) {
    int descriptor = open(url.fileSystemRepresentation, O_WRONLY | O_CREAT | O_TRUNC | O_NOFOLLOW, mode);
    if (descriptor < 0) return NO;
    const uint8_t *bytes = data.bytes;
    NSUInteger remaining = data.length;
    while (remaining) {
        ssize_t written = write(descriptor, bytes, remaining);
        if (written <= 0) { close(descriptor); return NO; }
        bytes += written;
        remaining -= (NSUInteger)written;
    }
    BOOL ok = fchmod(descriptor, mode) == 0;
    close(descriptor);
    return ok;
}
static struct stat FileStat(NSURL *url) {
    struct stat result = {0};
    Check(lstat(url.fileSystemRepresentation, &result) == 0, @"fixture can inspect the stored file");
    return result;
}
static NSArray<NSString *> *ImageNames(NSURL *directory) {
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory.path error:nil] ?: @[];
    return [names filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *name, NSDictionary *bindings) {
        return [name.pathExtension.lowercaseString isEqual:@"jpg"] || [name.pathExtension.lowercaseString isEqual:@"jpeg"];
    }]];
}
static NSArray<NSString *> *StageNames(NSURL *directory) {
    NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory.path error:nil] ?: @[];
    return [names filteredArrayUsingPredicate:[NSPredicate predicateWithBlock:^BOOL(NSString *name, NSDictionary *bindings) { return [name hasPrefix:@".artwork-"]; }]];
}
static void CheckFailure(NSURL *url, NSError *error, NSInteger code, NSString *context) {
    Check(url == nil && [error.domain isEqual:AppleMusicArtworkStoreErrorDomain] && error.code == code,
          [context stringByAppendingString:@" returns its documented failure"]);
    Check(error.localizedDescription.length > 0, [context stringByAppendingString:@" provides an actionable error"]);
}
static void ExpectStoreFailure(AppleMusicArtworkStore *store, NSData *data, NSInteger code, NSString *context) {
    NSError *error;
    NSURL *url = [store storeArtworkData:data error:&error];
    CheckFailure(url, error, code, context);
}
static NSString *SHA256(NSData *data) {
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(data.bytes, (CC_LONG)data.length, digest);
    NSMutableString *text = [NSMutableString stringWithCapacity:CC_SHA256_DIGEST_LENGTH * 2];
    for (NSUInteger index = 0; index < sizeof digest; index++) [text appendFormat:@"%02x", digest[index]];
    return text;
}

static NSData *SyntheticPNG(size_t width, size_t height, BOOL gray, BOOL transparent, BOOL metadata, CGFloat color) {
    size_t bytesPerRow = width * (gray ? 1 : 4);
    void *bytes = calloc(height, bytesPerRow);
    if (!bytes) return nil;
    CGColorSpaceRef space = gray ? CGColorSpaceCreateDeviceGray() : CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGBitmapInfo bitmap = gray ? (CGBitmapInfo)kCGImageAlphaNone : (CGBitmapInfo)(kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
    CGContextRef context = CGBitmapContextCreate(bytes, width, height, 8, bytesPerRow, space, bitmap);
    CGColorSpaceRelease(space);
    if (!context) { free(bytes); return nil; }
    if (gray) CGContextSetGrayFillColor(context, color, 1);
    else CGContextSetRGBFillColor(context, color, 0.2, 0.7, 1);
    CGRect rectangle = transparent ? CGRectMake(width / 4, height / 4, width / 2, height / 2) : CGRectMake(0, 0, width, height);
    CGContextFillRect(context, rectangle);
    CGImageRef image = CGBitmapContextCreateImage(context);
    NSMutableData *data = [NSMutableData data];
    CGImageDestinationRef destination = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)data, (__bridge CFStringRef)UTTypePNG.identifier, 1, nil);
    NSDictionary *properties = metadata ? @{
        (__bridge NSString *)kCGImagePropertyExifDictionary: @{(__bridge NSString *)kCGImagePropertyExifUserComment: @"Private fixture metadata"},
        (__bridge NSString *)kCGImagePropertyTIFFDictionary: @{(__bridge NSString *)kCGImagePropertyTIFFMake: @"Fixture camera"},
        (__bridge NSString *)kCGImagePropertyGPSDictionary: @{(__bridge NSString *)kCGImagePropertyGPSLatitude: @1.25,
                                                          (__bridge NSString *)kCGImagePropertyGPSLatitudeRef: @"N",
                                                          (__bridge NSString *)kCGImagePropertyGPSLongitude: @2.5,
                                                          (__bridge NSString *)kCGImagePropertyGPSLongitudeRef: @"E"}
    } : @{};
    if (destination && image) CGImageDestinationAddImage(destination, image, (__bridge CFDictionaryRef)properties);
    BOOL finished = destination && CGImageDestinationFinalize(destination);
    if (destination) CFRelease(destination);
    if (image) CGImageRelease(image);
    CGContextRelease(context);
    free(bytes);
    return finished ? data : nil;
}
static void CheckNormalizedJPEG(NSURL *url) {
    NSData *data = [NSData dataWithContentsOfURL:url];
    Check(data.length > 2 && ((const uint8_t *)data.bytes)[0] == 0xff && ((const uint8_t *)data.bytes)[1] == 0xd8, @"cached artwork is a JPEG");
    Check([url.lastPathComponent isEqual:[[SHA256(data) stringByAppendingString:@".jpg"] lowercaseString]], @"cache filename is the SHA-256 of normalized bytes");
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, nil);
    Check(source != nil, @"normalized artwork decodes independently");
    if (!source) return;
    NSDictionary *properties = CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(source, 0, nil));
    Check([properties[(__bridge NSString *)kCGImagePropertyPixelWidth] unsignedIntegerValue] <= 600 &&
          [properties[(__bridge NSString *)kCGImagePropertyPixelHeight] unsignedIntegerValue] <= 600, @"normalized artwork never exceeds 600 pixels per side");
    Check(properties[(__bridge NSString *)kCGImagePropertyExifDictionary] == nil &&
          properties[(__bridge NSString *)kCGImagePropertyGPSDictionary] == nil &&
          properties[(__bridge NSString *)kCGImagePropertyTIFFDictionary] == nil, @"normalization removes private camera and location metadata");
    CGImageRef image = CGImageSourceCreateImageAtIndex(source, 0, nil);
    Check(image != nil, @"normalized JPEG image pixels decode");
    if (image) {
        CGColorSpaceRef space = CGImageGetColorSpace(image);
        NSString *name = space ? CFBridgingRelease(CGColorSpaceCopyName(space)) : nil;
        Check(space && CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB && name.length > 0 && [name rangeOfString:@"sRGB" options:NSCaseInsensitiveSearch].location != NSNotFound, @"normalized artwork uses sRGB");
        uint8_t pixel[4] = {255, 255, 255, 255};
        CGColorSpaceRef pixelSpace = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef pixelContext = CGBitmapContextCreate(pixel, 1, 1, 8, 4, pixelSpace, kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder32Big);
        CGColorSpaceRelease(pixelSpace);
        CGContextDrawImage(pixelContext, CGRectMake(0, 0, CGImageGetWidth(image), CGImageGetHeight(image)), image);
        Check(pixel[0] < 16 && pixel[1] < 16 && pixel[2] < 16, @"transparent source corners flatten onto black");
        CGContextRelease(pixelContext);
        CGImageRelease(image);
    }
    CFRelease(source);
}

static void TestNormalizationAndReuse(NSData *image) {
    CGImageSourceRef inputSource = CGImageSourceCreateWithData((__bridge CFDataRef)image, NULL);
    NSDictionary *inputProperties = inputSource ? CFBridgingRelease(CGImageSourceCopyPropertiesAtIndex(inputSource, 0, NULL)) : nil;
    if (inputSource) CFRelease(inputSource);
    Check([inputProperties[(__bridge NSString *)kCGImagePropertyExifDictionary][(__bridge NSString *)kCGImagePropertyExifUserComment] isEqual:@"Private fixture metadata"] &&
          inputProperties[(__bridge NSString *)kCGImagePropertyGPSDictionary] != nil &&
          inputProperties[(__bridge NSString *)kCGImagePropertyTIFFDictionary] != nil, @"synthetic input contains private metadata before normalization");
    NSURL *root = Scratch();
    fixtureSettingsURL = [root URLByAppendingPathComponent:@"settings.plist"];
    AppleMusicArtworkStore *store = [AppleMusicArtworkStore new];
    Check(store.maximumCacheBytes == 512ULL * 1024 * 1024, @"the default cache cap is 512 MiB");
    NSError *error;
    NSURL *url = [store storeArtworkData:image error:&error];
    Check(url != nil && error == nil, @"default store accepts synthetic artwork");
    Check([url.URLByDeletingLastPathComponent.path isEqual:[root.path stringByAppendingPathComponent:@"artwork"]], @"default store uses the settings sibling artwork directory");
    if (!url) return;
    struct stat directory = FileStat(url.URLByDeletingLastPathComponent);
    struct stat first = FileStat(url);
    Check((directory.st_mode & 0777) == 0700 && directory.st_uid == geteuid(), @"cache directory is private and owned by the user");
    Check((first.st_mode & 0777) == 0600 && first.st_uid == geteuid() && first.st_nlink == 1, @"cached JPEG is private, owned and not hard linked");
    CheckNormalizedJPEG(url);
    NSURL *duplicate = [store storeArtworkData:image error:&error];
    struct stat second = FileStat(url);
    Check([duplicate isEqual:url] && second.st_ino == first.st_ino, @"duplicate artwork reuses the existing inode");
    Check(ImageNames(url.URLByDeletingLastPathComponent).count == 1, @"duplicate artwork never publishes another file");
}

static void TestIndependentReferences(NSData *image, NSData *otherImage) {
    NSURL *directory = [Scratch() URLByAppendingPathComponent:@"artwork"];
    AppleMusicArtworkStore *store = [[AppleMusicArtworkStore alloc] initWithDirectory:directory];
    NSError *error;
    NSURL *first = [store storeArtworkData:image error:&error];
    Check(first != nil, @"multiple-write fixture stores the first image");
    if (!first) return;
    NSData *firstBytes = [NSData dataWithContentsOfURL:first];
    struct stat firstInfo = FileStat(first);
    NSURL *second = [store storeArtworkData:otherImage error:&error];
    Check(second != nil && ![second isEqual:first], @"different artwork receives a different immutable URL");
    Check([[NSData dataWithContentsOfURL:first] isEqual:firstBytes] && FileStat(first).st_ino == firstInfo.st_ino, @"a successful later write preserves the earlier reference and inode");
    Check(ImageNames(directory).count == 2, @"both independent artwork references remain available");
    NSURL *reused = [store storeArtworkData:image error:&error];
    Check([reused isEqual:first] && FileStat(first).st_ino == firstInfo.st_ino && ImageNames(directory).count == 2, @"reusing older artwork after later writes preserves both references");
}

static void TestConcurrentDuplicatePublication(NSData *image) {
    NSURL *directory = [Scratch() URLByAppendingPathComponent:@"artwork"];
    NSMutableArray<NSURL *> *results = [NSMutableArray new];
    NSMutableArray<NSError *> *errors = [NSMutableArray new];
    dispatch_group_t group = dispatch_group_create();
    for (NSUInteger index = 0; index < 4; index++) {
        dispatch_group_async(group, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            @autoreleasepool {
                AppleMusicArtworkStore *store = [[AppleMusicArtworkStore alloc] initWithDirectory:directory];
                NSError *error;
                NSURL *url = [store storeArtworkData:image error:&error];
                @synchronized(results) {
                    if (url) [results addObject:url];
                    if (error) [errors addObject:error];
                }
            }
        });
    }
    long result = dispatch_group_wait(group, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
    Check(result == 0 && results.count == 4 && errors.count == 0, @"simultaneous imports safely complete against one cache");
    Check([NSSet setWithArray:results].count == 1 && ImageNames(directory).count == 1, @"simultaneous duplicate imports publish one immutable JPEG");
    if (results.firstObject) Check(FileStat(results.firstObject).st_nlink == 1, @"simultaneous publication never creates hard links");
}

static void TestInvalidInputs(void) {
    NSURL *root = Scratch();
    NSURL *directory = [root URLByAppendingPathComponent:@"artwork"];
    AppleMusicArtworkStore *store = [[AppleMusicArtworkStore alloc] initWithDirectory:directory];
    NSError *error;
    NSURL *url = [store storeArtworkData:[@"not an image" dataUsingEncoding:NSUTF8StringEncoding] error:&error];
    CheckFailure(url, error, AppleMusicArtworkStoreErrorInvalidImage, @"malformed image");
    error = nil;
    url = [store storeArtworkData:[NSMutableData dataWithLength:16 * 1024 * 1024 + 1] error:&error];
    CheckFailure(url, error, AppleMusicArtworkStoreErrorInvalidImage, @"oversized encoded image");
    NSData *huge = SyntheticPNG(9000, 5000, YES, NO, NO, 0.2);
    Check(huge.length > 0 && huge.length < 16 * 1024 * 1024, @"synthetic 45-megapixel fixture fits below the encoded-byte limit");
    error = nil;
    url = [store storeArtworkData:huge error:&error];
    CheckFailure(url, error, AppleMusicArtworkStoreErrorInvalidImage, @"image above the pixel-count limit");
    Check(ImageNames(directory).count == 0, @"invalid input never publishes artwork");
}

static void TestUnsafeDirectories(NSData *image) {
    NSURL *root = Scratch();
    NSURL *permissive = Directory(root, @"permissive", 0755);
    NSError *error;
    AppleMusicArtworkStore *store = [[AppleMusicArtworkStore alloc] initWithDirectory:permissive];
    ExpectStoreFailure(store, image, AppleMusicArtworkStoreErrorUnsafeStorage, @"permissive cache directory");
    Check((FileStat(permissive).st_mode & 0777) == 0755, @"unsafe existing directory permissions are not silently repaired");
    NSURL *real = Directory(root, @"real", 0700);
    NSURL *link = [root URLByAppendingPathComponent:@"symlink"];
    Check(symlink(real.fileSystemRepresentation, link.fileSystemRepresentation) == 0, @"fixture creates a directory symlink");
    store = [[AppleMusicArtworkStore alloc] initWithDirectory:link];
    error = nil;
    ExpectStoreFailure(store, image, AppleMusicArtworkStoreErrorUnsafeStorage, @"symlink cache directory");
    Check(ImageNames(real).count == 0, @"directory symlink target receives no artwork");
    NSURL *publicParent = Directory(root, @"public-parent", 0755);
    NSURL *missingChild = [publicParent URLByAppendingPathComponent:@"artwork"];
    store = [[AppleMusicArtworkStore alloc] initWithDirectory:missingChild];
    ExpectStoreFailure(store, image, AppleMusicArtworkStoreErrorUnsafeStorage, @"permissive cache parent");
    Check(![NSFileManager.defaultManager fileExistsAtPath:missingChild.path], @"an unsafe parent never receives a new cache directory");
    NSURL *parentLink = [root URLByAppendingPathComponent:@"parent-link"];
    Check(symlink(real.fileSystemRepresentation, parentLink.fileSystemRepresentation) == 0, @"fixture creates a symlink in the cache parent position");
    store = [[AppleMusicArtworkStore alloc] initWithDirectory:[parentLink URLByAppendingPathComponent:@"artwork"]];
    ExpectStoreFailure(store, image, AppleMusicArtworkStoreErrorUnsafeStorage, @"symlink cache parent");
    Check(![NSFileManager.defaultManager fileExistsAtPath:[real.path stringByAppendingPathComponent:@"artwork"]], @"a symlink parent target never receives a cache");
}

static void TestUnsafeInventory(NSData *image, NSUInteger kind) {
    NSURL *root = Scratch();
    NSURL *directory = Directory(root, @"artwork", 0700);
    NSURL *external = [root URLByAppendingPathComponent:@"outside"];
    NSData *sentinel = [@"preserve external bytes" dataUsingEncoding:NSUTF8StringEncoding];
    Check(WriteFile(external, sentinel, 0600), @"fixture creates an owned private external file");
    NSURL *entry = [directory URLByAppendingPathComponent:@"unsafe-entry"];
    if (kind == 0) Check(symlink(external.fileSystemRepresentation, entry.fileSystemRepresentation) == 0, @"fixture creates an artwork symlink");
    else if (kind == 1) Check(link(external.fileSystemRepresentation, entry.fileSystemRepresentation) == 0, @"fixture creates a hard link");
    else if (kind == 2) Check(WriteFile(entry, sentinel, 0644), @"fixture creates a permissive regular file");
    else Directory(directory, @"unsafe-entry", 0700);
    NSError *error;
    AppleMusicArtworkStore *store = [[AppleMusicArtworkStore alloc] initWithDirectory:directory];
    ExpectStoreFailure(store, image, AppleMusicArtworkStoreErrorUnsafeStorage, @"unsafe cache inventory entry");
    Check([[NSData dataWithContentsOfURL:external] isEqual:sentinel] && ImageNames(directory).count == 0, @"unsafe inventory cannot modify external files or publish artwork");
}

static void TestForgedContent(NSData *image) {
    NSURL *root = Scratch();
    NSURL *directory = [root URLByAppendingPathComponent:@"artwork"];
    AppleMusicArtworkStore *store = [[AppleMusicArtworkStore alloc] initWithDirectory:directory];
    NSError *error;
    NSURL *url = [store storeArtworkData:image error:&error];
    Check(url != nil, @"fixture first stores valid content");
    if (!url) return;
    NSData *forged = [@"forged bytes at a valid hash filename" dataUsingEncoding:NSUTF8StringEncoding];
    Check(WriteFile(url, forged, 0600), @"fixture replaces a hash-named file with incorrect content");
    error = nil;
    ExpectStoreFailure(store, image, AppleMusicArtworkStoreErrorUnsafeStorage, @"forged same-hash cache content");
    Check([[NSData dataWithContentsOfURL:url] isEqual:forged], @"forged cache content is rejected without replacement");
}

static void TestCapacity(NSData *image, NSData *otherImage) {
    NSURL *root = Scratch();
    NSURL *directory = [root URLByAppendingPathComponent:@"artwork"];
    AppleMusicArtworkStore *store = [[AppleMusicArtworkStore alloc] initWithDirectory:directory];
    NSError *error;
    NSURL *url = [store storeArtworkData:image error:&error];
    Check(url != nil, @"capacity fixture first publishes referenced artwork");
    if (!url) return;
    NSData *original = [NSData dataWithContentsOfURL:url];
    struct stat before = FileStat(url);
    AppleMusicArtworkStore *limited = [[AppleMusicArtworkStore alloc] initWithDirectory:directory maximumCacheBytes:original.length];
    NSURL *duplicate = [limited storeArtworkData:image error:&error];
    Check([duplicate isEqual:url] && FileStat(url).st_ino == before.st_ino, @"existing artwork can be reused when the cache is exactly full");
    error = nil;
    ExpectStoreFailure(limited, otherImage, AppleMusicArtworkStoreErrorCapacityExceeded, @"cache capacity exhaustion");
    Check([[NSData dataWithContentsOfURL:url] isEqual:original] && FileStat(url).st_ino == before.st_ino, @"capacity exhaustion preserves every existing artwork reference");
    NSURL *unknownRoot = Scratch();
    NSURL *unknownDirectory = Directory(unknownRoot, @"artwork", 0700);
    NSURL *unknown = [unknownDirectory URLByAppendingPathComponent:@"unrecognized-file"];
    NSData *unknownData = [NSMutableData dataWithLength:1024];
    Check(WriteFile(unknown, unknownData, 0600), @"fixture adds an unrecognized safe file");
    limited = [[AppleMusicArtworkStore alloc] initWithDirectory:unknownDirectory maximumCacheBytes:unknownData.length];
    error = nil;
    ExpectStoreFailure(limited, image, AppleMusicArtworkStoreErrorCapacityExceeded, @"unrecognized files count toward total capacity");
    Check([[NSData dataWithContentsOfURL:unknown] isEqual:unknownData] && ImageNames(unknownDirectory).count == 0, @"capacity accounting neither removes nor ignores unrelated cache entries");
}

static void TestCancellation(NSData *image, NSData *otherImage) {
    NSURL *root = Scratch();
    NSURL *directory = [root URLByAppendingPathComponent:@"artwork"];
    AppleMusicArtworkStore *store = [[AppleMusicArtworkStore alloc] initWithDirectory:directory];
    NSError *error;
    NSURL *url = [store storeArtworkData:image error:&error];
    Check(url != nil, @"cancellation fixture publishes an existing reference");
    if (!url) return;
    NSData *original = [NSData dataWithContentsOfURL:url];
    error = nil;
    NSURL *early = [store storeArtworkData:otherImage cancellationCheck:^BOOL { return YES; } error:&error];
    CheckFailure(early, error, AppleMusicArtworkStoreErrorCancelled, @"early cancellation");
    __block BOOL sawStageFile = NO;
    error = nil;
    NSURL *cancelled = [store storeArtworkData:otherImage cancellationCheck:^BOOL {
        NSArray *names = [NSFileManager.defaultManager contentsOfDirectoryAtPath:directory.path error:nil];
        for (NSString *name in names) if ([name hasPrefix:@".artwork-"]) sawStageFile = YES;
        return sawStageFile;
    } error:&error];
    CheckFailure(cancelled, error, AppleMusicArtworkStoreErrorCancelled, @"cancellation before publication");
    Check(sawStageFile && ImageNames(directory).count == 1 && [[NSData dataWithContentsOfURL:url] isEqual:original], @"cancellation after staging leaves existing references intact and publishes no new artwork");
    Check(StageNames(directory).count == 0, @"cancellation removes its unpublished stage file");
}

static void TestPartialWriteFailure(NSData *image, NSData *otherImage) {
    NSURL *directory = [Scratch() URLByAppendingPathComponent:@"artwork"];
    AppleMusicArtworkStore *store = [[AppleMusicArtworkStore alloc] initWithDirectory:directory];
    NSError *error;
    NSURL *first = [store storeArtworkData:image error:&error];
    Check(first != nil, @"write-failure fixture publishes an existing reference");
    if (!first) return;
    NSData *original = [NSData dataWithContentsOfURL:first];
    struct stat originalInfo = FileStat(first);
    fixtureStagedWriteCalls = 0;
    fixtureFailStagedWrites = YES;
    NSURL *failed;
    @try {
        failed = [store storeArtworkData:otherImage error:&error];
    } @finally {
        fixtureFailStagedWrites = NO;
    }
    CheckFailure(failed, error, AppleMusicArtworkStoreErrorWriteFailed, @"partial artwork write followed by ENOSPC");
    Check(fixtureStagedWriteCalls >= 2, @"the failure occurs after some staging bytes were written");
    Check(ImageNames(directory).count == 1 && StageNames(directory).count == 0, @"partial-write failure removes the stage file without publishing incomplete artwork");
    Check([[NSData dataWithContentsOfURL:first] isEqual:original] && FileStat(first).st_ino == originalInfo.st_ino, @"partial-write failure preserves every existing reference and inode");
    error = nil;
    NSURL *retry = [store storeArtworkData:otherImage error:&error];
    Check(retry != nil && error == nil && ![retry isEqual:first] && ImageNames(directory).count == 2, @"a normal retry succeeds after a failed write");
    Check([[NSData dataWithContentsOfURL:first] isEqual:original] && FileStat(first).st_ino == originalInfo.st_ino, @"a successful retry retains the original reference");
}

int main(void) {
    @autoreleasepool {
        scratchDirectories = [NSMutableArray new];
        NSData *image = SyntheticPNG(1800, 900, NO, YES, YES, 0.8);
        NSData *otherImage = SyntheticPNG(1800, 900, NO, YES, NO, 0.1);
        Check(image.length > 0 && otherImage.length > 0, @"synthetic source images encode without external inputs");
        TestNormalizationAndReuse(image);
        TestIndependentReferences(image, otherImage);
        TestConcurrentDuplicatePublication(image);
        TestInvalidInputs();
        TestUnsafeDirectories(image);
        for (NSUInteger kind = 0; kind < 4; kind++) TestUnsafeInventory(image, kind);
        TestForgedContent(image);
        TestCapacity(image, otherImage);
        TestCancellation(image, otherImage);
        TestPartialWriteFailure(image, otherImage);
        for (NSURL *directory in scratchDirectories) [NSFileManager.defaultManager removeItemAtURL:directory error:nil];
        printf("Apple Music artwork cache fixtures: %lu assertions, %lu failures\n", (unsigned long)assertions, (unsigned long)failures);
    }
    return failures ? 1 : 0;
}
