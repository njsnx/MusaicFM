//
//  MusaicItem.m
//  MusaicFM
//
//  Created by Dennis Oberhoff on 13/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

@import QuartzCore;
#import <SDWebImage/SDWebImage.h>
#import "MusaicItem.h"
#import "NSBundle+Bundle.h"

@interface MusaicItem ()

@property (nonatomic, assign, readwrite) NSUInteger imageRequestGeneration;
@property (nonatomic, strong) CALayer *artworkTransitionLayer;
@property (nonatomic, strong) NSTimer *artworkTransitionTimer;

@end

@implementation MusaicItem

- (instancetype)initWithNibName:(NSString*)nibNameOrNil bundle:(NSBundle*)nibBundleOrNil
{
    return [super initWithNibName:NSStringFromClass([self class]) bundle:[NSBundle bundleForClass:[MusaicItem class]]];
}

- (instancetype)init
{
    return [super init];
}

- (void)awakeFromNib
{
    [super awakeFromNib];
    self.view.wantsLayer = YES;
    self.imageView.wantsLayer = YES;
    self.view.layer.backgroundColor = [NSColor clearColor].CGColor;
    self.imageView.imageScaling = NSImageScaleProportionallyUpOrDown;
    self.imageView.image = [[NSBundle current] imageForResource:@"placeholder"];
}

- (void)prepareForReuse
{
    [super prepareForReuse];
    [self cancelImageLoad];
    self.imageView.image = [[NSBundle current] imageForResource:@"placeholder"];
}

- (void)cancelImageLoad
{
    self.imageRequestGeneration += 1;
    [self.imageOperation cancel];
    self.imageOperation = nil;
    self.representedArtworkURL = nil;
    [self cancelArtworkTransition];
}

- (void)cancelArtworkTransition
{
    [self.artworkTransitionTimer invalidate];
    self.artworkTransitionTimer = nil;
    for (CALayer *layer in self.artworkTransitionLayer.sublayers) [layer removeAllAnimations];
    [self.artworkTransitionLayer removeAllAnimations];
    [self.artworkTransitionLayer removeFromSuperlayer];
    self.artworkTransitionLayer = nil;
    [self.imageView.layer removeAllAnimations];
}

- (CALayer *)artworkLayerWithImage:(NSImage *)image name:(NSString *)name frame:(CGRect)frame
{
    NSRect proposed = NSMakeRect(0, 0, frame.size.width, frame.size.height);
    CGImageRef contents = [image CGImageForProposedRect:&proposed context:nil hints:nil];
    if (!contents) return nil;
    CALayer *layer = [CALayer layer];
    layer.name = name;
    layer.frame = frame;
    layer.contents = (__bridge id)contents;
    layer.contentsGravity = kCAGravityResizeAspect;
    layer.contentsScale = self.view.window.backingScaleFactor ?: 1;
    layer.doubleSided = NO;
    return layer;
}

- (void)displayImage:(NSImage *)image withAnimation:(MusaicAnimation)animation delay:(NSTimeInterval)delay
{
    if (!image) return;
    [self cancelArtworkTransition];
    NSImage *previous = self.imageView.image;
    self.imageView.image = image;
    if (!previous || animation == MusaicAnimationNone ||
        NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) return;

    self.imageView.wantsLayer = YES;
    CGRect bounds = self.imageView.bounds;
    CALayer *outgoing = [self artworkLayerWithImage:previous name:@"outgoingArtwork" frame:bounds];
    CALayer *incoming = [self artworkLayerWithImage:image name:@"incomingArtwork" frame:bounds];
    if (!outgoing || !incoming || CGRectIsEmpty(bounds)) return;
    CALayer *container = [CALayer layer];
    container.name = @"MusaicFMArtworkTransition";
    container.frame = bounds;
    container.autoresizingMask = kCALayerWidthSizable | kCALayerHeightSizable;
    container.masksToBounds = YES;
    // The ready incoming image remains below the pair as a seam-free backing.
    [container addSublayer:incoming];
    [container addSublayer:outgoing];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    [self.imageView.layer addSublayer:container];
    self.artworkTransitionLayer = container;
    CFTimeInterval start = [container convertTime:CACurrentMediaTime() fromLayer:nil] + MAX(0, MIN(0.25, delay));
    const CFTimeInterval duration = 0.6;
    CAMediaTimingFunction *timing = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
    if (animation == MusaicAnimationFade) {
        outgoing.opacity = 0;
        CABasicAnimation *fade = [CABasicAnimation animationWithKeyPath:@"opacity"];
        fade.fromValue = @1; fade.toValue = @0;
        fade.beginTime = start; fade.duration = duration;
        fade.fillMode = kCAFillModeBackwards; fade.timingFunction = timing;
        [outgoing addAnimation:fade forKey:@"artworkFade"];
    } else if (animation == MusaicAnimationFlip) {
        CATransform3D perspective = CATransform3DIdentity;
        perspective.m34 = -1.0 / MAX(300, bounds.size.width * 4);
        container.sublayerTransform = perspective;
        CAKeyframeAnimation *oldRotation = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.y"];
        oldRotation.values = @[@0, @(M_PI_2), @(M_PI_2)];
        oldRotation.keyTimes = @[@0, @0.5, @1];
        CAKeyframeAnimation *newRotation = [CAKeyframeAnimation animationWithKeyPath:@"transform.rotation.y"];
        newRotation.values = @[@(-M_PI_2), @(-M_PI_2), @0];
        newRotation.keyTimes = @[@0, @0.5, @1];
        outgoing.transform = CATransform3DMakeRotation(M_PI_2, 0, 1, 0);
        for (CAKeyframeAnimation *rotation in @[oldRotation, newRotation]) {
            rotation.beginTime = start; rotation.duration = duration;
            rotation.fillMode = kCAFillModeBackwards; rotation.timingFunction = timing;
        }
        [outgoing addAnimation:oldRotation forKey:@"artworkFlipOut"];
        [incoming addAnimation:newRotation forKey:@"artworkFlipIn"];
    } else {
        CGPoint displacement = CGPointZero;
        if (animation == MusaicAnimationSlideLeft) displacement.x = -bounds.size.width;
        else if (animation == MusaicAnimationSlideRight) displacement.x = bounds.size.width;
        else {
            CGFloat up = self.imageView.isFlipped ? -bounds.size.height : bounds.size.height;
            displacement.y = animation == MusaicAnimationSlideUp ? up : -up;
        }
        CGPoint center = incoming.position;
        CGPoint oldEnd = CGPointMake(center.x + displacement.x, center.y + displacement.y);
        CGPoint newStart = CGPointMake(center.x - displacement.x, center.y - displacement.y);
        outgoing.position = oldEnd;
        for (CALayer *layer in @[outgoing, incoming]) {
            CABasicAnimation *slide = [CABasicAnimation animationWithKeyPath:@"position"];
            slide.fromValue = [NSValue valueWithPoint:layer == outgoing ? center : newStart];
            slide.toValue = [NSValue valueWithPoint:layer == outgoing ? oldEnd : center];
            slide.beginTime = start; slide.duration = duration;
            slide.fillMode = kCAFillModeBackwards; slide.timingFunction = timing;
            [layer addAnimation:slide forKey:@"artworkSlide"];
        }
    }
    [CATransaction commit];
    __weak typeof(self) weakSelf = self;
    self.artworkTransitionTimer = [NSTimer timerWithTimeInterval:duration + MAX(0, MIN(0.25, delay)) + 0.02
        repeats:NO block:^(NSTimer *timer) { [weakSelf cancelArtworkTransition]; }];
    [NSRunLoop.mainRunLoop addTimer:self.artworkTransitionTimer forMode:NSRunLoopCommonModes];
}

- (void)dealloc
{
    [_imageOperation cancel];
    [_artworkTransitionTimer invalidate];
}
@end
