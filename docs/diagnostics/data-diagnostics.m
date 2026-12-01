#import <Foundation/Foundation.h>
#import <AppKit/AppKit.h>
#import "Artwork.h"
#import "Parser.h"

static NSDictionary *image(NSNumber *width) {
    return @{@"width": width,
             @"url": [NSString stringWithFormat:@"https://example.invalid/%@.jpg", width]};
}

static NSArray<NSDictionary *> *album(NSArray<NSNumber *> *widths) {
    NSMutableArray *images = [NSMutableArray array];
    for (NSNumber *width in widths) [images addObject:image(width)];
    return @[@{@"name": @"Fixture Album", @"artists": @[@{@"name": @"Fixture Artist"}],
               @"href": @"https://example.invalid/album", @"images": images}];
}

static void permutations(NSMutableArray<NSNumber *> *values, NSUInteger index,
                         void (^visit)(NSArray<NSNumber *> *)) {
    if (index == values.count) { visit(values.copy); return; }
    for (NSUInteger i = index; i < values.count; ++i) {
        [values exchangeObjectAtIndex:index withObjectAtIndex:i];
        permutations(values, index + 1, visit);
        [values exchangeObjectAtIndex:index withObjectAtIndex:i];
    }
}

int main(void) {
    @autoreleasepool {
        puts("# Artwork archive round trip");
        Artwork *original = [Artwork new];
        original.album = @"Fixture Album";
        original.artist = @"Fixture Artist";
        original.artworkUrl = [NSURL URLWithString:@"https://example.invalid/300.jpg"];
        original.url = [NSURL URLWithString:@"https://example.invalid/album"];
        NSData *data = [NSKeyedArchiver archivedDataWithRootObject:original];
        Artwork *decoded = [NSKeyedUnarchiver unarchiveObjectWithData:data];
        printf("original album: %s\ndecoded album: %s\n", original.album.UTF8String,
               decoded.album ? decoded.album.UTF8String : "<nil>");
        printf("artist preserved: %s\nartwork URL preserved: %s\n",
               [decoded.artist isEqualToString:original.artist] ? "yes" : "no",
               [decoded.artworkUrl isEqual:original.artworkUrl] ? "yes" : "no");

        puts("\n# Artwork equality and NSSet duplicate filtering");
        Artwork *duplicate = [Artwork new];
        duplicate.artworkUrl = [NSURL URLWithString:original.artworkUrl.absoluteString];
        printf("distinct objects: %s\nisEqual: %s\nhashes equal: %s\nNSSet count: %lu\n",
               original != duplicate ? "yes" : "no",
               [original isEqual:duplicate] ? "yes" : "no",
               original.hash == duplicate.hash ? "yes" : "no",
               (unsigned long)[NSSet setWithArray:@[original, duplicate]].count);
        NSArray *parsedDuplicates = [Parser parseSpotifyItems:
            @[album(@[@300]).firstObject, album(@[@300]).firstObject]];
        printf("Parser count for two identical album dictionaries: %lu\n",
               (unsigned long)parsedDuplicates.count);
        NSMutableArray *largerLibrary = [NSMutableArray arrayWithObjects:original, duplicate, nil];
        for (NSUInteger i = 0; i < 100; ++i) {
            Artwork *entry = [Artwork new];
            entry.artworkUrl = [NSURL URLWithString:[NSString stringWithFormat:
                @"https://example.invalid/unique-%lu.jpg", (unsigned long)i]];
            [largerLibrary addObject:entry];
        }
        printf("NSSet count for 100 unique entries plus equal pair (expected 101): %lu\n",
               (unsigned long)[NSSet setWithArray:largerLibrary].count);

        puts("\n# Spotify nearest-300px image selection");
        __block NSUInteger tested = 0, failures = 0;
        NSMutableDictionary<NSString *, NSNumber *> *selected = [NSMutableDictionary dictionary];
        permutations([@[@64, @297, @300, @640, @1000] mutableCopy], 0,
                     ^(NSArray<NSNumber *> *widths) {
            Artwork *parsed = [Parser parseSpotifyItems:album(widths)].firstObject;
            NSString *choice = parsed.artworkUrl.lastPathComponent ?: @"<nil>";
            selected[choice] = @([selected[choice] unsignedIntegerValue] + 1);
            tested += 1;
            if (![choice isEqualToString:@"300.jpg"]) {
                failures += 1;
                if (failures <= 5) printf("wrong choice for %s: %s\n",
                    widths.description.UTF8String, choice.UTF8String);
            }
        });
        printf("permutations tested: %lu\nwrong nearest-image choices: %lu\n",
               (unsigned long)tested, (unsigned long)failures);
        for (NSString *key in [[selected allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            printf("selected %s: %lu times\n", key.UTF8String,
                   (unsigned long)selected[key].unsignedIntegerValue);
        }
        puts("\nThese checks exercise unchanged Artwork.m and Parser.m. No network or defaults access.");
    }
    return 0;
}
