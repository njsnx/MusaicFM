//
//  MusaicItem.h
//  MusaicFM
//
//  Created by Dennis Oberhoff on 13/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

#import <Cocoa/Cocoa.h>

@protocol SDWebImageOperation;

typedef NS_ENUM (NSUInteger, MusaicAnimation) {
    MusaicAnimationNone = 0,
    MusaicAnimationFade = 1,
    MusaicAnimationFlip = 2,
    MusaicAnimationSlideLeft = 4,
    MusaicAnimationSlideRight = 8,
    MusaicAnimationSlideUp = 16,
    MusaicAnimationSlideDown = 32,
};

@interface MusaicItem : NSCollectionViewItem

@property (nonatomic, copy) NSURL *representedArtworkURL;
@property (nonatomic, strong) id<SDWebImageOperation> imageOperation;
@property (nonatomic, assign, readonly) NSUInteger imageRequestGeneration;

- (void)cancelImageLoad;
- (void)displayImage:(NSImage *)image withAnimation:(MusaicAnimation)animation delay:(NSTimeInterval)delay;
- (void)cancelArtworkTransition;

@end
