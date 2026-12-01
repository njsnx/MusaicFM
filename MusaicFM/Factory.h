//
//  Factory.h
//  MusaicFM
//
//  Created by Dennis Oberhoff on 03/12/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

#import <Foundation/Foundation.h>

@interface Factory : NSObject

+ (NSURLRequest *)lastFmRequest:(NSArray *)queryItems;
+ (NSURLRequest *)lastFmRequest:(NSArray *)queryItems apiKey:(NSString *)apiKey;

+ (NSURLComponents *)spotifyAlbums;
+ (NSURLComponents *)spotifyTracks;
+ (NSURLComponents *)spotifyArtists;
+ (NSURLComponents *)spotifyNewReleases;
+ (NSURLComponents *)spotifyToken;
+ (NSURLComponents *)spotifyAuthentification;
+ (NSURLComponents *)spotifyAuthenticationWithChallenge:(NSString *)challenge state:(NSString *)state;

@end
