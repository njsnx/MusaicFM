//
//  Preferences.m
//  MusaicFM
//
//  Created by Dennis Oberhoff on 13/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

@import ScreenSaver;
@import QuartzCore;
@import AuthenticationServices;
@import Security;
#import <CommonCrypto/CommonDigest.h>
#import <os/log.h>

#import "PreferencesViewController.h"
#import "Preferences.h"
#import "Constants.h"
#import "Manager.h"
#import "Constants.h"
#import "Factory.h"
#import "MusaicFMView.h"
#import "NSBundle+Bundle.h"

// Keep these codes stable so a report can identify the failed validation step
// without recording the callback URL, authorization code, or state nonce.
typedef NS_ENUM(NSInteger, MusaicFMSpotifyAuthenticationError) {
    MusaicFMSpotifyAuthenticationUnexpectedCallback = 3,
    MusaicFMSpotifyAuthenticationDuplicateParameter = 4,
    MusaicFMSpotifyAuthenticationStateMismatch = 5,
    MusaicFMSpotifyAuthenticationContradictoryResponse = 6,
    MusaicFMSpotifyAuthenticationAccessDenied = 7,
    MusaicFMSpotifyAuthenticationProviderError = 8,
    MusaicFMSpotifyAuthenticationMissingCode = 9
};

// Runtime lookup keeps Music automation out of the legacy screensaver bundle.
@protocol MusaicFMSettingsMusicProvider <NSObject>
- (instancetype)initWithPreferences:(Preferences *)preferences;
- (void)loadPlaylistsWithCompletion:(void (^)(NSArray<NSDictionary *> *, NSError *))completion;
- (void)cancel;
@end

@interface PreferencesViewController () <ASWebAuthenticationPresentationContextProviding, NSTextFieldDelegate, NSWindowDelegate>

@property (nonatomic, readwrite, weak) IBOutlet NSButton* doneButton;
@property (nonatomic, readwrite, weak) IBOutlet NSSlider* rowSlider;
@property (nonatomic, readwrite, weak) IBOutlet NSSlider* delaySlider;

@property (nonatomic, readwrite, weak) IBOutlet NSTextField* titleLabel;
@property (nonatomic, readwrite, weak) IBOutlet NSTextField* descriptionLabel;
@property (nonatomic, readwrite, weak) IBOutlet NSTextField* rowLabel;
@property (nonatomic, readwrite, weak) IBOutlet NSTextField* delayLabel;
@property (nonatomic, readwrite, weak) IBOutlet NSTextField* delayDescriptionLabel;

@property (nonatomic, readwrite, weak) IBOutlet NSTextField* lastFmUserTextField;
@property (nonatomic, readwrite, weak) IBOutlet NSTextField* lastFmTagTextField;

@property (nonatomic, readwrite, weak) IBOutlet NSTextField* lastFMPeriodLabel;
@property (nonatomic, readwrite, weak) IBOutlet NSButton* lastfmPlayedAlbumsRadio;
@property (nonatomic, readwrite, weak) IBOutlet NSButton* lastFmTagRadio;
@property (nonatomic, readwrite, weak) IBOutlet NSButton* spotifyPlayedAlbumsRadio;
@property (nonatomic, readwrite, weak) IBOutlet NSButton* spotifyNewRadio;
@property (nonatomic, readwrite, weak) IBOutlet NSButton* spotifyFavoriteSongsRadio;
@property (nonatomic, readwrite, weak) IBOutlet NSButton* spotifySignIn;

@property (nonatomic, readwrite, weak) IBOutlet NSPopUpButton* lastFmWeeklyButton;
@property (nonatomic, readwrite, weak) IBOutlet NSView* contentView;
@property (nonatomic, readwrite, weak) IBOutlet NSView* containerView;

@property (nonatomic, weak) IBOutlet NSView *previewContainer;
@property (nonatomic, strong) MusaicFMView *previewView;
@property (nonatomic, readwrite, strong) Manager* manager;
@property (nonatomic, readwrite, strong) Preferences* preferences;
@property (nonatomic, strong) ASWebAuthenticationSession *authenticationSession;
@property (nonatomic, copy) NSString *authenticationState;
@property (nonatomic, copy) NSString *codeVerifier;
@property (nonatomic, strong) NSTimer *previewRefreshTimer;
@property (nonatomic) BOOL authenticationInProgress;
@property (nonatomic) NSUInteger authenticationGeneration;
@property (nonatomic) BOOL savingSettings;
@property (nonatomic) NSUInteger saveGeneration;
@property (nonatomic, strong) NSMapTable<NSControl *, NSNumber *> *controlStates;
@property (nonatomic, strong) NSButton *lastfmAPIKeyButton;
@property (nonatomic, strong) NSButton *appleMusicRadio;
@property (nonatomic, strong) NSPopUpButton *appleMusicSourcePopup;
@property (nonatomic, strong) NSPopUpButton *appleMusicPlaylistPopup;
@property (nonatomic, strong) NSPopUpButton *appleMusicLimitPopup;
@property (nonatomic, strong) NSButton *appleMusicRefreshButton;
@property (nonatomic, strong) NSButton *appleMusicCancelButton;
@property (nonatomic, strong) NSProgressIndicator *appleMusicProgress;
@property (nonatomic, strong) NSTextField *appleMusicStatusLabel;
@property (nonatomic, strong) id<MusaicFMSettingsMusicProvider> appleMusicProvider;
@property (nonatomic, copy) NSArray<NSDictionary *> *appleMusicPlaylists;
@property (nonatomic) BOOL appleMusicConnecting;
@property (nonatomic) BOOL appleMusicScanning;
@property (nonatomic) BOOL appleMusicPlaylistsLoaded;
@property (nonatomic) BOOL appleMusicWindowClosed;
@property (nonatomic) NSUInteger appleMusicSelectionGeneration;
@property (nonatomic) NSUInteger appleMusicPlaylistGeneration;
@property (nonatomic) NSUInteger appleMusicProgressGeneration;


@end

@implementation PreferencesViewController

- (void)awakeFromNib
{
    [super awakeFromNib];
    [self configure];
}

- (void)configure
{
    self.window.delegate = self;
    self.manager = [Manager new];
    self.preferences = [Preferences preferences];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(credentialsDidChange:)
        name:MusaicFMSpotifyCredentialsDidChangeNotification object:self.preferences];
    [self.preferences validate];
    NSArray *legacySources = @[self.lastfmPlayedAlbumsRadio, self.lastFmTagRadio, self.spotifyPlayedAlbumsRadio, self.spotifyNewRadio, self.spotifyFavoriteSongsRadio];
    [legacySources enumerateObjectsUsingBlock:^(NSButton *button, NSUInteger index, BOOL *stop) { button.tag = (NSInteger)index; }];
    self.contentView.hidden = NO;
    self.containerView.wantsLayer = YES;

    self.lastFmTagTextField.delegate = self;
    self.lastFmUserTextField.delegate = self;

    self.lastfmAPIKeyButton = [NSButton buttonWithTitle:@"API Key…" target:self action:@selector(changeLastfmAPIKey:)];
    self.lastfmAPIKeyButton.toolTip = @"Use an API key from your own Last.fm account.";
    if ([self.lastFmTagTextField.superview isKindOfClass:NSStackView.class])
        [(NSStackView *)self.lastFmTagTextField.superview addArrangedSubview:self.lastfmAPIKeyButton];

    [self configureAppleMusicControls];
    self.previewView = [[MusaicFMView alloc] initWithFrame:self.previewContainer.bounds isPreview:YES];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appleMusicProgressChanged:)
        name:MusaicFMArtworkRefreshProgressNotification object:self.previewView];
    self.previewView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.previewContainer addSubview:self.previewView];
    self.previewContainer.wantsLayer = YES;
    self.previewContainer.layer.cornerRadius = 8;
    self.previewContainer.layer.masksToBounds = YES;

    [self.lastFmWeeklyButton addItemsWithTitles:@[ [NSBundle localizedString:@"lastfm_fetch_period_overall"],
                                                   [NSBundle localizedString:@"lastfm_fetch_period_seven_days"],
                                                   [NSBundle localizedString:@"lastfm_fetch_period_one_month"],
                                                   [NSBundle localizedString:@"lastfm_fetch_period_three_month"],
                                                   [NSBundle localizedString:@"lastfm_fetch_period_six_month"],
                                                   [NSBundle localizedString:@"lastfm_fetch_period_one_year"]]];

    [self updateView];
}

- (void)updateView
{

    BOOL musicSelected = [self isAppleMusicMode:self.preferences.mode];
    if (musicSelected) [self.appleMusicSourcePopup selectItemWithTag:(NSInteger)self.preferences.mode];
    self.appleMusicRadio.tag = self.appleMusicSourcePopup.selectedItem.tag;
    NSButton *radioButton;
    for (NSButton *button in self.radioButtons) if (button.tag == (NSInteger)self.preferences.mode) radioButton = button;
    for (NSButton* button in self.radioButtons) {
        button.state = button == radioButton ? NSControlStateValueOn : NSControlStateValueOff;
    }

    for (NSButton* button in @[ self.spotifyPlayedAlbumsRadio, self.spotifyNewRadio, self.spotifyFavoriteSongsRadio ]) {
        button.enabled = self.preferences.spotifyToken.length && !self.savingSettings && !self.authenticationInProgress;
    }

    self.rowSlider.integerValue = self.preferences.rows;
    self.delaySlider.integerValue = self.preferences.delays;
    self.lastFmUserTextField.stringValue = self.preferences.lastfmUser;
    self.lastFmTagTextField.stringValue = self.preferences.lastfmTag;

    self.titleLabel.stringValue = [NSBundle localizedString:@"app_title"];
    self.descriptionLabel.stringValue = @"Choose Last.fm, Spotify, or Apple Music artwork for your macOS 27 screensaver. Artwork refreshes in this app. Save Settings applies your choices to the screensaver.";
    self.rowLabel.stringValue = [NSBundle localizedString:@"rows"];

    self.delayLabel.stringValue = [NSBundle localizedString:@"delay"];

    self.spotifySignIn.title = self.preferences.spotifyToken.length
        ? [NSBundle localizedString:@"spotify_sign_out"]
        : [NSBundle localizedString:@"spotify_sign_in"];

    self.spotifyNewRadio.title = [NSBundle localizedString:@"spotify_new_releases"];
    self.spotifyFavoriteSongsRadio.title = [NSBundle localizedString:@"spotify_liked_songs"];
    self.spotifyPlayedAlbumsRadio.title = [NSBundle localizedString:@"spotify_albums"];
    self.lastFMPeriodLabel.stringValue = [NSBundle localizedString:@"lastfm_fetch_period_overall_title"];
    self.lastFmTagRadio.title = [NSBundle localizedString:@"lastfm_tags"];
    self.lastfmPlayedAlbumsRadio.title = [NSBundle localizedString:@"lastfm_user_albums"];
    self.delayDescriptionLabel.stringValue = [NSString stringWithFormat:[NSBundle localizedString:@"delay_in_seconds"], self.delaySlider.integerValue];
    self.doneButton.title = self.savingSettings ? @"Saving…" : @"Save Settings";
    self.doneButton.enabled = !self.savingSettings && !self.authenticationInProgress &&
        !self.appleMusicConnecting && !self.appleMusicScanning;
    self.spotifySignIn.enabled = !self.savingSettings && !self.authenticationInProgress;
    self.lastfmAPIKeyButton.enabled = !self.savingSettings && !self.authenticationInProgress;
    if (self.preferences.lastfmWeekly >= 0 && self.preferences.lastfmWeekly < self.lastFmWeeklyButton.numberOfItems)
        [self.lastFmWeeklyButton selectItemAtIndex:self.preferences.lastfmWeekly];
    [self updateAppleMusicControls];
}

- (BOOL)isAppleMusicMode:(PreferencesMode)mode {
    return mode >= PreferencesModeAppleMusicLibrary && mode <= PreferencesModeAppleMusicRecentlyPlayed;
}

- (void)configureAppleMusicControls {
    self.appleMusicWindowClosed = NO;
    self.appleMusicPlaylists = @[];
    self.appleMusicRadio = [NSButton radioButtonWithTitle:@"Apple Music" target:self action:@selector(didSelectRadio:)];
    self.appleMusicRadio.font = [NSFont systemFontOfSize:18 weight:NSFontWeightSemibold];
    self.appleMusicRadio.tag = PreferencesModeAppleMusicLibrary;
    self.appleMusicSourcePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    NSArray *sources = @[@"All albums", @"Favourite albums", @"Favourite songs", @"Playlist", @"Recently added", @"Recently played"];
    [self.appleMusicSourcePopup addItemsWithTitles:sources];
    [self.appleMusicSourcePopup.itemArray enumerateObjectsUsingBlock:^(NSMenuItem *item, NSUInteger index, BOOL *stop) {
        item.tag = 6 + (NSInteger)index;
    }];
    self.appleMusicSourcePopup.target = self;
    self.appleMusicSourcePopup.action = @selector(appleMusicSourceChanged:);
    self.appleMusicSourcePopup.accessibilityLabel = @"Apple Music artwork source";
    self.appleMusicPlaylistPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.appleMusicPlaylistPopup.target = self;
    self.appleMusicPlaylistPopup.action = @selector(appleMusicPlaylistChanged:);
    self.appleMusicPlaylistPopup.accessibilityLabel = @"Apple Music playlist";
    self.appleMusicPlaylistPopup.menu.autoenablesItems = NO;
    [self rebuildAppleMusicPlaylistMenu];
    self.appleMusicLimitPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (NSNumber *limit in @[@100, @250, @500, @1000, @5000]) {
        [self.appleMusicLimitPopup addItemWithTitle:limit.stringValue];
        self.appleMusicLimitPopup.lastItem.tag = limit.integerValue;
    }
    self.appleMusicLimitPopup.target = self;
    self.appleMusicLimitPopup.action = @selector(appleMusicLimitChanged:);
    self.appleMusicLimitPopup.accessibilityLabel = @"Maximum Apple Music albums";
    NSTextField *limitLabel = [NSTextField labelWithString:@"Album limit:"];
    NSStackView *limits = [NSStackView stackViewWithViews:@[limitLabel, self.appleMusicLimitPopup]];
    limits.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    limits.alignment = NSLayoutAttributeCenterY; limits.spacing = 8;
    self.appleMusicRefreshButton = [NSButton buttonWithTitle:@"Connect to Music" target:self action:@selector(refreshAppleMusic:)];
    self.appleMusicCancelButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelAppleMusic:)];
    self.appleMusicRefreshButton.controlSize = NSControlSizeSmall;
    self.appleMusicCancelButton.controlSize = NSControlSizeSmall;
    NSStackView *buttons = [NSStackView stackViewWithViews:@[self.appleMusicRefreshButton, self.appleMusicCancelButton]];
    buttons.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    buttons.alignment = NSLayoutAttributeCenterY; buttons.spacing = 8;
    self.appleMusicProgress = [NSProgressIndicator new];
    self.appleMusicProgress.style = NSProgressIndicatorStyleBar;
    self.appleMusicProgress.indeterminate = YES;
    self.appleMusicProgress.hidden = YES;
    self.appleMusicStatusLabel = [NSTextField wrappingLabelWithString:@"Connect to read album artwork from your Music library. Only artwork and album details are read."];
    self.appleMusicStatusLabel.font = [NSFont systemFontOfSize:11];
    self.appleMusicStatusLabel.textColor = NSColor.secondaryLabelColor;
    self.appleMusicStatusLabel.maximumNumberOfLines = 4;
    self.appleMusicStatusLabel.preferredMaxLayoutWidth = 230;
    NSStackView *column = [NSStackView stackViewWithViews:@[self.appleMusicRadio, self.appleMusicSourcePopup,
        self.appleMusicPlaylistPopup, limits, buttons, self.appleMusicProgress, self.appleMusicStatusLabel]];
    column.orientation = NSUserInterfaceLayoutOrientationVertical;
    column.alignment = NSLayoutAttributeLeading; column.spacing = 8;
    column.detachesHiddenViews = NO;
    column.translatesAutoresizingMaskIntoConstraints = NO;
    for (NSView *view in @[self.appleMusicSourcePopup, self.appleMusicPlaylistPopup, self.appleMusicProgress, self.appleMusicStatusLabel]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [view.widthAnchor constraintEqualToConstant:230].active = YES;
    }
    [self.appleMusicProgress.heightAnchor constraintEqualToConstant:12].active = YES;
    [column.widthAnchor constraintEqualToConstant:230].active = YES;
    // Locate the existing services row without depending on Interface Builder IDs.
    NSStackView *services;
    for (NSView *ancestor = self.lastfmPlayedAlbumsRadio.superview; ancestor; ancestor = ancestor.superview) {
        if ([ancestor isKindOfClass:NSStackView.class] && [self.spotifyPlayedAlbumsRadio isDescendantOf:ancestor]) {
            services = (NSStackView *)ancestor; break;
        }
    }
    if (services) {
        NSBox *divider = [NSBox new]; divider.boxType = NSBoxSeparator;
        divider.translatesAutoresizingMaskIntoConstraints = NO;
        [divider.widthAnchor constraintEqualToConstant:1].active = YES;
        [divider.heightAnchor constraintEqualToConstant:190].active = YES;
        [services addArrangedSubview:divider]; [services addArrangedSubview:column];
        services.spacing = 28;
    }
    self.window.contentMinSize = NSMakeSize(920, 700);
    [self.window setContentSize:NSMakeSize(1000, 730)];
}

- (void)updateAppleMusicControls {
    BOOL selected = [self isAppleMusicMode:self.preferences.mode];
    BOOL locked = self.savingSettings || self.authenticationInProgress;
    BOOL busy = self.appleMusicConnecting || self.appleMusicScanning;
    self.appleMusicRadio.enabled = !locked;
    self.appleMusicSourcePopup.enabled = !locked;
    self.appleMusicPlaylistPopup.enabled = selected && self.preferences.mode == PreferencesModeAppleMusicPlaylist &&
        !locked && !self.appleMusicConnecting && self.appleMusicPlaylistsLoaded;
    if (![self.appleMusicLimitPopup.menu itemWithTag:self.preferences.appleMusicLimit]) {
        [self.appleMusicLimitPopup addItemWithTitle:@(self.preferences.appleMusicLimit).stringValue];
        self.appleMusicLimitPopup.lastItem.tag = self.preferences.appleMusicLimit;
    }
    [self.appleMusicLimitPopup selectItemWithTag:self.preferences.appleMusicLimit];
    self.appleMusicLimitPopup.enabled = !locked;
    self.appleMusicRefreshButton.title = self.appleMusicPlaylistsLoaded ? @"Refresh Library" : @"Connect to Music";
    self.appleMusicRefreshButton.enabled = !locked && !busy;
    self.appleMusicCancelButton.enabled = !self.authenticationInProgress && busy;
    self.appleMusicProgress.hidden = !busy;
    if (busy && self.appleMusicProgress.indeterminate) [self.appleMusicProgress startAnimation:nil];
    else [self.appleMusicProgress stopAnimation:nil];
}

- (void)rebuildAppleMusicPlaylistMenu {
    [self.appleMusicPlaylistPopup removeAllItems];
    [self.appleMusicPlaylistPopup addItemWithTitle:self.appleMusicConnecting ? @"Reading playlists…" : @"Choose a playlist…"];
    self.appleMusicPlaylistPopup.lastItem.representedObject = @"";
    for (NSDictionary *playlist in self.appleMusicPlaylists) {
        [self.appleMusicPlaylistPopup addItemWithTitle:playlist[@"name"]];
        self.appleMusicPlaylistPopup.lastItem.representedObject = playlist[@"id"];
        if ([playlist[@"id"] isEqual:self.preferences.appleMusicPlaylistID]) {
            [self.appleMusicPlaylistPopup selectItem:self.appleMusicPlaylistPopup.lastItem];
            self.preferences.appleMusicPlaylistName = playlist[@"name"];
        }
    }
}

- (void)cancelAppleMusicWork {
    self.appleMusicSelectionGeneration += 1;
    self.appleMusicPlaylistGeneration += 1;
    id<MusaicFMSettingsMusicProvider> provider = self.appleMusicProvider;
    self.appleMusicProvider = nil;
    self.appleMusicConnecting = NO; self.appleMusicScanning = NO;
    [provider cancel];
    [self.previewView cancelArtworkRefresh];
    [self.appleMusicProgress stopAnimation:nil];
}

- (void)loadAppleMusicPlaylistsThenScan:(BOOL)scan {
    if (self.appleMusicWindowClosed || ![self isAppleMusicMode:self.preferences.mode]) return;
    if (self.appleMusicConnecting) return;
    if (self.appleMusicPlaylistsLoaded) { if (scan) [self beginAppleMusicScan]; return; }
    Class providerClass = NSClassFromString(@"AppleMusicLibrary");
    id<MusaicFMSettingsMusicProvider> provider = [providerClass instancesRespondToSelector:@selector(initWithPreferences:)] ?
        [[providerClass alloc] initWithPreferences:self.preferences] : nil;
    if (![provider respondsToSelector:@selector(loadPlaylistsWithCompletion:)] || ![provider respondsToSelector:@selector(cancel)]) {
        self.appleMusicStatusLabel.stringValue = @"Open the MusaicFM Settings app to connect to Apple Music.";
        [self updateView]; return;
    }
    self.appleMusicProvider = provider;
    self.appleMusicConnecting = YES;
    self.appleMusicProgress.indeterminate = YES;
    self.appleMusicStatusLabel.stringValue = @"Reading playlists from Music…";
    [self rebuildAppleMusicPlaylistMenu]; [self updateView];
    NSUInteger query = ++self.appleMusicPlaylistGeneration;
    NSUInteger selection = self.appleMusicSelectionGeneration;
    __weak typeof(self) weakSelf = self;
    [provider loadPlaylistsWithCompletion:^(NSArray<NSDictionary *> *playlists, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || self.appleMusicWindowClosed || self.appleMusicPlaylistGeneration != query ||
            self.appleMusicSelectionGeneration != selection || ![self isAppleMusicMode:self.preferences.mode]) return;
        self.appleMusicProvider = nil; self.appleMusicConnecting = NO;
        if (error) {
            self.appleMusicStatusLabel.stringValue = error.localizedDescription ?: @"Music playlists could not be read. Please try again.";
            [self rebuildAppleMusicPlaylistMenu]; [self updateView]; return;
        }
        NSMutableArray *valid = [NSMutableArray new]; NSMutableSet *seen = [NSMutableSet new];
        for (id item in playlists) {
            if (![item isKindOfClass:NSDictionary.class] || ![item[@"id"] isKindOfClass:NSString.class] ||
                ![item[@"name"] isKindOfClass:NSString.class] || ![item[@"id"] length] || [seen containsObject:item[@"id"]]) continue;
            [valid addObject:@{@"id": item[@"id"], @"name": item[@"name"]}]; [seen addObject:item[@"id"]];
        }
        self.appleMusicPlaylists = valid.copy; self.appleMusicPlaylistsLoaded = YES;
        [self rebuildAppleMusicPlaylistMenu];
        self.appleMusicStatusLabel.stringValue = self.preferences.artworks.count ?
            [NSString stringWithFormat:@"%lu albums ready. Refresh to update your library.", (unsigned long)self.preferences.artworks.count] :
            @"Music is connected. Choose a source and refresh its artwork.";
        [self updateView];
        if (scan) [self beginAppleMusicScan];
    }];
}

- (void)beginAppleMusicScan {
    if (self.appleMusicWindowClosed || ![self isAppleMusicMode:self.preferences.mode]) return;
    if (self.preferences.mode == PreferencesModeAppleMusicPlaylist &&
        ![self.appleMusicPlaylistPopup.selectedItem.representedObject length]) {
        self.appleMusicStatusLabel.stringValue = @"Choose a playlist to load its album artwork.";
        [self updateView]; return;
    }
    NSUInteger selection = self.appleMusicSelectionGeneration;
    self.appleMusicScanning = YES;
    self.appleMusicProgress.indeterminate = YES;
    self.appleMusicStatusLabel.stringValue = @"Reading artwork from Music…";
    [self updateView];
    __weak typeof(self) weakSelf = self;
    [self.previewView refreshArtworkWithCompletion:^(NSArray *artworks, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || self.appleMusicWindowClosed || self.appleMusicSelectionGeneration != selection ||
            ![self isAppleMusicMode:self.preferences.mode]) return;
        self.appleMusicScanning = NO;
        if (error) self.appleMusicStatusLabel.stringValue = error.localizedDescription ?: @"Music artwork could not be refreshed.";
        else self.appleMusicStatusLabel.stringValue = artworks.count ?
            [NSString stringWithFormat:@"%lu albums ready. Your previous artwork remains available offline.", (unsigned long)artworks.count] :
            @"No album artwork was found for this source. Try another source or playlist.";
        [self updateView];
        if (!error && !self.appleMusicPlaylistsLoaded) [self loadAppleMusicPlaylistsThenScan:NO];
    }];
}

- (void)appleMusicProgressChanged:(NSNotification *)notification {
    if (notification.object != self.previewView || self.appleMusicWindowClosed || ![self isAppleMusicMode:self.preferences.mode]) return;
    NSDictionary *info = notification.userInfo;
    NSUInteger generation = [info[@"generation"] unsignedIntegerValue];
    if (generation < self.appleMusicProgressGeneration) return;
    self.appleMusicProgressGeneration = generation;
    BOOL finished = [info[@"finished"] boolValue];
    BOOL cancelled = [info[@"cancelled"] boolValue];
    self.appleMusicScanning = !finished;
    NSUInteger completed = [info[@"completed"] unsignedIntegerValue], total = [info[@"total"] unsignedIntegerValue];
    self.appleMusicProgress.indeterminate = !total;
    self.appleMusicProgress.maxValue = MAX(1, total);
    self.appleMusicProgress.doubleValue = MIN(completed, total);
    if (!finished) self.appleMusicStatusLabel.stringValue = total ?
        [NSString stringWithFormat:@"Reading artwork: %lu of %lu tracks…", (unsigned long)completed, (unsigned long)total] :
        @"Reading your Music library…";
    else if (cancelled) self.appleMusicStatusLabel.stringValue = @"Scan cancelled. Your saved artwork is unchanged.";
    else if ([info[@"error"] isKindOfClass:NSError.class]) self.appleMusicStatusLabel.stringValue = [info[@"error"] localizedDescription];
    else if (self.preferences.artworks.count) self.appleMusicStatusLabel.stringValue =
        [NSString stringWithFormat:@"%lu albums ready.", (unsigned long)self.preferences.artworks.count];
    else self.appleMusicStatusLabel.stringValue = @"No artwork is ready yet. Try refreshing another source.";
    [self updateView];
    if (finished && !cancelled && !info[@"error"] && !self.appleMusicPlaylistsLoaded && !self.appleMusicConnecting)
        [self loadAppleMusicPlaylistsThenScan:NO];
}

- (IBAction)appleMusicSourceChanged:(id)sender {
    if (self.savingSettings || self.authenticationInProgress) return;
    [self didSelectRadio:self.appleMusicRadio];
}

- (IBAction)appleMusicPlaylistChanged:(id)sender {
    if (self.savingSettings || self.authenticationInProgress) return;
    NSString *requestedID = [self.appleMusicPlaylistPopup.selectedItem.representedObject copy] ?: @"";
    NSString *requestedName = requestedID.length ? [self.appleMusicPlaylistPopup.selectedItem.title copy] : @"";
    [self cancelAppleMusicWork];
    self.preferences.mode = PreferencesModeAppleMusicPlaylist;
    self.preferences.appleMusicPlaylistID = requestedID;
    self.preferences.appleMusicPlaylistName = requestedName;
    [self updateView]; [self beginAppleMusicScan];
}

- (IBAction)appleMusicLimitChanged:(id)sender {
    if (self.savingSettings || self.authenticationInProgress) return;
    NSInteger requestedLimit = self.appleMusicLimitPopup.selectedItem.tag;
    PreferencesMode requestedMode = (PreferencesMode)self.appleMusicSourcePopup.selectedItem.tag;
    [self cancelAppleMusicWork];
    self.preferences.appleMusicLimit = requestedLimit;
    self.preferences.mode = requestedMode;
    [self updateView];
    if (self.preferences.mode == PreferencesModeAppleMusicPlaylist) [self loadAppleMusicPlaylistsThenScan:YES];
    else [self beginAppleMusicScan];
}

- (IBAction)refreshAppleMusic:(id)sender {
    if (self.savingSettings || self.authenticationInProgress) return;
    PreferencesMode requestedMode = (PreferencesMode)self.appleMusicSourcePopup.selectedItem.tag;
    [self cancelAppleMusicWork];
    self.preferences.mode = requestedMode;
    self.appleMusicPlaylistsLoaded = NO;
    [self updateView];
    if (self.preferences.mode == PreferencesModeAppleMusicPlaylist) [self loadAppleMusicPlaylistsThenScan:YES];
    else [self beginAppleMusicScan];
}

- (IBAction)cancelAppleMusic:(id)sender {
    [self cancelAppleMusicWork];
    self.appleMusicStatusLabel.stringValue = @"Scan cancelled. Your saved artwork is unchanged.";
    [self updateView];
}

- (void)showError:(NSError *)error {
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"MusaicFM could not finish that change";
    alert.informativeText = error.localizedDescription ?: @"Please try again.";
    [alert beginSheetModalForWindow:self.window completionHandler:nil];
}

- (IBAction)changeLastfmAPIKey:(id)sender {
    if (self.savingSettings || self.authenticationInProgress) return;
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Last.fm API Key";
    alert.informativeText = @"Some Last.fm methods require the API key owner to have Pro. Enter your own eligible key, or leave this blank to use the bundled key. Your key stays in Keychain.";
    [alert addButtonWithTitle:@"Save API Key"];
    [alert addButtonWithTitle:@"Cancel"];
    NSSecureTextField *field = [[NSSecureTextField alloc] initWithFrame:NSMakeRect(0, 0, 320, 24)];
    field.stringValue = self.preferences.lastfmAPIKey ?: @"";
    field.placeholderString = @"Paste your Last.fm API key";
    alert.accessoryView = field;
    __weak typeof(self) weakSelf = self;
    [alert beginSheetModalForWindow:self.window completionHandler:^(NSModalResponse result) {
        typeof(self) self = weakSelf;
        if (!self || !self.window.visible || result != NSAlertFirstButtonReturn) return;
        NSError *error;
        if (![self.preferences saveLastfmAPIKey:field.stringValue error:&error]) { [self showError:error]; return; }
        if (self.preferences.mode <= PreferencesModeTag) [self.previewView fetchData];
    }];
}

- (NSString *)randomURLSafeString {
    unsigned char bytes[32];
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof(bytes), bytes) != errSecSuccess) return nil;
    NSString *encoded = [[NSData dataWithBytes:bytes length:sizeof(bytes)] base64EncodedStringWithOptions:0];
    return [[[encoded stringByReplacingOccurrencesOfString:@"+" withString:@"-"]
             stringByReplacingOccurrencesOfString:@"/" withString:@"_"] stringByReplacingOccurrencesOfString:@"=" withString:@""];
}

- (ASPresentationAnchor)presentationAnchorForWebAuthenticationSession:(ASWebAuthenticationSession *)session {
    return self.window;
}

- (IBAction)loginSpotify:(NSButton *)sender {
    if (self.authenticationInProgress) return;
    [self cancelAppleMusicWork];
    if (self.preferences.spotifyToken.length || self.preferences.spotifyRefresh.length) {
        [self.manager cancelAllRequests];
        [self.preferences clear];
        NSError *error;
        if (![self.preferences save:&error]) [self showError:error];
        [self updateView];
        [self.previewView fetchData];
        return;
    }
    self.authenticationInProgress = YES;
    NSUInteger attempt = ++self.authenticationGeneration;
    [self updateView];
    self.authenticationState = [self randomURLSafeString];
    self.codeVerifier = [self randomURLSafeString];
    if (!self.authenticationState || !self.codeVerifier) { self.authenticationInProgress = NO; [self updateView]; return; }
    NSData *verifierData = [self.codeVerifier dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(verifierData.bytes, (CC_LONG)verifierData.length, digest);
    NSString *challenge = [[NSData dataWithBytes:digest length:sizeof(digest)] base64EncodedStringWithOptions:0];
    challenge = [[[challenge stringByReplacingOccurrencesOfString:@"+" withString:@"-"]
                  stringByReplacingOccurrencesOfString:@"/" withString:@"_"] stringByReplacingOccurrencesOfString:@"=" withString:@""];
    NSURL *authorizationURL = [Factory spotifyAuthenticationWithChallenge:challenge state:self.authenticationState].URL;
    NSURLComponents *expected = [NSURLComponents componentsWithString:spotifyRedirectUrl];
    __weak typeof(self) weakSelf = self;
    self.authenticationSession = [[ASWebAuthenticationSession alloc] initWithURL:authorizationURL callbackURLScheme:expected.scheme
        completionHandler:^(NSURL *callbackURL, NSError *error) {
        dispatch_async(dispatch_get_main_queue(), ^{
            typeof(self) self = weakSelf;
            if (!self || !self.authenticationInProgress || self.authenticationGeneration != attempt) return;
            self.authenticationSession = nil;
            NSString *verifier = self.codeVerifier;
            self.codeVerifier = nil;
            if (error) {
                self.authenticationInProgress = NO;
                self.authenticationState = nil;
                [self updateView];
                if (![error.domain isEqual:ASWebAuthenticationSessionErrorDomain] || error.code != ASWebAuthenticationSessionErrorCodeCanceledLogin) [self showError:error];
                return;
            }
            NSURLComponents *callback = callbackURL ? [NSURLComponents componentsWithURL:callbackURL resolvingAgainstBaseURL:NO] : nil;
            NSMutableDictionary *query = [NSMutableDictionary new];
            BOOL duplicate = NO;
            NSMutableSet *seen = [NSMutableSet new];
            for (NSURLQueryItem *item in callback.queryItems) {
                if ([seen containsObject:item.name]) duplicate = YES;
                [seen addObject:item.name];
                if (item.value) query[item.name] = item.value;
            }
            BOOL schemeMatches = callback.scheme.length && [callback.scheme.lowercaseString isEqual:expected.scheme.lowercaseString];
            BOOL hostMatches = [(callback.host ?: @"") isEqual:(expected.host ?: @"")];
            BOOL expectedPathEmpty = !expected.path.length;
            BOOL pathIsRoot = [callback.path isEqual:@"/"];
            // The inherited authority callback has no registered path. Accept
            // its root-slash form too, while every other path stays exact. The
            // token exchange still uses the original registered redirect URI.
            BOOL pathMatches = [(callback.path ?: @"") isEqual:(expected.path ?: @"")] ||
                (expectedPathEmpty && expected.host.length > 0 && pathIsRoot);
            BOOL portMatches = [(callback.port ?: @0) isEqual:(expected.port ?: @0)];
            BOOL hasUserInfo = callback.user != nil || callback.password != nil;
            BOOL hasFragment = callback.fragment != nil;
            BOOL endpointMatches = callback && !hasUserInfo && !hasFragment &&
                schemeMatches && hostMatches && pathMatches && portMatches;
            BOOL stateMatches = self.authenticationState.length && [query[@"state"] isEqual:self.authenticationState];
            BOOL hasError = [seen containsObject:@"error"];
            BOOL hasCode = [seen containsObject:@"code"];
            // Provider strings are untrusted input. Only this fixed allowlist may
            // appear in diagnostics or an alert; never expose error_description.
            NSSet *knownErrors = [NSSet setWithObjects:@"access_denied", @"invalid_request", @"invalid_client",
                @"unauthorized_client", @"unsupported_response_type", @"invalid_scope", @"server_error", @"temporarily_unavailable", nil];
            NSString *providerError = hasError ? (query[@"error"] && [knownErrors containsObject:query[@"error"]] ? query[@"error"] : @"other") : @"none";
            NSString *category = @"verified";
            NSString *message = nil;
            MusaicFMSpotifyAuthenticationError validationCode = 0;
            if (!endpointMatches) {
                category = @"unexpected_callback";
                validationCode = MusaicFMSpotifyAuthenticationUnexpectedCallback;
                message = @"Spotify returned an unexpected sign-in address (Auth 3). Please try again.";
            } else if (duplicate) {
                category = @"duplicate_parameter";
                validationCode = MusaicFMSpotifyAuthenticationDuplicateParameter;
                message = @"Spotify returned an ambiguous sign-in response (Auth 4). Please try again.";
            } else if (!stateMatches) {
                category = @"state_mismatch";
                validationCode = MusaicFMSpotifyAuthenticationStateMismatch;
                message = @"Spotify’s response did not match this sign-in attempt (Auth 5). Please start sign-in again.";
            } else if (hasError && hasCode) {
                category = @"contradictory_response";
                validationCode = MusaicFMSpotifyAuthenticationContradictoryResponse;
                message = @"Spotify returned conflicting sign-in results (Auth 6). Please try again.";
            } else if (hasError) {
                if ([providerError isEqual:@"access_denied"]) {
                    category = @"access_denied";
                    validationCode = MusaicFMSpotifyAuthenticationAccessDenied;
                    message = @"Spotify sign-in was declined or cancelled (Auth 7). Try again and approve the requested access.";
                } else {
                    category = @"provider_error";
                    validationCode = MusaicFMSpotifyAuthenticationProviderError;
                    message = [providerError isEqual:@"other"]
                        ? @"Spotify reported a sign-in error (Auth 8). Please try again."
                        : [NSString stringWithFormat:@"Spotify reported a sign-in error: %@ (Auth 8). Please try again.", providerError];
                }
            } else if (![query[@"code"] length]) {
                category = @"missing_code";
                validationCode = MusaicFMSpotifyAuthenticationMissingCode;
                message = @"Spotify’s sign-in response was missing its authorization code (Auth 9). Please try again.";
            }
            static os_log_t authenticationLog;
            static dispatch_once_t onceToken;
            dispatch_once(&onceToken, ^{ authenticationLog = os_log_create("com.obrhoff.MusaicFM", "Authentication"); });
            os_log_with_type(authenticationLog, validationCode ? OS_LOG_TYPE_ERROR : OS_LOG_TYPE_INFO,
                "Spotify callback category=%{public}@ validationCode=%{public}ld scheme=%{public}d host=%{public}d path=%{public}d pathIsRoot=%{public}d expectedPathEmpty=%{public}d port=%{public}d hasUserInfo=%{public}d hasFragment=%{public}d endpoint=%{public}d state=%{public}d duplicate=%{public}d parameters=%{public}lu hasCode=%{public}d hasError=%{public}d oauthError=%{public}@",
                category, (long)validationCode, schemeMatches, hostMatches, pathMatches, pathIsRoot, expectedPathEmpty, portMatches, hasUserInfo,
                hasFragment, endpointMatches, stateMatches, duplicate, (unsigned long)callback.queryItems.count, hasCode, hasError, providerError);
            self.authenticationState = nil;
            if (validationCode) {
                self.authenticationInProgress = NO;
                [self updateView];
                [self showError:[NSError errorWithDomain:@"com.obrhoff.MusaicFM.Auth" code:validationCode
                    userInfo:@{NSLocalizedDescriptionKey: message}]];
                return;
            }
            [self.manager performSpotifyToken:query[@"code"] codeVerifier:verifier completionHandler:^{
                if (!self.authenticationInProgress || self.authenticationGeneration != attempt) return;
                self.authenticationInProgress = NO;
                self.preferences.mode = PreferencesModeSpotifyUser;
                [self updateView];
                [self.previewView fetchData];
            } andFailure:^(NSError *failure) {
                if (!weakSelf.authenticationInProgress || weakSelf.authenticationGeneration != attempt) return;
                weakSelf.authenticationInProgress = NO; [weakSelf updateView]; [weakSelf showError:failure];
            }];
        });
    }];
    self.authenticationSession.presentationContextProvider = self;
    if (![self.authenticationSession start]) {
        self.authenticationInProgress = NO;
        self.authenticationSession = nil; self.codeVerifier = nil; self.authenticationState = nil;
        [self updateView];
        [self showError:[NSError errorWithDomain:@"com.obrhoff.MusaicFM.Auth" code:2
            userInfo:@{NSLocalizedDescriptionKey: @"Could not open Spotify sign-in. Please try again."}]];
    }
}

- (IBAction)didSelectRadio:(NSButton*)sender
{
    if (self.savingSettings || self.authenticationInProgress) return;
    // Cancelling can synchronously redraw the popups from the previous settings.
    // Capture the user's selection before delivering those cancellation callbacks.
    PreferencesMode requestedMode = sender == self.appleMusicRadio ?
        (PreferencesMode)self.appleMusicSourcePopup.selectedItem.tag : (PreferencesMode)sender.tag;
    [self cancelAppleMusicWork];
    self.preferences.mode = requestedMode;
    [self updateView];
    if ([self isAppleMusicMode:self.preferences.mode]) {
        if (self.preferences.mode == PreferencesModeAppleMusicPlaylist) [self loadAppleMusicPlaylistsThenScan:YES];
        else [self beginAppleMusicScan];
    } else [self.previewView fetchData];
}

- (IBAction)didChangeRowSlider:(id)sender
{
    self.preferences.rows = self.rowSlider.integerValue;
    [self.previewView prepareLayout];
    [self updateView];
}

- (IBAction)didChangeDelaySlider:(id)sender
{
    self.preferences.delays = self.delaySlider.integerValue;
    [NSNotificationCenter.defaultCenter postNotificationName:MusaicFMPreferencesDidChangeNotification object:self.preferences
        userInfo:@{@"reload": @NO}];
    [self updateView];
}

- (IBAction)didSelectLastfmInterfal:(id)sender
{
    self.preferences.lastfmWeekly = self.lastFmWeeklyButton.indexOfSelectedItem;
    [self updateView];
    [self.previewView fetchData];
}


- (void)didChangeText
{
    self.preferences.lastfmUser = self.lastFmUserTextField.stringValue;
    self.preferences.lastfmWeekly = self.lastFmWeeklyButton.indexOfSelectedItem;
    self.preferences.lastfmTag = self.lastFmTagTextField.stringValue;
    [self updateView];
    [self.previewRefreshTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.previewRefreshTimer = [NSTimer scheduledTimerWithTimeInterval:0.5 repeats:NO block:^(NSTimer *timer) {
        [weakSelf.previewView fetchData];
    }];
}

- (void)rememberAndDisableControls:(NSView *)view {
    if ([view isKindOfClass:NSControl.class]) {
        NSControl *control = (NSControl *)view;
        [self.controlStates setObject:@(control.enabled) forKey:control];
        control.enabled = NO;
    }
    for (NSView *child in view.subviews) [self rememberAndDisableControls:child];
}

- (void)restoreControls {
    for (NSControl *control in self.controlStates) control.enabled = [[self.controlStates objectForKey:control] boolValue];
    self.controlStates = nil;
    [self updateView];
}

- (IBAction)dismissViewController:(NSButton *)doneButton {
    if (self.savingSettings || self.authenticationInProgress) return;
    [self.previewRefreshTimer invalidate];
    self.savingSettings = YES;
    NSUInteger generation = ++self.saveGeneration;
    self.controlStates = [NSMapTable strongToStrongObjectsMapTable];
    [self rememberAndDisableControls:self.window.contentView];
    [self updateView];
    __weak typeof(self) weakSelf = self;
    void (^finish)(NSArray *, NSError *) = ^(NSArray *artworks, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || !self.savingSettings || self.saveGeneration != generation) return;
        self.savingSettings = NO;
        if (!error) {
            self.preferences.artworks = artworks ?: @[];
            self.preferences.artworkSourceIdentifier = self.preferences.selectedSourceIdentifier;
            [self.preferences save:&error];
        }
        [self restoreControls];
        if (error) { [self showError:error]; return; }
        [NSDistributedNotificationCenter.defaultCenter postNotificationName:MusaicFMPreferencesDidChangeNotification object:nil];
        if (self.window.sheetParent) [self.window.sheetParent endSheet:self.window returnCode:NSModalResponseOK];
        else [self.window close];
    };
    // A validated cache for this source is enough for rows/delay changes, even offline.
    if (self.preferences.artworks.count && [self.preferences.artworkSourceIdentifier isEqual:self.preferences.selectedSourceIdentifier])
        finish(self.preferences.artworks, nil);
    else [self.previewView refreshArtworkWithCompletion:finish];
}

- (void)controlTextDidChange:(NSNotification*)obj
{
    [self didChangeText];
}

- (void)reloadSettings {
    [self cancelAppleMusicWork];
    [self.preferences reload];
    self.appleMusicPlaylistsLoaded = NO;
    [self updateView];
    [self.previewView fetchData];
}

- (void)credentialsDidChange:(NSNotification *)notification {
    if (NSThread.isMainThread) [self updateView];
    else dispatch_async(dispatch_get_main_queue(), ^{ [self updateView]; });
}

- (void)windowWillClose:(NSNotification *)notification {
    self.appleMusicWindowClosed = YES;
    [NSNotificationCenter.defaultCenter removeObserver:self];
    self.savingSettings = NO;
    self.saveGeneration += 1;
    [self cancelAppleMusicWork];
    [self.authenticationSession cancel];
    self.authenticationSession = nil;
    self.authenticationInProgress = NO;
    self.authenticationGeneration += 1;
    self.authenticationState = nil; self.codeVerifier = nil;
    [self.manager cancelAllRequests];
    [self.previewRefreshTimer invalidate];
    [self.previewView stopAnimation];
}

- (NSString*)windowNibName
{
    return @"PreferencesViewController";
}

- (NSArray*)radioButtons
{
    return @[ self.lastfmPlayedAlbumsRadio,
              self.lastFmTagRadio,
              self.spotifyPlayedAlbumsRadio,
              self.spotifyNewRadio,
              self.spotifyFavoriteSongsRadio,
              self.appleMusicRadio];
}

@end
