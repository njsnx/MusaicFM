//
//  MusaicFMView.m
//  MusaicFM
//
//  Created by Dennis Oberhoff on 13/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

@import QuartzCore;
#import <SDWebImage/SDWebImage.h>
#import <math.h>
#import <os/log.h>
#import "MusaicFMView.h"
#import "MusaicItem.h"
#import "Manager.h"
#import "NSMutableArray+Shuffle.h"
#import "Artwork.h"
#import "PreferencesViewController.h"
#import "Preferences.h"
#import "NSBundle+Bundle.h"

NSString *const MusaicFMArtworkRefreshProgressNotification = @"com.obrhoff.MusaicFM.artworkRefreshProgress";

@interface MusaicFMView () <NSCollectionViewDataSource>
@property (nonatomic, copy) NSArray<Artwork *> *currentItems;
@property (nonatomic, copy) NSArray<Artwork *> *totalItems;
@property (nonatomic, strong) NSTimer *timer;
@property (nonatomic, assign) NSInteger lastCellIndex;
@property (nonatomic, assign) NSInteger cellCount;
@property (nonatomic, assign) BOOL initialized;
@property (nonatomic, assign) BOOL renderingActive;
@property (nonatomic, assign) BOOL resumeAfterWake;
@property (nonatomic, assign) NSUInteger imageGeneration;
@property (nonatomic, assign) NSUInteger fetchGeneration;
@property (nonatomic, copy) void (^refreshCompletion)(NSArray *artworks, NSError *error);
@property (nonatomic) BOOL appleMusicRefreshActive;
@property (nonatomic) NSUInteger appleMusicCompleted;
@property (nonatomic) NSUInteger appleMusicTotal;
@property (nonatomic, assign) NSRect appliedBounds;
@property (nonatomic, assign) NSInteger appliedRows;
@property (nonatomic, strong) NSHashTable<MusaicItem *> *configuredItems;
@property (nonatomic, strong) Manager *manager;
@property (nonatomic, strong) NSCollectionView *collectionView;
@property (nonatomic, strong) NSCollectionViewFlowLayout *collectionViewLayout;
@property (nonatomic, strong) NSTextField *emptyLabel;
@property (nonatomic, strong) PreferencesViewController *prefencesViewController;
@end

@implementation MusaicFMView

- (instancetype)initWithFrame:(NSRect)frame isPreview:(BOOL)isPreview
{
    self = [super initWithFrame:frame isPreview:isPreview];
    if (self) [self commonInit];
    return self;
}

- (void)awakeFromNib
{
    [super awakeFromNib];
    [self commonInit];
}

- (void)commonInit
{
    if (self.initialized) return;
    self.initialized = YES;
    self.wantsLayer = YES;
    // ScreenSaver owns its standard lifecycle; the mosaic has a separate weak timer.
    self.animationTimeInterval = 60;
    self.lastCellIndex = NSNotFound;
    self.appliedRows = -1;
    self.currentItems = @[];
    self.totalItems = @[];
    self.configuredItems = [NSHashTable weakObjectsHashTable];
    self.manager = [Manager new];
    [self configureCollectionView];
    [self prepareLayout];
    NSNotificationCenter *workspace = NSWorkspace.sharedWorkspace.notificationCenter;
    [workspace addObserver:self selector:@selector(onSleepNote:)
                      name:NSWorkspaceWillSleepNotification object:nil];
    [workspace addObserver:self selector:@selector(onWakeNote:)
                      name:NSWorkspaceDidWakeNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(preferencesDidChange:)
                                              name:MusaicFMPreferencesDidChangeNotification object:nil];
    if (Preferences.isScreenSaverHost) {
        [NSDistributedNotificationCenter.defaultCenter addObserver:self selector:@selector(preferencesDidChange:)
            name:MusaicFMPreferencesDidChangeNotification object:nil
            suspensionBehavior:NSNotificationSuspensionBehaviorDeliverImmediately];
    }
}

- (void)dealloc
{
    [_timer invalidate];
    [_manager cancelAllRequests];
    for (MusaicItem *item in _configuredItems) [item cancelImageLoad];
    [NSWorkspace.sharedWorkspace.notificationCenter removeObserver:self];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    [NSDistributedNotificationCenter.defaultCenter removeObserver:self];
}

- (void)logLifecycle:(NSString *)event
{
    static os_log_t logger;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ logger = os_log_create("com.obrhoff.MusaicFM", "Renderer"); });
    Preferences *preferences = [Preferences preferences];
    os_log_info(logger, "%{public}s host=%{public}d sharedSnapshot=%{public}d artworks=%{public}lu bounds=%{public}.1fx%{public}.1f",
                event.UTF8String, Preferences.isScreenSaverHost, preferences.usesSharedSnapshot,
                (unsigned long)self.totalItems.count, NSWidth(self.bounds), NSHeight(self.bounds));
}

- (void)configureCollectionView
{
    self.collectionViewLayout = [NSCollectionViewFlowLayout new];
    self.collectionViewLayout.minimumInteritemSpacing = 0;
    self.collectionViewLayout.minimumLineSpacing = 0;
    self.collectionView = [[NSCollectionView alloc] initWithFrame:NSZeroRect];
    self.collectionView.collectionViewLayout = self.collectionViewLayout;
    [self.collectionView registerClass:MusaicItem.class forItemWithIdentifier:NSStringFromClass(MusaicItem.class)];
    self.collectionView.wantsLayer = YES;
    self.collectionView.dataSource = self;
    self.collectionView.backgroundColors = @[[NSColor colorWithRed:0.11 green:0.11 blue:0.13 alpha:1]];
    [self addSubview:self.collectionView];
    self.emptyLabel = [NSTextField wrappingLabelWithString:@"No album artwork yet.\nOpen MusaicFM Settings, refresh your music source, and save."];
    self.emptyLabel.textColor = [NSColor colorWithWhite:0.85 alpha:1];
    self.emptyLabel.font = [NSFont systemFontOfSize:14];
    self.emptyLabel.alignment = NSTextAlignmentCenter;
    self.emptyLabel.maximumNumberOfLines = 3;
    self.emptyLabel.translatesAutoresizingMaskIntoConstraints = NO;
    [self addSubview:self.emptyLabel];
    [NSLayoutConstraint activateConstraints:@[
        [self.emptyLabel.centerXAnchor constraintEqualToAnchor:self.centerXAnchor],
        [self.emptyLabel.centerYAnchor constraintEqualToAnchor:self.centerYAnchor],
        [self.emptyLabel.widthAnchor constraintLessThanOrEqualToAnchor:self.widthAnchor multiplier:0.85],
        [self.emptyLabel.widthAnchor constraintLessThanOrEqualToConstant:480]
    ]];
}

- (void)prepareLayout
{
    if (!self.collectionView) return;
    NSInteger rows = MAX(1, MIN(8, [Preferences preferences].rows));
    if (NSEqualRects(self.appliedBounds, self.bounds) && self.appliedRows == rows) return;
    self.appliedBounds = self.bounds;
    self.appliedRows = rows;
    CGFloat width = NSWidth(self.bounds), height = NSHeight(self.bounds);
    NSInteger previousCount = self.cellCount;
    self.cellCount = 0;
    NSRect frame = NSZeroRect;
    if (isfinite(width) && isfinite(height) && isfinite(NSMinX(self.bounds)) &&
        isfinite(NSMinY(self.bounds)) && width > 0 && height > 0) {
        CGFloat side = MAX(height / rows, width / 512.0);
        // Bound work for pathological transient aspect ratios and corrupt settings.
        if (isfinite(side) && side > 0) {
            NSInteger columns = MAX(1, MIN(512, (NSInteger)ceil(width / side - 1e-9)));
            NSInteger actualRows = MAX(1, MIN(8, (NSInteger)ceil(height / side - 1e-9)));
            self.cellCount = columns * actualRows;
            self.collectionViewLayout.itemSize = NSMakeSize(side, side);
            frame = NSMakeRect(NSMinX(self.bounds) + (width - columns * side) / 2,
                               NSMinY(self.bounds) + (height - actualRows * side) / 2,
                               columns * side, actualRows * side);
        }
    }
    self.collectionView.frame = frame;
    [self.collectionViewLayout invalidateLayout];
    if (previousCount != self.cellCount) [self rebuildCurrentItemsPreservingExisting:YES];
}

- (void)layout
{
    [super layout];
    [self prepareLayout];
}

- (NSInteger)maximalCount { return self.cellCount; }

- (void)cancelImageLoads
{
    self.imageGeneration += 1;
    for (MusaicItem *item in self.configuredItems) [item cancelImageLoad];
}

- (void)rebuildCurrentItemsPreservingExisting:(BOOL)preserve
{
    NSMutableArray<Artwork *> *items = [NSMutableArray arrayWithCapacity:self.cellCount];
    if (self.totalItems.count) {
        NSArray<Artwork *> *source = self.totalItems;
        BOOL randomize = !preserve && ![self usesFixtureImages];
        if (randomize) {
            NSMutableArray *shuffled = source.mutableCopy;
            [shuffled shuffle];
            source = shuffled;
        }
        if (preserve) {
            NSUInteger retained = MIN(self.currentItems.count, (NSUInteger)self.cellCount);
            [items addObjectsFromArray:[self.currentItems subarrayWithRange:NSMakeRange(0, retained)]];
        }
        while (items.count < (NSUInteger)self.cellCount)
            [items addObject:source[items.count % source.count]];
        if (randomize) [items shuffle];
    }
    self.currentItems = items.copy;
    self.lastCellIndex = NSNotFound;
    [self cancelImageLoads];
    [self.collectionView reloadData];
}

- (void)prepareData:(NSArray *)items
{
    NSMutableArray<Artwork *> *valid = [NSMutableArray array];
    for (id candidate in items) {
        if ([candidate isKindOfClass:Artwork.class] && [candidate artworkUrl].absoluteString.length)
            [valid addObject:candidate];
    }
    self.totalItems = valid.copy;
    self.emptyLabel.hidden = valid.count > 0;
    self.emptyLabel.stringValue = @"No album artwork yet.\nOpen MusaicFM Settings, refresh your music source, and save.";
    [self rebuildCurrentItemsPreservingExisting:NO];
}

// Explicit, DEBUG-only local fixture input; no provider or credentials are accessed.
- (BOOL)usesFixtureImages
{
#if DEBUG
    return [NSProcessInfo.processInfo.environment[@"MUSAICFM_FIXTURE_IMAGES"] length] > 0;
#else
    return NO;
#endif
}

- (NSArray<Artwork *> *)fixtureArtworks
{
#if DEBUG
    NSString *directory = NSProcessInfo.processInfo.environment[@"MUSAICFM_FIXTURE_IMAGES"];
    if (directory.length) {
        NSArray<NSURL *> *urls = [NSFileManager.defaultManager contentsOfDirectoryAtURL:
            [NSURL fileURLWithPath:directory isDirectory:YES] includingPropertiesForKeys:nil
            options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL];
        urls = [urls sortedArrayUsingComparator:^NSComparisonResult(NSURL *a, NSURL *b) {
            return [a.lastPathComponent compare:b.lastPathComponent options:NSNumericSearch];
        }];
        NSSet *extensions = [NSSet setWithArray:@[@"png", @"jpg", @"jpeg", @"tiff", @"heic"]];
        NSMutableArray *artworks = [NSMutableArray array];
        for (NSURL *url in urls) {
            if (![extensions containsObject:url.pathExtension.lowercaseString]) continue;
            Artwork *artwork = [Artwork new];
            artwork.artworkUrl = url;
            artwork.album = url.lastPathComponent;
            [artworks addObject:artwork];
        }
        return artworks.copy;
    }
#endif
    return nil;
}

- (void)fetchData
{
    [self refreshArtworkWithCompletion:nil];
}

- (void)publishAppleMusicProgressForGeneration:(NSUInteger)generation finished:(BOOL)finished cancelled:(BOOL)cancelled error:(NSError *)error
{
    if (self.fetchGeneration != generation) return;
    NSMutableDictionary *info = [@{@"completed": @(self.appleMusicCompleted), @"total": @(self.appleMusicTotal),
                                  @"finished": @(finished), @"cancelled": @(cancelled), @"generation": @(generation)} mutableCopy];
    if (error) info[@"error"] = error;
    [NSNotificationCenter.defaultCenter postNotificationName:MusaicFMArtworkRefreshProgressNotification object:self
        userInfo:info];
}

- (void)cancelArtworkRefresh
{
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf cancelArtworkRefresh]; });
        return;
    }
    NSUInteger generation = ++self.fetchGeneration;
    BOOL musicWasActive = self.appleMusicRefreshActive;
    self.appleMusicRefreshActive = NO;
    void (^completion)(NSArray *, NSError *) = self.refreshCompletion;
    self.refreshCompletion = nil;
    [self.manager cancelAllRequests];
    if (completion) completion(nil, [self refreshCancellationError]);
    // Completion may start a replacement scan. Never let this terminal event
    // hide the replacement's progress or alter its metadata operation.
    if (musicWasActive) [self publishAppleMusicProgressForGeneration:generation finished:YES cancelled:YES error:nil];
}

- (NSError *)refreshCancellationError
{
    return [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled
        userInfo:@{NSLocalizedDescriptionKey: @"The artwork refresh was cancelled."}];
}

- (void)finishRefreshForGeneration:(NSUInteger)generation artworks:(NSArray *)artworks error:(NSError *)error
{
    if (self.fetchGeneration != generation) return;
    void (^completion)(NSArray *, NSError *) = self.refreshCompletion;
    self.refreshCompletion = nil;
    if (completion) completion(artworks, error);
}

- (void)refreshArtworkWithCompletion:(void (^)(NSArray *artworks, NSError *error))completion
{
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) strongSelf = weakSelf;
            if (strongSelf) [strongSelf refreshArtworkWithCompletion:completion];
            else if (completion) completion(nil, [NSError errorWithDomain:NSURLErrorDomain code:NSURLErrorCancelled userInfo:nil]);
        });
        return;
    }
    NSUInteger generation = ++self.fetchGeneration;
    self.appleMusicRefreshActive = NO;
    void (^previous)(NSArray *, NSError *) = self.refreshCompletion;
    self.refreshCompletion = nil;
    [self.manager cancelAllRequests];
    if (previous) previous(nil, [self refreshCancellationError]);
    // A superseded callback can start a newer request reentrantly; that newer request wins.
    if (self.fetchGeneration != generation || !self.renderingActive) {
        if (completion) completion(nil, [self refreshCancellationError]);
        return;
    }
    self.refreshCompletion = completion;
    NSArray *fixtures = [self fixtureArtworks];
    if (fixtures) {
        [self prepareData:fixtures];
        [self finishRefreshForGeneration:generation artworks:fixtures error:nil];
        return;
    }
    Preferences *preferences = [Preferences preferences];
    if (!self.totalItems.count && preferences.artworks.count) [self prepareData:preferences.artworks];
    // Settings owns provider credentials and metadata refresh. The system host only
    // reads the saved artwork snapshot and downloads its public image URLs.
    if (preferences.usesSharedSnapshot) {
        [self prepareData:preferences.artworks];
        [self finishRefreshForGeneration:generation artworks:preferences.artworks ?: @[] error:nil];
        return;
    }
    __weak typeof(self) weakSelf = self;
    void (^done)(NSArray *) = ^(NSArray *artworks) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf.renderingActive || strongSelf.fetchGeneration != generation) return;
        [strongSelf prepareData:artworks];
        [strongSelf finishRefreshForGeneration:generation artworks:artworks ?: @[] error:nil];
    };
    void (^failure)(NSError *) = ^(NSError *error) {
        typeof(self) strongSelf = weakSelf;
        if (!strongSelf.renderingActive || strongSelf.fetchGeneration != generation) return;
        if (!strongSelf.totalItems.count) {
            strongSelf.emptyLabel.hidden = NO;
            strongSelf.emptyLabel.stringValue = @"Couldn’t load album artwork.\nOpen MusaicFM Settings, check your music source, and save.";
        }
        [strongSelf finishRefreshForGeneration:generation artworks:nil error:error ?: [NSError errorWithDomain:
            @"com.obrhoff.MusaicFM.Renderer" code:1 userInfo:@{NSLocalizedDescriptionKey: @"The artwork could not be loaded."}]];
    };
    switch (preferences.mode) {
        case PreferencesModeLastFmUser: [self.manager performLastfmWeekly:done andFailure:failure]; break;
        case PreferencesModeTag: [self.manager performLastfmTag:done andFailure:failure]; break;
        case PreferencesModeSpotifyUser: [self.manager performSpotifyUserAlbums:done andFailure:failure]; break;
        case PreferencesModeSpotifyReleases: [self.manager performSpotifyReleases:done andFailure:failure]; break;
        case PreferencesModeSpotifyLikedSongs: [self.manager performSpotifyLikedSongs:done andFailure:failure]; break;
        case PreferencesModeAppleMusicLibrary:
        case PreferencesModeAppleMusicFavouriteAlbums:
        case PreferencesModeAppleMusicFavouriteSongs:
        case PreferencesModeAppleMusicPlaylist:
        case PreferencesModeAppleMusicRecentlyAdded:
        case PreferencesModeAppleMusicRecentlyPlayed: {
            self.appleMusicRefreshActive = YES;
            self.appleMusicCompleted = 0; self.appleMusicTotal = 0;
            void (^publish)(BOOL, NSError *) = ^(BOOL finished, NSError *error) {
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf.renderingActive || strongSelf.fetchGeneration != generation) return;
                if (finished) strongSelf.appleMusicRefreshActive = NO;
                [strongSelf publishAppleMusicProgressForGeneration:generation finished:finished cancelled:NO error:error];
            };
            publish(NO, nil);
            [self.manager performAppleMusicLibraryWithProgress:^(NSUInteger completed, NSUInteger total) {
                typeof(self) strongSelf = weakSelf;
                if (!strongSelf.renderingActive || strongSelf.fetchGeneration != generation) return;
                strongSelf.appleMusicCompleted = completed; strongSelf.appleMusicTotal = total; publish(NO, nil);
            } completion:^(NSArray *artworks) {
                publish(YES, nil); done(artworks);
            } andFailure:^(NSError *error) {
                NSError *failureError = error ?: [NSError errorWithDomain:@"com.obrhoff.MusaicFM.Renderer" code:1
                    userInfo:@{NSLocalizedDescriptionKey: @"Apple Music artwork could not be loaded."}];
                publish(YES, failureError); failure(failureError);
            }];
            break;
        }
        default: failure([NSError errorWithDomain:@"com.obrhoff.MusaicFM.Renderer" code:2
            userInfo:@{NSLocalizedDescriptionKey: @"Choose a music source in MusaicFM Settings."}]); break;
    }
}

- (void)startTimer
{
    [self.timer invalidate];
    self.timer = nil;
    if (!self.renderingActive) return;
    NSTimeInterval delay = MAX(1, MIN(60, [Preferences preferences].delays));
    __weak typeof(self) weakSelf = self;
    self.timer = [NSTimer timerWithTimeInterval:delay repeats:YES block:^(NSTimer *timer) {
        [weakSelf animate];
    }];
    [NSRunLoop.mainRunLoop addTimer:self.timer forMode:NSRunLoopCommonModes];
}

- (void)startAnimation
{
    [self commonInit];
    if (self.renderingActive) return;
    [super startAnimation];
    self.renderingActive = YES;
    [[Preferences preferences] reload];
    [self prepareLayout];
    [self.collectionView reloadData];
    [self fetchData];
    [self startTimer];
    [self logLifecycle:@"Started renderer"];
}

- (void)stopAnimation
{
    if (self.renderingActive) [self logLifecycle:@"Stopped renderer"];
    self.resumeAfterWake = NO;
    self.renderingActive = NO;
    self.fetchGeneration += 1;
    void (^completion)(NSArray *, NSError *) = self.refreshCompletion;
    self.refreshCompletion = nil;
    [self.timer invalidate];
    self.timer = nil;
    [self.manager cancelAllRequests];
    [self cancelImageLoads];
    [super stopAnimation];
    if (completion) completion(nil, [self refreshCancellationError]);
}

- (void)viewWillMoveToWindow:(NSWindow *)newWindow
{
    if (!newWindow) {
        if (self.renderingActive) [self logLifecycle:@"Detached renderer"];
        [self stopAnimation];
    }
    [super viewWillMoveToWindow:newWindow];
}

- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    // Embedded preference previews and hosts that omit callbacks have a window lifecycle.
    if (self.window) [self startAnimation];
    else [self stopAnimation];
}

- (void)onSleepNote:(NSNotification *)notification
{
    BOOL resume = self.renderingActive;
    [self stopAnimation];
    self.resumeAfterWake = resume;
}

- (void)onWakeNote:(NSNotification *)notification
{
    BOOL resume = self.resumeAfterWake;
    self.resumeAfterWake = NO;
    if (resume && self.window) [self startAnimation];
}

- (void)preferencesDidChange:(NSNotification *)notification
{
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf preferencesDidChange:notification]; });
        return;
    }
    if (!self.renderingActive) return;
    BOOL reload = ![notification.userInfo[@"reload"] isEqual:@NO];
    if (reload) [[Preferences preferences] reload];
    [self prepareLayout];
    if (reload || [notification.userInfo[@"fetch"] boolValue]) [self fetchData];
    [self startTimer];
}

- (void)animate
{
    if (!self.renderingActive || !self.currentItems.count || !self.totalItems.count) return;
    NSMutableArray<Artwork *> *available = self.totalItems.mutableCopy;
    [available removeObjectsInArray:self.currentItems];
    if (!available.count) return;
    NSUInteger count = self.currentItems.count;
    BOOL fixture = [self usesFixtureImages];
    NSUInteger index = fixture ? (self.lastCellIndex == NSNotFound ? 0 : ((NSUInteger)self.lastCellIndex + 1) % count)
                               : arc4random_uniform((uint32_t)count);
    if (count > 1 && index == (NSUInteger)self.lastCellIndex) index = (index + 1) % count;
    Artwork *artwork = available[fixture ? 0 : arc4random_uniform((uint32_t)available.count)];
    NSMutableArray *current = self.currentItems.mutableCopy;
    current[index] = artwork;
    self.currentItems = current.copy;
    self.lastCellIndex = index;
    MusaicItem *item = (MusaicItem *)[self.collectionView itemAtIndex:index];
    if (item) [self configure:item forUrl:artwork.artworkUrl andType:MusaicAnimationFlip];
}

- (BOOL)hasConfigureSheet { return !Preferences.isScreenSaverHost; }

- (NSWindow *)configureSheet
{
    if (Preferences.isScreenSaverHost) return nil;
    if (!self.prefencesViewController) {
        self.prefencesViewController = [PreferencesViewController new];
        [self.prefencesViewController loadWindow];
    }
    NSWindow *window = self.prefencesViewController.window;
    window.styleMask = NSWindowStyleMaskTitled;
    return window;
}

- (NSCollectionViewItem *)collectionView:(NSCollectionView *)collectionView itemForRepresentedObjectAtIndexPath:(NSIndexPath *)indexPath
{
    MusaicItem *item = [collectionView makeItemWithIdentifier:NSStringFromClass(MusaicItem.class) forIndexPath:indexPath];
    Artwork *artwork = indexPath.item < self.currentItems.count ? self.currentItems[indexPath.item] : nil;
    [self configure:item forUrl:artwork.artworkUrl andType:MusaicAnimationFade];
    return item;
}

- (void)configure:(MusaicItem *)item forUrl:(NSURL *)url andType:(MusaicAnimation)type
{
    if (!item) return;
    [item cancelImageLoad];
    [self.configuredItems addObject:item];
    item.representedArtworkURL = url;
    if (!url || !self.renderingActive) {
        item.imageView.image = [[NSBundle current] imageForResource:@"placeholder"];
        return;
    }
    NSUInteger imageGeneration = self.imageGeneration;
    NSUInteger requestGeneration = item.imageRequestGeneration;
    __weak typeof(self) weakSelf = self;
    __weak MusaicItem *weakItem = item;
    void (^apply)(NSImage *) = ^(NSImage *image) {
        typeof(self) strongSelf = weakSelf;
        MusaicItem *strongItem = weakItem;
        if (!strongSelf.renderingActive || strongSelf.imageGeneration != imageGeneration ||
            !strongItem || strongItem.imageRequestGeneration != requestGeneration ||
            ![strongItem.representedArtworkURL isEqual:url]) return;
        strongItem.imageOperation = nil;
        if (!image) return; // The independent animation timer continues after failures.
        strongItem.imageView.image = image;
        if (type == MusaicAnimationNone) return;
        if (type == MusaicAnimationFlip && !NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion) {
            CABasicAnimation *rotation = [CABasicAnimation animationWithKeyPath:@"transform.rotation.y"];
            rotation.fromValue = @(M_PI_2);
            rotation.toValue = @0;
            rotation.duration = 0.75;
            rotation.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionEaseInEaseOut];
            [strongItem.imageView.layer addAnimation:rotation forKey:@"artworkRotation"];
        } else {
            CATransition *transition = [CATransition animation];
            transition.type = kCATransitionFade;
            transition.duration = 0.3;
            [strongItem.imageView.layer addAnimation:transition forKey:@"artworkFade"];
        }
    };
    if (url.isFileURL) {
        apply([[NSImage alloc] initWithContentsOfURL:url]);
    } else {
        item.imageOperation = [[SDWebImageManager sharedManager] loadImageWithURL:url options:0 progress:nil
            completed:^(NSImage *image, NSData *data, NSError *error, SDImageCacheType cacheType, BOOL finished, NSURL *imageURL) {
                if (finished) apply(image);
            }];
    }
}

- (NSInteger)numberOfSectionsInCollectionView:(NSCollectionView *)collectionView { return 1; }

- (NSInteger)collectionView:(NSCollectionView *)collectionView numberOfItemsInSection:(NSInteger)section
{
    return self.cellCount;
}

@end
