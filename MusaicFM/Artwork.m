//
//  Artwork.m
//  MusaicFM
//
//  Created by Dennis Oberhoff on 13/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

#import "Artwork.h"

@implementation Artwork

+ (BOOL)supportsSecureCoding
{
    return YES;
}

- (instancetype)initWithCoder:(NSCoder*)decoder
{
    self = [super init];
    if (self) {
        // Old Spotify archives accidentally stored an NSString in the URL field.
        id url = [decoder decodeObjectOfClasses:[NSSet setWithObjects:NSURL.class, NSString.class, nil] forKey:@"url"];
        self.url = [url isKindOfClass:NSString.class] ? [NSURL URLWithString:url] : url;
        self.artworkUrl = [decoder decodeObjectOfClass:NSURL.class forKey:@"artworkUrl"];
        if ([decoder containsValueForKey:@"album"])
            self.album = [decoder decodeObjectOfClass:NSString.class forKey:@"album"];
        if (!self.album && [decoder containsValueForKey:@"name"])
            self.album = [decoder decodeObjectOfClass:NSString.class forKey:@"name"];
        self.artist = [decoder decodeObjectOfClass:NSString.class forKey:@"artist"];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder*)encoder
{
    [encoder encodeObject:self.url forKey:@"url"];
    [encoder encodeObject:self.artworkUrl forKey:@"artworkUrl"];
    [encoder encodeObject:self.album forKey:@"album"];
    [encoder encodeObject:self.artist forKey:@"artist"];
}

- (BOOL)isEqual:(id)object
{
    if (object == self)
        return YES;
    if (![object isKindOfClass:[self class]]) {
        return NO;
    }
    Artwork* compare = object;
    return [compare.artworkUrl isEqual:self.artworkUrl];
}

- (NSUInteger)hash
{
    return self.artworkUrl.hash;
}

@end
