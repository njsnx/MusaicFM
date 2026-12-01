//
//  Parser.m
//  MusaicFM
//
//  Created by Dennis Oberhoff on 13/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

#import "Parser.h"
#import "Artwork.h"
#import <math.h>

static NSString *StringValue(id value)
{
    return [value isKindOfClass:NSString.class] ? value : nil;
}

static NSURL *WebURL(id value)
{
    NSString *text = StringValue(value);
    if (!text.length) return nil;
    NSURL *url = [NSURL URLWithString:text];
    NSString *scheme = url.scheme.lowercaseString;
    return url.host.length && ([scheme isEqual:@"https"] || [scheme isEqual:@"http"]) ? url : nil;
}

@implementation Parser

+ (NSArray *)parseSpotifyItems:(NSArray *)responseDicts
{
    if (![responseDicts isKindOfClass:NSArray.class]) return @[];
    NSMutableOrderedSet *items = [NSMutableOrderedSet new];
    for (id album in responseDicts) {
        if (![album isKindOfClass:NSDictionary.class]) continue;
        id imageValues = album[@"images"];
        if (![imageValues isKindOfClass:NSArray.class]) continue;
        NSMutableArray *images = [NSMutableArray new];
        for (id image in imageValues) {
            if (![image isKindOfClass:NSDictionary.class] || !WebURL(image[@"url"]) ||
                ![image[@"width"] isKindOfClass:NSNumber.class]) continue;
            double width = [image[@"width"] doubleValue];
            if (isfinite(width) && width > 0) [images addObject:image];
        }
        [images sortUsingComparator:^NSComparisonResult(NSDictionary *first, NSDictionary *second) {
            double a = fabs([first[@"width"] doubleValue] - 300);
            double b = fabs([second[@"width"] doubleValue] - 300);
            if (a < b) return NSOrderedAscending;
            if (a > b) return NSOrderedDescending;
            return NSOrderedSame;
        }];
        NSURL *artworkURL = WebURL(images.firstObject[@"url"]);
        if (!artworkURL) continue;
        Artwork *artwork = [Artwork new];
        artwork.artworkUrl = artworkURL;
        artwork.album = StringValue(album[@"name"]);
        id artists = album[@"artists"];
        id artist = [artists isKindOfClass:NSArray.class] ? [artists firstObject] : nil;
        artwork.artist = [artist isKindOfClass:NSDictionary.class] ? StringValue(artist[@"name"]) : nil;
        artwork.url = WebURL(album[@"href"]);
        [items addObject:artwork];
    }
    return items.array;
}

+ (NSArray *)parseItems:(NSArray *)itemDicts
{
    if (![itemDicts isKindOfClass:NSArray.class]) return @[];
    NSMutableOrderedSet *items = [NSMutableOrderedSet new];
    for (id item in itemDicts) {
        if (![item isKindOfClass:NSDictionary.class]) continue;
        id imageValues = item[@"image"];
        if (![imageValues isKindOfClass:NSArray.class]) continue;
        NSURL *artworkURL;
        // Last.fm returns images in increasing size order; skip empty/malformed entries.
        for (id image in imageValues) {
            if (![image isKindOfClass:NSDictionary.class]) continue;
            NSURL *candidate = WebURL(image[@"#text"]);
            if (candidate) artworkURL = candidate;
        }
        if (!artworkURL) continue;
        Artwork *artwork = [Artwork new];
        artwork.artworkUrl = artworkURL;
        artwork.album = StringValue(item[@"name"]);
        artwork.url = WebURL(item[@"url"]);
        id artist = item[@"artist"];
        artwork.artist = [artist isKindOfClass:NSDictionary.class] ? StringValue(artist[@"name"]) : StringValue(artist);
        [items addObject:artwork];
    }
    return items.array;
}

@end
