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
@optional
@property (atomic, copy, readonly) NSString *libraryIdentifier;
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
@property (nonatomic, strong) NSArray<NSControl *> *compatibilityControls;
@property (nonatomic, strong) NSButton *serviceLastfmButton;
@property (nonatomic, strong) NSButton *serviceSpotifyButton;
@property (nonatomic, strong) NSButton *serviceAppleMusicButton;
@property (nonatomic, strong) NSPopUpButton *serviceSourcePopup;
@property (nonatomic, strong) NSPopUpButton *musicSourceMenu;
@property (nonatomic, strong) NSView *activeServicePane;
@property (nonatomic, strong) NSView *lastfmDetailsPane;
@property (nonatomic, strong) NSView *spotifyDetailsPane;
@property (nonatomic, strong) NSView *appleMusicDetailsPane;
@property (nonatomic, strong) NSTextField *lastfmFieldLabel;
@property (nonatomic, strong) NSView *lastfmPeriodRow;
@property (nonatomic, strong) NSTextField *spotifyAccountLabel;
@property (nonatomic, strong) NSButton *sharedRefreshButton;
@property (nonatomic, strong) NSButton *sharedCancelButton;
@property (nonatomic, strong) NSTextField *sharedStatusLabel;
@property (nonatomic, strong) NSProgressIndicator *sharedProgress;
@property (nonatomic, strong) NSTextField *rowValueLabel;
@property (nonatomic, strong) NSTextField *artworkChangesMinimumField;
@property (nonatomic, strong) NSTextField *artworkChangesMaximumField;
@property (nonatomic, strong) NSStepper *artworkChangesMinimumStepper;
@property (nonatomic, strong) NSStepper *artworkChangesMaximumStepper;
@property (nonatomic) PreferencesMode lastLastfmMode;
@property (nonatomic) PreferencesMode lastSpotifyMode;
@property (nonatomic) PreferencesMode lastMusicMode;
@property (nonatomic) NSInteger displayedService;
@property (nonatomic) BOOL serviceRefreshing;
@property (nonatomic) NSUInteger serviceRefreshGeneration;
@property (nonatomic, strong) NSPopUpButton *artworkTransitionPopup;
@property (nonatomic, strong) NSWindow *transitionSheet;
@property (nonatomic, copy) NSArray<NSButton *> *transitionStyleButtons;
@property (nonatomic, strong) NSButton *transitionApplyButton;
@property (nonatomic, strong) NSButton *transitionCancelButton;
@property (nonatomic, strong) NSTimer *sourceSelectionTimer;
@property (nonatomic, copy) NSString *activeArtworkSource;
@property (nonatomic, strong) NSDate *appleMusicPlaylistsLoadedAt;
@property (nonatomic, copy) NSString *appleMusicPlaylistsLibraryID;
@property (nonatomic, strong) NSDate *appleMusicPlaylistsRetryAfter;
@property (nonatomic) BOOL appleMusicForceReload;





@end

@implementation PreferencesViewController

- (NSTextField *)label:(NSString *)text size:(CGFloat)size secondary:(BOOL)secondary {
    NSTextField *label = [NSTextField labelWithString:text];
    label.font = [NSFont systemFontOfSize:size];
    label.textColor = secondary ? NSColor.secondaryLabelColor : NSColor.labelColor;
    return label;
}

- (NSStackView *)stack:(NSArray<NSView *> *)views orientation:(NSUserInterfaceLayoutOrientation)orientation spacing:(CGFloat)spacing {
    NSStackView *stack = [NSStackView stackViewWithViews:views];
    stack.orientation = orientation; stack.spacing = spacing;
    stack.alignment = orientation == NSUserInterfaceLayoutOrientationVertical ? NSLayoutAttributeLeading : NSLayoutAttributeCenterY;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    return stack;
}

- (NSImage *)serviceImage:(NSString *)asset {
    NSImage *image = [[[NSBundle current] imageForResource:asset] copy];
    if (!image) image = [[NSImage imageWithSystemSymbolName:@"music.note" accessibilityDescription:asset] copy];
    image.size = NSMakeSize(22, 22);
    image.template = NO;
    return image;
}

- (NSButton *)serviceButton:(NSString *)name image:(NSImage *)image tag:(NSInteger)tag {
    NSButton *button = [NSButton buttonWithTitle:name target:self action:@selector(didSelectService:)];
    [button setButtonType:NSButtonTypePushOnPushOff];
    button.bezelStyle = NSBezelStyleRounded;
    button.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    button.image = image; button.imagePosition = NSImageLeft;
    button.imageHugsTitle = YES;
    button.wantsLayer = YES; button.layer.cornerRadius = 8;
    button.imageScaling = NSImageScaleProportionallyDown;
    button.tag = tag; button.accessibilityLabel = name;
    [button.heightAnchor constraintEqualToConstant:42].active = YES;
    return button;
}

- (void)pin:(NSView *)child inside:(NSView *)parent {
    child.translatesAutoresizingMaskIntoConstraints = NO;
    [parent addSubview:child];
    [NSLayoutConstraint activateConstraints:@[[child.leadingAnchor constraintEqualToAnchor:parent.leadingAnchor],
        [child.trailingAnchor constraintEqualToAnchor:parent.trailingAnchor], [child.topAnchor constraintEqualToAnchor:parent.topAnchor],
        [child.bottomAnchor constraintLessThanOrEqualToAnchor:parent.bottomAnchor]]];
}

- (NSTextField *)rangeField:(NSString *)name {
    NSTextField *field = [NSTextField textFieldWithString:@""];
    NSNumberFormatter *formatter = [NSNumberFormatter new];
    formatter.numberStyle = NSNumberFormatterDecimalStyle; formatter.allowsFloats = NO;
    formatter.minimum = @1; formatter.maximum = @50; formatter.usesGroupingSeparator = NO;
    field.formatter = formatter; field.alignment = NSTextAlignmentCenter;
    field.delegate = self; field.target = self; field.action = @selector(artworkChangesChanged:);
    field.accessibilityLabel = name;
    [field.widthAnchor constraintEqualToConstant:38].active = YES;
    return field;
}

- (NSStepper *)rangeStepper:(NSString *)name {
    NSStepper *stepper = [NSStepper new];
    stepper.minValue = 1; stepper.maxValue = 50; stepper.increment = 1;
    stepper.target = self; stepper.action = @selector(artworkChangesChanged:);
    stepper.accessibilityLabel = name;
    return stepper;
}

- (void)loadWindow {
    if (self.isWindowLoaded) return;
    self.preferences = [Preferences preferences];
    [self.preferences validate];
    self.lastLastfmMode = self.preferences.mode <= PreferencesModeTag ? self.preferences.mode : PreferencesModeLastFmUser;
    self.lastSpotifyMode = self.preferences.mode >= PreferencesModeSpotifyUser && self.preferences.mode <= PreferencesModeSpotifyLikedSongs ? self.preferences.mode : PreferencesModeSpotifyUser;
    self.lastMusicMode = [self isAppleMusicMode:self.preferences.mode] ? self.preferences.mode : PreferencesModeAppleMusicLibrary;
    self.displayedService = NSNotFound;
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 1000, 730)
        styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
        backing:NSBackingStoreBuffered defer:NO];
    window.title = @"MusaicFM Settings"; window.contentMinSize = NSMakeSize(920, 700);
    self.window = window;
    NSView *root = [NSView new]; window.contentView = root; self.contentView = root;
    NSTextField *title = [self label:@"MusaicFM" size:22 secondary:NO];
    title.font = [NSFont systemFontOfSize:22 weight:NSFontWeightSemibold]; self.titleLabel = title;
    NSTextField *subtitle = [self label:@"Screensaver settings" size:12 secondary:YES]; self.descriptionLabel = subtitle;
    NSStackView *heading = [self stack:@[title, subtitle] orientation:NSUserInterfaceLayoutOrientationVertical spacing:2];
    [root addSubview:heading];
    // Use complete service glyphs; horizontal wordmarks must never be cropped into icons.
    NSImage *lastfm = [self serviceImage:@"lastfm-symbol"];
    NSImage *spotify = [self serviceImage:@"spotify-symbol"];
    NSURL *musicURL = [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:@"com.apple.Music"];
    NSImage *music = musicURL ? [[NSWorkspace.sharedWorkspace iconForFile:musicURL.path] copy] : nil;
    if (!music) music = [NSImage imageWithSystemSymbolName:@"music.note" accessibilityDescription:@"Apple Music"];
    music.size = NSMakeSize(22, 22);
    self.serviceLastfmButton = [self serviceButton:@"Last.fm" image:lastfm tag:0];
    self.serviceSpotifyButton = [self serviceButton:@"Spotify" image:spotify tag:2];
    self.serviceAppleMusicButton = [self serviceButton:@"Apple Music" image:music tag:6];
    NSStackView *services = [self stack:@[self.serviceLastfmButton, self.serviceSpotifyButton, self.serviceAppleMusicButton]
        orientation:NSUserInterfaceLayoutOrientationHorizontal spacing:8];
    services.distribution = NSStackViewDistributionFillEqually;
    [root addSubview:services];
    NSView *workspace = [NSView new]; workspace.translatesAutoresizingMaskIntoConstraints = NO;
    [root addSubview:workspace]; self.containerView = workspace;
    NSTextField *previewCaption = [self label:@"Preview" size:11 secondary:YES];
    previewCaption.translatesAutoresizingMaskIntoConstraints = NO; [workspace addSubview:previewCaption];
    NSView *preview = [NSView new]; preview.translatesAutoresizingMaskIntoConstraints = NO;
    preview.wantsLayer = YES; preview.layer.cornerRadius = 12; preview.layer.masksToBounds = YES;
    preview.layer.backgroundColor = NSColor.blackColor.CGColor;
    [workspace addSubview:preview]; self.previewContainer = preview;
    self.serviceSourcePopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.serviceSourcePopup.target = self; self.serviceSourcePopup.action = @selector(serviceSourceChanged:);
    self.serviceSourcePopup.accessibilityLabel = @"Artwork source";
    self.activeServicePane = [NSView new];
    [self.activeServicePane.heightAnchor constraintEqualToConstant:118].active = YES;
    self.sharedRefreshButton = [NSButton buttonWithTitle:@"Refresh Artwork" target:self action:@selector(refreshSelectedService:)];
    self.sharedCancelButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelSelectedService:)];
    NSStackView *refreshActions = [self stack:@[self.sharedRefreshButton, self.sharedCancelButton]
        orientation:NSUserInterfaceLayoutOrientationHorizontal spacing:8];
    self.sharedProgress = [NSProgressIndicator new]; self.sharedProgress.style = NSProgressIndicatorStyleBar;
    self.sharedProgress.indeterminate = YES;
    [self.sharedProgress.heightAnchor constraintEqualToConstant:6].active = YES;
    self.sharedStatusLabel = [NSTextField wrappingLabelWithString:@"Choose a source to load your album artwork."];
    self.sharedStatusLabel.font = [NSFont systemFontOfSize:11]; self.sharedStatusLabel.textColor = NSColor.secondaryLabelColor;
    self.sharedStatusLabel.maximumNumberOfLines = 3; self.sharedStatusLabel.preferredMaxLayoutWidth = 300;
    [self.sharedStatusLabel.heightAnchor constraintEqualToConstant:40].active = YES;
    self.lastfmDetailsPane = [NSView new]; self.spotifyDetailsPane = [NSView new]; self.appleMusicDetailsPane = [NSView new];
    [self pin:self.lastfmDetailsPane inside:self.activeServicePane];
    [self pin:self.spotifyDetailsPane inside:self.activeServicePane];
    [self pin:self.appleMusicDetailsPane inside:self.activeServicePane];
    self.lastfmFieldLabel = [self label:@"Username" size:11 secondary:YES];
    NSTextField *username = [NSTextField textFieldWithString:self.preferences.lastfmUser ?: @""]; self.lastFmUserTextField = username;
    username.placeholderString = @"Last.fm username"; username.accessibilityLabel = @"Last.fm username"; username.delegate = self;
    NSTextField *tag = [NSTextField textFieldWithString:self.preferences.lastfmTag ?: @""]; self.lastFmTagTextField = tag;
    tag.placeholderString = @"e.g. jazz"; tag.accessibilityLabel = @"Last.fm tag"; tag.delegate = self;
    NSPopUpButton *period = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO]; self.lastFmWeeklyButton = period;
    [period addItemsWithTitles:@[@"All time", @"Last 7 days", @"Last month", @"Last 3 months", @"Last 6 months", @"Last year"]];
    period.target = self; period.action = @selector(didSelectLastfmInterfal:);
    NSTextField *periodLabel = [self label:@"Period" size:11 secondary:YES]; self.lastFMPeriodLabel = periodLabel;
    self.lastfmPeriodRow = [self stack:@[periodLabel, period] orientation:NSUserInterfaceLayoutOrientationHorizontal spacing:8];
    self.lastfmAPIKeyButton = [NSButton buttonWithTitle:@"API Key…" target:self action:@selector(changeLastfmAPIKey:)];
    NSStackView *lastfmForm = [self stack:@[self.lastfmFieldLabel, username, tag, self.lastfmPeriodRow, self.lastfmAPIKeyButton]
        orientation:NSUserInterfaceLayoutOrientationVertical spacing:6];
    lastfmForm.detachesHiddenViews = YES; [self pin:lastfmForm inside:self.lastfmDetailsPane];
    for (NSView *view in @[username, tag, self.lastfmPeriodRow]) [view.widthAnchor constraintEqualToConstant:300].active = YES;
    self.spotifyAccountLabel = [self label:@"Not connected" size:12 secondary:NO];
    NSButton *signIn = [NSButton buttonWithTitle:@"Connect Spotify" target:self action:@selector(loginSpotify:)]; self.spotifySignIn = signIn;
    NSTextField *spotifyHelp = [NSTextField wrappingLabelWithString:@"Your saved albums, liked songs, or new releases."];
    spotifyHelp.font = [NSFont systemFontOfSize:11]; spotifyHelp.textColor = NSColor.secondaryLabelColor;
    spotifyHelp.preferredMaxLayoutWidth = 300; spotifyHelp.maximumNumberOfLines = 2;
    [self pin:[self stack:@[self.spotifyAccountLabel, signIn, spotifyHelp] orientation:NSUserInterfaceLayoutOrientationVertical spacing:8]
        inside:self.spotifyDetailsPane];
    NSMutableArray *compatibility = [NSMutableArray new];
    for (NSUInteger mode = 0; mode < 5; mode++) {
        NSButton *radio = [NSButton radioButtonWithTitle:@"" target:self action:@selector(didSelectRadio:)];
        radio.tag = mode; [compatibility addObject:radio];
    }
    self.compatibilityControls = compatibility;
    self.lastfmPlayedAlbumsRadio = compatibility[0]; self.lastFmTagRadio = compatibility[1];
    self.spotifyPlayedAlbumsRadio = compatibility[2]; self.spotifyNewRadio = compatibility[3]; self.spotifyFavoriteSongsRadio = compatibility[4];
    [self configureAppleMusicControls];
    NSTextField *animationHeading = [self label:@"Animation" size:13 secondary:NO];
    animationHeading.font = [NSFont systemFontOfSize:13 weight:NSFontWeightSemibold];
    NSTextField *rowsLabel = [self label:@"Rows" size:12 secondary:NO]; self.rowLabel = rowsLabel;
    NSSlider *rows = [NSSlider sliderWithValue:self.preferences.rows minValue:2 maxValue:8 target:self action:@selector(didChangeRowSlider:)]; self.rowSlider = rows;
    rows.numberOfTickMarks = 7; rows.allowsTickMarkValuesOnly = YES;
    self.rowValueLabel = [self label:@(self.preferences.rows).stringValue size:11 secondary:YES];
    NSTextField *intervalLabel = [self label:@"Interval" size:12 secondary:NO]; self.delayLabel = intervalLabel;
    NSSlider *delay = [NSSlider sliderWithValue:self.preferences.delays minValue:1 maxValue:6 target:self action:@selector(didChangeDelaySlider:)]; self.delaySlider = delay;
    delay.numberOfTickMarks = 6; delay.allowsTickMarkValuesOnly = YES;
    NSTextField *intervalValue = [self label:@"5 s" size:11 secondary:YES]; self.delayDescriptionLabel = intervalValue;
    [rowsLabel.widthAnchor constraintEqualToConstant:60].active = YES; [intervalLabel.widthAnchor constraintEqualToConstant:60].active = YES;
    [self.rowValueLabel.widthAnchor constraintEqualToConstant:35].active = YES; [intervalValue.widthAnchor constraintEqualToConstant:35].active = YES;
    NSStackView *rowLine = [self stack:@[rowsLabel, rows, self.rowValueLabel] orientation:NSUserInterfaceLayoutOrientationHorizontal spacing:8];
    NSStackView *intervalLine = [self stack:@[intervalLabel, delay, intervalValue] orientation:NSUserInterfaceLayoutOrientationHorizontal spacing:8];
    self.artworkChangesMinimumField = [self rangeField:@"Minimum artwork changes per interval"];
    self.artworkChangesMaximumField = [self rangeField:@"Maximum artwork changes per interval"];
    self.artworkChangesMinimumStepper = [self rangeStepper:@"Increase minimum artwork changes"];
    self.artworkChangesMaximumStepper = [self rangeStepper:@"Increase maximum artwork changes"];
    NSTextField *changesLabel = [self label:@"Changes" size:12 secondary:NO]; [changesLabel.widthAnchor constraintEqualToConstant:60].active = YES;
    NSStackView *changesLine = [self stack:@[changesLabel, self.artworkChangesMinimumField, self.artworkChangesMinimumStepper,
        [self label:@"to" size:11 secondary:YES], self.artworkChangesMaximumField, self.artworkChangesMaximumStepper, [NSView new]]
        orientation:NSUserInterfaceLayoutOrientationHorizontal spacing:6];
    NSBox *divider = [NSBox new]; divider.boxType = NSBoxSeparator;
    NSTextField *styleLabel = [self label:@"Style" size:12 secondary:NO];
    [styleLabel.widthAnchor constraintEqualToConstant:60].active = YES;
    self.artworkTransitionPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.artworkTransitionPopup.target = self; self.artworkTransitionPopup.action = @selector(artworkTransitionChanged:);
    self.artworkTransitionPopup.accessibilityLabel = @"Artwork transition animations";
    NSStackView *transitionLine = [self stack:@[styleLabel, self.artworkTransitionPopup]
        orientation:NSUserInterfaceLayoutOrientationHorizontal spacing:8];
    NSStackView *inspector = [self stack:@[[self label:@"Artwork source" size:11 secondary:YES], self.serviceSourcePopup,
        self.activeServicePane, refreshActions, self.sharedProgress, self.sharedStatusLabel, divider, animationHeading,
        rowLine, intervalLine, changesLine, transitionLine] orientation:NSUserInterfaceLayoutOrientationVertical spacing:8];
    inspector.detachesHiddenViews = NO;
    [workspace addSubview:inspector];
    for (NSView *view in @[self.serviceSourcePopup, self.activeServicePane, self.sharedProgress, self.sharedStatusLabel, divider, rowLine, intervalLine, changesLine, transitionLine]) {
        view.translatesAutoresizingMaskIntoConstraints = NO;
        [view.widthAnchor constraintEqualToConstant:300].active = YES;
    }
    [inspector.widthAnchor constraintEqualToConstant:300].active = YES;
    [inspector setCustomSpacing:14 afterView:self.sharedStatusLabel];
    NSButton *save = [NSButton buttonWithTitle:@"Save Settings" target:self action:@selector(dismissViewController:)]; self.doneButton = save;
    save.keyEquivalent = @"\r"; save.bezelStyle = NSBezelStyleRounded;
    save.translatesAutoresizingMaskIntoConstraints = NO; [root addSubview:save];
    NSTextField *footer = [self label:@"Save to apply your choices to the screensaver." size:11 secondary:YES];
    footer.translatesAutoresizingMaskIntoConstraints = NO; [root addSubview:footer];
    [NSLayoutConstraint activateConstraints:@[
        [heading.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:24], [heading.topAnchor constraintEqualToAnchor:root.topAnchor constant:22],
        [services.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:24], [services.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-24],
        [services.topAnchor constraintEqualToAnchor:heading.bottomAnchor constant:18],
        [workspace.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:24], [workspace.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-24],
        [workspace.topAnchor constraintEqualToAnchor:services.bottomAnchor constant:20], [workspace.bottomAnchor constraintEqualToAnchor:save.topAnchor constant:-20],
        [inspector.topAnchor constraintEqualToAnchor:workspace.topAnchor], [inspector.trailingAnchor constraintEqualToAnchor:workspace.trailingAnchor],
        [inspector.bottomAnchor constraintLessThanOrEqualToAnchor:workspace.bottomAnchor],
        [previewCaption.leadingAnchor constraintEqualToAnchor:workspace.leadingAnchor], [previewCaption.topAnchor constraintEqualToAnchor:workspace.topAnchor],
        [preview.leadingAnchor constraintEqualToAnchor:workspace.leadingAnchor], [preview.trailingAnchor constraintEqualToAnchor:inspector.leadingAnchor constant:-28],
        [preview.topAnchor constraintEqualToAnchor:previewCaption.bottomAnchor constant:8], [preview.bottomAnchor constraintEqualToAnchor:workspace.bottomAnchor],
        [save.trailingAnchor constraintEqualToAnchor:root.trailingAnchor constant:-24], [save.bottomAnchor constraintEqualToAnchor:root.bottomAnchor constant:-20],
        [footer.leadingAnchor constraintEqualToAnchor:root.leadingAnchor constant:24], [footer.centerYAnchor constraintEqualToAnchor:save.centerYAnchor]
    ]];
    [self configure];
}

- (void)configure {
    self.window.delegate = self; self.manager = [Manager new];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(credentialsDidChange:)
        name:MusaicFMSpotifyCredentialsDidChangeNotification object:self.preferences];
    self.previewView = [[MusaicFMView alloc] initWithFrame:self.previewContainer.bounds isPreview:YES];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(appleMusicProgressChanged:)
        name:MusaicFMArtworkRefreshProgressNotification object:self.previewView];
    self.previewView.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    [self.previewContainer addSubview:self.previewView];
    // The embedded renderer has already begun its cache-preferred initial load.
    // Observe it rather than issuing a second metadata request from the controller.
    if (self.previewView.artworkRefreshInProgress) {
        self.activeArtworkSource = self.previewView.artworkRefreshSourceIdentifier;
        self.serviceRefreshing = ![self isAppleMusicMode:self.preferences.mode];
        self.appleMusicScanning = [self isAppleMusicMode:self.preferences.mode];
        self.sharedProgress.indeterminate = YES;
        self.sharedStatusLabel.stringValue = @"Refreshing album artwork…";
    } else [self displayAvailableArtworkRespectingCooldown:YES];
    [self updateView];
}

- (NSInteger)serviceForMode:(PreferencesMode)mode {
    if ([self isAppleMusicMode:mode]) return 6;
    return mode >= PreferencesModeSpotifyUser && mode <= PreferencesModeSpotifyLikedSongs ? 2 : 0;
}

- (void)updateView {
    NSInteger service = [self serviceForMode:self.preferences.mode];
    if (service == 0) self.lastLastfmMode = self.preferences.mode;
    else if (service == 2) self.lastSpotifyMode = self.preferences.mode;
    else self.lastMusicMode = self.preferences.mode;
    [self rebuildServiceSources:service];
    self.appleMusicSourcePopup = service == 6 ? self.serviceSourcePopup : self.musicSourceMenu;
    [self.musicSourceMenu selectItemWithTag:self.lastMusicMode];
    self.appleMusicRadio.tag = self.lastMusicMode;
    self.serviceLastfmButton.state = service == 0 ? NSControlStateValueOn : NSControlStateValueOff;
    self.serviceSpotifyButton.state = service == 2 ? NSControlStateValueOn : NSControlStateValueOff;
    self.serviceAppleMusicButton.state = service == 6 ? NSControlStateValueOn : NSControlStateValueOff;
    for (NSButton *button in @[self.serviceLastfmButton, self.serviceSpotifyButton, self.serviceAppleMusicButton]) {
        button.layer.borderWidth = button.state == NSControlStateValueOn ? 1.5 : 0;
        button.layer.borderColor = NSColor.controlAccentColor.CGColor;
    }
    for (NSButton *button in self.compatibilityControls) button.state = button.tag == self.preferences.mode ? NSControlStateValueOn : NSControlStateValueOff;
    BOOL locked = self.savingSettings || self.authenticationInProgress;
    for (NSButton *button in @[self.serviceLastfmButton, self.serviceSpotifyButton, self.serviceAppleMusicButton]) button.enabled = !locked;
    for (NSControl *control in self.compatibilityControls) control.enabled = !locked;
    for (NSButton *button in @[self.spotifyPlayedAlbumsRadio, self.spotifyNewRadio, self.spotifyFavoriteSongsRadio]) button.enabled = self.preferences.spotifyToken.length && !locked;
    self.rowSlider.integerValue = self.preferences.rows;
    self.delaySlider.integerValue = self.preferences.delays;
    self.rowValueLabel.stringValue = @(self.preferences.rows).stringValue;
    self.delayDescriptionLabel.stringValue = [NSString stringWithFormat:@"%ld s", (long)self.preferences.delays];
    self.artworkChangesMinimumField.integerValue = self.preferences.artworkChangesMinimum;
    self.artworkChangesMaximumField.integerValue = self.preferences.artworkChangesMaximum;
    self.artworkChangesMinimumStepper.integerValue = self.preferences.artworkChangesMinimum;
    self.artworkChangesMaximumStepper.integerValue = self.preferences.artworkChangesMaximum;
    [self updateArtworkTransitionMenu];
    self.lastFmUserTextField.stringValue = self.preferences.lastfmUser ?: @"";
    self.lastFmTagTextField.stringValue = self.preferences.lastfmTag ?: @"";
    self.lastFmUserTextField.hidden = self.preferences.mode == PreferencesModeTag;
    self.lastFmTagTextField.hidden = self.preferences.mode != PreferencesModeTag;
    self.lastfmFieldLabel.stringValue = self.preferences.mode == PreferencesModeTag ? @"Tag" : @"Username";
    self.lastfmPeriodRow.hidden = self.preferences.mode == PreferencesModeTag;
    [self.lastFmWeeklyButton selectItemAtIndex:self.preferences.lastfmWeekly];
    self.spotifyAccountLabel.stringValue = self.preferences.spotifyToken.length ? @"Spotify is connected" : @"Spotify is not connected";
    self.spotifySignIn.title = self.preferences.spotifyToken.length ? @"Disconnect" : @"Connect Spotify";
    self.spotifySignIn.hidden = !self.preferences.spotifyToken.length;
    self.spotifySignIn.enabled = !locked;
    self.lastfmAPIKeyButton.enabled = !locked;
    self.serviceSourcePopup.enabled = !locked;
    NSView *selectedPane = service == 0 ? self.lastfmDetailsPane : service == 2 ? self.spotifyDetailsPane : self.appleMusicDetailsPane;
    for (NSView *pane in @[self.lastfmDetailsPane, self.spotifyDetailsPane, self.appleMusicDetailsPane]) pane.hidden = pane != selectedPane;
    if (self.displayedService != service) {
        self.displayedService = service;
        if (!NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion && self.window.isVisible) {
            selectedPane.alphaValue = 0;
            [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) { context.duration = 0.12; selectedPane.animator.alphaValue = 1; } completionHandler:nil];
        } else selectedPane.alphaValue = 1;
    }
    [self updateAppleMusicControls];
    BOOL busy = [self artworkWorkIsBusy];
    BOOL spotifyNeedsConnection = service == 2 && !self.preferences.spotifyToken.length;
    self.doneButton.title = self.savingSettings ? @"Saving…" : @"Save Settings";
    self.doneButton.enabled = !locked && !busy && !spotifyNeedsConnection;
    self.sharedRefreshButton.title = spotifyNeedsConnection ? @"Connect Spotify" : service == 6 && !self.preferences.appleMusicLibraryID.length ? @"Connect Music" : @"Refresh Artwork";
    self.sharedRefreshButton.enabled = !locked && !busy;
    self.sharedCancelButton.enabled = !self.authenticationInProgress && busy;
    self.sharedProgress.hidden = !busy;
    if (busy && self.sharedProgress.indeterminate) [self.sharedProgress startAnimation:nil]; else [self.sharedProgress stopAnimation:nil];
}

- (void)rebuildServiceSources:(NSInteger)service {
    NSArray *tags = service == 0 ? @[@0, @1] : service == 2 ? @[@2, @3, @4] : @[@6, @7, @8, @9, @10, @11];
    NSArray *titles = service == 0 ? @[@"Top albums", @"Albums by tag"] : service == 2 ? @[@"Saved albums", @"New releases", @"Liked songs"] :
        @[@"All albums", @"Favourite albums", @"Favourite songs", @"Playlist", @"Recently added", @"Recently played"];
    BOOL rebuild = self.serviceSourcePopup.numberOfItems != tags.count;
    if (!rebuild) for (NSUInteger index = 0; index < tags.count; index++) if (self.serviceSourcePopup.itemArray[index].tag != [tags[index] integerValue]) { rebuild = YES; break; }
    if (rebuild) {
        [self.serviceSourcePopup removeAllItems];
        for (NSUInteger index = 0; index < tags.count; index++) { [self.serviceSourcePopup addItemWithTitle:titles[index]]; self.serviceSourcePopup.lastItem.tag = [tags[index] integerValue]; }
    }
    [self.serviceSourcePopup selectItemWithTag:self.preferences.mode];
}

- (BOOL)isAppleMusicMode:(PreferencesMode)mode {
    return mode >= PreferencesModeAppleMusicLibrary && mode <= PreferencesModeAppleMusicRecentlyPlayed;
}

- (void)configureAppleMusicControls {
    self.appleMusicWindowClosed = NO; self.appleMusicPlaylists = @[];
    self.appleMusicRadio = self.serviceAppleMusicButton;
    self.musicSourceMenu = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (NSString *title in @[@"All albums", @"Favourite albums", @"Favourite songs", @"Playlist", @"Recently added", @"Recently played"])
        [self.musicSourceMenu addItemWithTitle:title];
    [self.musicSourceMenu.itemArray enumerateObjectsUsingBlock:^(NSMenuItem *item, NSUInteger index, BOOL *stop) { item.tag = 6 + index; }];
    self.appleMusicSourcePopup = self.musicSourceMenu;
    self.appleMusicPlaylistPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    self.appleMusicPlaylistPopup.target = self; self.appleMusicPlaylistPopup.action = @selector(appleMusicPlaylistChanged:);
    self.appleMusicPlaylistPopup.accessibilityLabel = @"Apple Music playlist";
    self.appleMusicPlaylistPopup.menu.autoenablesItems = NO;
    [self rebuildAppleMusicPlaylistMenu];
    self.appleMusicLimitPopup = [[NSPopUpButton alloc] initWithFrame:NSZeroRect pullsDown:NO];
    for (NSNumber *limit in @[@100, @250, @500, @1000, @5000]) { [self.appleMusicLimitPopup addItemWithTitle:limit.stringValue]; self.appleMusicLimitPopup.lastItem.tag = limit.integerValue; }
    self.appleMusicLimitPopup.target = self; self.appleMusicLimitPopup.action = @selector(appleMusicLimitChanged:);
    self.appleMusicLimitPopup.accessibilityLabel = @"Maximum Apple Music albums";
    self.appleMusicRefreshButton = self.sharedRefreshButton; self.appleMusicCancelButton = self.sharedCancelButton;
    self.appleMusicProgress = self.sharedProgress; self.appleMusicStatusLabel = self.sharedStatusLabel;
    NSStackView *limits = [self stack:@[[self label:@"Album limit" size:11 secondary:YES], self.appleMusicLimitPopup]
        orientation:NSUserInterfaceLayoutOrientationHorizontal spacing:8];
    NSTextField *help = [NSTextField wrappingLabelWithString:@"Artwork is read from the Music app on this Mac."];
    help.font = [NSFont systemFontOfSize:11]; help.textColor = NSColor.secondaryLabelColor; help.preferredMaxLayoutWidth = 300;
    [self pin:[self stack:@[self.appleMusicPlaylistPopup, limits, help] orientation:NSUserInterfaceLayoutOrientationVertical spacing:8]
        inside:self.appleMusicDetailsPane];
    [self.appleMusicPlaylistPopup.widthAnchor constraintEqualToConstant:300].active = YES;
}

- (void)updateAppleMusicControls {
    BOOL selected = [self isAppleMusicMode:self.preferences.mode];
    BOOL locked = self.savingSettings || self.authenticationInProgress;
    self.musicSourceMenu.enabled = !locked;
    self.appleMusicPlaylistPopup.hidden = !selected || self.preferences.mode != PreferencesModeAppleMusicPlaylist;
    self.appleMusicPlaylistPopup.enabled = selected && self.preferences.mode == PreferencesModeAppleMusicPlaylist &&
        !locked && !self.appleMusicConnecting && self.appleMusicPlaylistsLoaded;
    if (![self.appleMusicLimitPopup.menu itemWithTag:self.preferences.appleMusicLimit]) {
        [self.appleMusicLimitPopup addItemWithTitle:@(self.preferences.appleMusicLimit).stringValue]; self.appleMusicLimitPopup.lastItem.tag = self.preferences.appleMusicLimit;
    }
    [self.appleMusicLimitPopup selectItemWithTag:self.preferences.appleMusicLimit];
    self.appleMusicLimitPopup.enabled = !locked;
}

- (void)didSelectService:(NSButton *)sender {
    if (self.savingSettings || self.authenticationInProgress) return;
    PreferencesMode mode = sender == self.serviceLastfmButton ? self.lastLastfmMode :
        sender == self.serviceSpotifyButton ? self.lastSpotifyMode : self.lastMusicMode;
    [self applyRequestedMode:mode];
}

- (void)serviceSourceChanged:(id)sender {
    if (self.savingSettings || self.authenticationInProgress) return;
    PreferencesMode mode = (PreferencesMode)self.serviceSourcePopup.selectedItem.tag;
    [self applyRequestedMode:mode];
}

- (BOOL)artworkWorkIsBusy {
    return self.serviceRefreshing || self.appleMusicConnecting || self.appleMusicScanning || self.previewView.artworkRefreshInProgress;
}

- (NSString *)savedArtworkStatusForSource:(NSString *)source {
    NSDate *updated = [self.preferences artworkLastSuccessForSourceIdentifier:source];
    NSInteger minutes = MAX(0, (NSInteger)(-updated.timeIntervalSinceNow / 60));
    return minutes < 1 ? @"Saved artwork · updated just now" :
        [NSString stringWithFormat:@"Saved artwork · updated %ld min ago", (long)minutes];
}

// Nil denotes a cold cache; a successful empty result is deliberately reusable.
- (BOOL)displayAvailableArtworkRespectingCooldown:(BOOL)respectCooldown {
    NSString *source = self.preferences.selectedSourceIdentifier;
    NSArray *fresh = [self.preferences freshArtworkForSourceIdentifier:source now:NSDate.date];
    if (fresh) {
        self.preferences.artworks = fresh;
        self.preferences.artworkSourceIdentifier = source;
        [self.previewView displayCachedArtwork:fresh];
        self.activeArtworkSource = nil;
        self.sharedStatusLabel.stringValue = [self savedArtworkStatusForSource:source];
        [self updateView];
        return YES;
    }
    NSArray *cached = [self.preferences cachedArtworkForSourceIdentifier:source];
    if (cached) {
        self.preferences.artworks = cached;
        self.preferences.artworkSourceIdentifier = source;
        [self.previewView displayCachedArtwork:cached];
    }
    NSDate *retry = respectCooldown ? [self.preferences retryAfterForSourceIdentifier:source now:NSDate.date] : nil;
    if (retry) {
        self.activeArtworkSource = nil;
        self.sharedStatusLabel.stringValue = @"The last refresh failed. Try Refresh Artwork again, or wait a minute.";
        [self updateView];
        return YES;
    }
    return NO;
}

- (void)scheduleSelectedSource {
    if (self.appleMusicWindowClosed || [self displayAvailableArtworkRespectingCooldown:YES]) return;
    NSString *source = [self.preferences.selectedSourceIdentifier copy];
    self.activeArtworkSource = source;
    self.sharedStatusLabel.stringValue = @"Preparing artwork…";
    [self.sourceSelectionTimer invalidate];
    __weak typeof(self) weakSelf = self;
    self.sourceSelectionTimer = [NSTimer scheduledTimerWithTimeInterval:0.3 repeats:NO block:^(NSTimer *timer) {
        typeof(self) self = weakSelf;
        if (!self || self.appleMusicWindowClosed || self.sourceSelectionTimer != timer ||
            ![source isEqual:self.preferences.selectedSourceIdentifier]) return;
        self.sourceSelectionTimer = nil;
        if ([self displayAvailableArtworkRespectingCooldown:YES]) return;
        if (self.preferences.mode == PreferencesModeAppleMusicPlaylist) [self loadAppleMusicPlaylistsThenScan:YES];
        else [self beginServiceRefresh];
    }];
    [self updateView];
}

- (void)applyRequestedMode:(PreferencesMode)mode {
    NSString *source = self.preferences.selectedSourceIdentifier;
    if (mode == self.preferences.mode && (self.appleMusicConnecting || [self.activeArtworkSource isEqual:source]) &&
        ([self artworkWorkIsBusy] || self.sourceSelectionTimer.valid)) { [self updateView]; return; }
    [self cancelAppleMusicWork];
    self.preferences.mode = mode;
    [self updateView];
    [self scheduleSelectedSource];
}

- (void)beginServiceRefresh { [self beginServiceRefreshForcingReload:NO]; }

- (void)beginServiceRefreshForcingReload:(BOOL)force {
    if (self.appleMusicWindowClosed) return;
    if ([self isAppleMusicMode:self.preferences.mode]) { [self beginAppleMusicScanForcingReload:force]; return; }
    NSInteger service = [self serviceForMode:self.preferences.mode];
    if (service == 2 && !self.preferences.spotifyToken.length) {
        self.activeArtworkSource = nil;
        self.sharedStatusLabel.stringValue = @"Connect Spotify to load your album artwork.";
        [self updateView]; return;
    }
    NSUInteger generation = ++self.serviceRefreshGeneration;
    NSString *source = self.preferences.selectedSourceIdentifier;
    self.activeArtworkSource = source;
    self.serviceRefreshing = YES;
    self.sharedProgress.indeterminate = YES;
    self.sharedStatusLabel.stringValue = @"Refreshing album artwork…";
    [self updateView];
    __weak typeof(self) weakSelf = self;
    [self.previewView refreshArtworkWithCompletion:^(NSArray *artworks, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || self.appleMusicWindowClosed || self.serviceRefreshGeneration != generation ||
            ![source isEqual:self.preferences.selectedSourceIdentifier]) return;
        self.activeArtworkSource = nil;
        self.serviceRefreshing = NO;
        if (error) self.sharedStatusLabel.stringValue = error.code == NSURLErrorCancelled ?
            @"Refresh cancelled. Saved artwork is unchanged." : error.localizedDescription;
        else self.sharedStatusLabel.stringValue = artworks.count ?
            [NSString stringWithFormat:@"%lu albums ready.", (unsigned long)artworks.count] : @"No album artwork was found for this source.";
        [self updateView];
    } forceReload:force];
}

- (void)refreshSelectedService:(id)sender {
    if (self.savingSettings || self.authenticationInProgress || [self artworkWorkIsBusy]) return;
    if ([self isAppleMusicMode:self.preferences.mode]) { [self refreshAppleMusic:sender]; return; }
    if ([self serviceForMode:self.preferences.mode] == 2 && !self.preferences.spotifyToken.length) {
        [self loginSpotify:self.spotifySignIn]; return;
    }
    [self cancelAppleMusicWork];
    [self beginServiceRefreshForcingReload:YES];
}

- (void)cancelSelectedService:(id)sender {
    [self cancelAppleMusicWork];
    self.sharedStatusLabel.stringValue = @"Refresh cancelled. Saved artwork is unchanged.";
    [self updateView];
}

- (void)artworkChangesChanged:(id)sender {
    NSInteger minimum = sender == self.artworkChangesMinimumStepper ? self.artworkChangesMinimumStepper.integerValue : self.artworkChangesMinimumField.integerValue;
    NSInteger maximum = sender == self.artworkChangesMaximumStepper ? self.artworkChangesMaximumStepper.integerValue : self.artworkChangesMaximumField.integerValue;
    minimum = MAX(1, MIN(50, minimum)); maximum = MAX(1, MIN(50, maximum));
    if (minimum > maximum) {
        if (sender == self.artworkChangesMaximumField || sender == self.artworkChangesMaximumStepper) minimum = maximum;
        else maximum = minimum;
    }
    self.preferences.artworkChangesMinimum = minimum; self.preferences.artworkChangesMaximum = maximum;
    [self.preferences validate];
    [NSNotificationCenter.defaultCenter postNotificationName:MusaicFMPreferencesDidChangeNotification object:self.preferences userInfo:@{@"reload": @NO}];
    [self updateView];
}

- (void)updateArtworkTransitionMenu {
    NSUInteger mask = self.preferences.artworkTransitionStyles;
    [self.artworkTransitionPopup removeAllItems];
    NSArray *titles = @[@"Random mix", @"Crossfade", @"Flip", @"Slide left", @"Slide right", @"Slide up", @"Slide down"];
    NSArray *masks = @[@63, @1, @2, @4, @8, @16, @32];
    for (NSUInteger index = 0; index < titles.count; index++) {
        [self.artworkTransitionPopup addItemWithTitle:titles[index]];
        self.artworkTransitionPopup.lastItem.tag = [masks[index] unsignedIntegerValue];
    }
    if (![self.artworkTransitionPopup.menu itemWithTag:mask]) {
        [self.artworkTransitionPopup addItemWithTitle:[NSString stringWithFormat:@"Custom mix (%u)", __builtin_popcountll(mask)]];
        self.artworkTransitionPopup.lastItem.tag = mask;
    }
    [self.artworkTransitionPopup.menu addItem:NSMenuItem.separatorItem];
    [self.artworkTransitionPopup addItemWithTitle:@"Choose animations…"];
    self.artworkTransitionPopup.lastItem.tag = 0;
    [self.artworkTransitionPopup selectItemWithTag:mask];
    self.artworkTransitionPopup.enabled = !self.savingSettings && !self.authenticationInProgress;
}

- (void)notifyAnimationSettingsChanged {
    [self.preferences validate];
    [NSNotificationCenter.defaultCenter postNotificationName:MusaicFMPreferencesDidChangeNotification
        object:self.preferences userInfo:@{@"reload": @NO}];
    [self updateView];
}

- (IBAction)artworkTransitionChanged:(id)sender {
    if (self.savingSettings || self.authenticationInProgress) return;
    NSUInteger requested = self.artworkTransitionPopup.selectedItem.tag;
    if (!requested) { [self chooseArtworkTransitions:sender]; return; }
    self.preferences.artworkTransitionStyles = requested;
    [self notifyAnimationSettingsChanged];
}

- (IBAction)chooseArtworkTransitions:(id)sender {
    [self updateArtworkTransitionMenu];
    if (self.savingSettings || self.authenticationInProgress || self.window.attachedSheet) return;
    NSWindow *sheet = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 370, 250)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    sheet.title = @"Choose animations";
    self.transitionSheet = sheet;
    NSTextField *heading = [self label:@"Choose one or more animations." size:13 secondary:NO];
    NSArray *names = @[@"Crossfade", @"Flip", @"Slide left", @"Slide right", @"Slide up", @"Slide down"];
    NSMutableArray *checkboxes = [NSMutableArray new];
    for (NSUInteger index = 0; index < names.count; index++) {
        NSButton *checkbox = [NSButton checkboxWithTitle:names[index] target:self action:@selector(transitionMixChanged:)];
        checkbox.tag = 1u << index;
        checkbox.state = (self.preferences.artworkTransitionStyles & checkbox.tag) ? NSControlStateValueOn : NSControlStateValueOff;
        [checkboxes addObject:checkbox];
    }
    self.transitionStyleButtons = checkboxes.copy;
    NSGridView *grid = [NSGridView gridViewWithViews:@[@[checkboxes[0], checkboxes[1]], @[checkboxes[2], checkboxes[3]], @[checkboxes[4], checkboxes[5]]]];
    grid.columnSpacing = 30; grid.rowSpacing = 12;
    NSTextField *help = [NSTextField wrappingLabelWithString:@"Each changing artwork uses one of your selected animations."];
    help.font = [NSFont systemFontOfSize:11]; help.textColor = NSColor.secondaryLabelColor;
    help.preferredMaxLayoutWidth = 320;
    self.transitionApplyButton = [NSButton buttonWithTitle:@"Apply" target:self action:@selector(applyArtworkTransitions:)];
    self.transitionApplyButton.keyEquivalent = @"\r";
    self.transitionCancelButton = [NSButton buttonWithTitle:@"Cancel" target:self action:@selector(cancelArtworkTransitions:)];
    self.transitionCancelButton.keyEquivalent = @"\e";
    NSStackView *actions = [self stack:@[[NSView new], self.transitionCancelButton, self.transitionApplyButton]
        orientation:NSUserInterfaceLayoutOrientationHorizontal spacing:8];
    NSStackView *content = [self stack:@[heading, grid, help, actions] orientation:NSUserInterfaceLayoutOrientationVertical spacing:20];
    [sheet.contentView addSubview:content];
    [actions.widthAnchor constraintEqualToConstant:322].active = YES;
    [NSLayoutConstraint activateConstraints:@[[content.leadingAnchor constraintEqualToAnchor:sheet.contentView.leadingAnchor constant:24],
        [content.trailingAnchor constraintEqualToAnchor:sheet.contentView.trailingAnchor constant:-24],
        [content.topAnchor constraintEqualToAnchor:sheet.contentView.topAnchor constant:20],
        [content.bottomAnchor constraintLessThanOrEqualToAnchor:sheet.contentView.bottomAnchor constant:-20]]];
    [self transitionMixChanged:nil];
    [self.window beginSheet:sheet completionHandler:nil];
}

- (NSUInteger)pendingTransitionMask {
    NSUInteger mask = 0;
    for (NSButton *button in self.transitionStyleButtons) if (button.state == NSControlStateValueOn) mask |= button.tag;
    return mask;
}

- (IBAction)transitionMixChanged:(id)sender {
    self.transitionApplyButton.enabled = [self pendingTransitionMask] != 0;
}

- (IBAction)applyArtworkTransitions:(id)sender {
    NSUInteger mask = [self pendingTransitionMask];
    if (!mask) return;
    self.preferences.artworkTransitionStyles = mask;
    [self closeTransitionSheet];
    [self notifyAnimationSettingsChanged];
}

- (void)closeTransitionSheet {
    NSWindow *sheet = self.transitionSheet;
    if (sheet) { [self.window endSheet:sheet]; [sheet orderOut:nil]; }
    self.transitionSheet = nil; self.transitionStyleButtons = nil;
    self.transitionApplyButton = nil; self.transitionCancelButton = nil;
}

- (IBAction)cancelArtworkTransitions:(id)sender {
    [self closeTransitionSheet];
    [self updateArtworkTransitionMenu];
}

- (void)rebuildAppleMusicPlaylistMenu {
    [self.appleMusicPlaylistPopup removeAllItems];
    [self.appleMusicPlaylistPopup addItemWithTitle:self.appleMusicConnecting ? @"Reading playlists…" : @"Choose a playlist…"];
    self.appleMusicPlaylistPopup.lastItem.representedObject = @"";
    BOOL selectedFound = NO;
    for (NSDictionary *playlist in self.appleMusicPlaylists) {
        [self.appleMusicPlaylistPopup addItemWithTitle:playlist[@"name"]];
        self.appleMusicPlaylistPopup.lastItem.representedObject = playlist[@"id"];
        if ([playlist[@"id"] isEqual:self.preferences.appleMusicPlaylistID]) {
            selectedFound = YES;
            [self.appleMusicPlaylistPopup selectItem:self.appleMusicPlaylistPopup.lastItem];
            self.preferences.appleMusicPlaylistName = playlist[@"name"];
        }
    }
    // A saved playlist remains selectable without querying Music just to label it.
    if (!selectedFound && self.preferences.appleMusicPlaylistID.length) {
        [self.appleMusicPlaylistPopup addItemWithTitle:self.preferences.appleMusicPlaylistName.length ?
            self.preferences.appleMusicPlaylistName : @"Saved playlist"];
        self.appleMusicPlaylistPopup.lastItem.representedObject = self.preferences.appleMusicPlaylistID;
        [self.appleMusicPlaylistPopup selectItem:self.appleMusicPlaylistPopup.lastItem];
    }
}

- (void)cancelAppleMusicWork {
    [self.sourceSelectionTimer invalidate]; self.sourceSelectionTimer = nil;
    self.activeArtworkSource = nil;
    self.appleMusicForceReload = NO;
    self.serviceRefreshGeneration += 1;
    self.serviceRefreshing = NO;
    self.appleMusicSelectionGeneration += 1;
    self.appleMusicPlaylistGeneration += 1;
    id<MusaicFMSettingsMusicProvider> provider = self.appleMusicProvider;
    self.appleMusicProvider = nil;
    self.appleMusicConnecting = NO; self.appleMusicScanning = NO;
    [provider cancel];
    [self.previewView cancelArtworkRefresh];
    [self.appleMusicProgress stopAnimation:nil];
}

- (BOOL)appleMusicPlaylistCatalogIsFresh {
    return self.appleMusicPlaylistsLoaded && self.appleMusicPlaylistsLoadedAt &&
        -self.appleMusicPlaylistsLoadedAt.timeIntervalSinceNow < 15 * 60 &&
        [(self.appleMusicPlaylistsLibraryID ?: @"") isEqual:(self.preferences.appleMusicLibraryID ?: @"")];
}

- (void)loadAppleMusicPlaylistsThenScan:(BOOL)scan {
    if (self.appleMusicWindowClosed || ![self isAppleMusicMode:self.preferences.mode] || self.appleMusicConnecting) return;
    if ([self appleMusicPlaylistCatalogIsFresh]) { if (scan) [self beginAppleMusicScan]; return; }
    if (!self.appleMusicForceReload && self.appleMusicPlaylistsRetryAfter.timeIntervalSinceNow > 0) {
        self.activeArtworkSource = nil;
        self.sharedStatusLabel.stringValue = @"Music playlists could not be read. Try Refresh Artwork again, or wait a minute.";
        [self updateView]; return;
    }
    Class providerClass = NSClassFromString(@"AppleMusicLibrary");
    id<MusaicFMSettingsMusicProvider> provider = [providerClass instancesRespondToSelector:@selector(initWithPreferences:)] ?
        [[providerClass alloc] initWithPreferences:self.preferences] : nil;
    if (![provider respondsToSelector:@selector(loadPlaylistsWithCompletion:)] || ![provider respondsToSelector:@selector(cancel)]) {
        self.appleMusicStatusLabel.stringValue = @"Open the MusaicFM Settings app to connect to Apple Music.";
        [self updateView]; return;
    }
    self.appleMusicProvider = provider;
    self.activeArtworkSource = self.preferences.selectedSourceIdentifier;
    self.appleMusicConnecting = YES;
    self.appleMusicProgress.indeterminate = YES;
    self.appleMusicStatusLabel.stringValue = @"Reading playlists from Music…";
    [self rebuildAppleMusicPlaylistMenu]; [self updateView];
    NSUInteger query = ++self.appleMusicPlaylistGeneration;
    NSUInteger selection = self.appleMusicSelectionGeneration;
    NSString *source = [self.preferences.selectedSourceIdentifier copy];
    __weak typeof(self) weakSelf = self;
    [provider loadPlaylistsWithCompletion:^(NSArray<NSDictionary *> *playlists, NSError *error) {
        typeof(self) self = weakSelf;
        if (!self || self.appleMusicWindowClosed || self.appleMusicPlaylistGeneration != query ||
            self.appleMusicSelectionGeneration != selection || ![self isAppleMusicMode:self.preferences.mode]) return;
        self.appleMusicProvider = nil; self.appleMusicConnecting = NO;
        if (error) {
            BOOL cancelled = ([error.domain isEqual:NSURLErrorDomain] && error.code == NSURLErrorCancelled) ||
                ([error.domain isEqual:@"com.obrhoff.MusaicFM.AppleMusicLibrary"] && error.code == 5);
            if (!cancelled) {
                self.appleMusicPlaylistsRetryAfter = [NSDate dateWithTimeIntervalSinceNow:60];
                [self.preferences noteArtworkFailure:error forSourceIdentifier:source atDate:NSDate.date];
            }
            self.activeArtworkSource = nil;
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
        self.appleMusicPlaylistsLoadedAt = NSDate.date;
        self.appleMusicPlaylistsRetryAfter = nil;
        NSString *libraryID = [provider respondsToSelector:@selector(libraryIdentifier)] ? provider.libraryIdentifier : nil;
        self.appleMusicPlaylistsLibraryID = libraryID ?: self.preferences.appleMusicLibraryID;
        [self rebuildAppleMusicPlaylistMenu];
        self.activeArtworkSource = nil;
        if (!scan && [self.sharedStatusLabel.stringValue isEqual:@"Reading playlists from Music…"]) {
            NSString *selectedSource = self.preferences.selectedSourceIdentifier;
            BOOL ownsDisplayedArtwork = [self.preferences.artworkSourceIdentifier isEqual:selectedSource];
            NSArray *fresh = [self.preferences freshArtworkForSourceIdentifier:selectedSource now:NSDate.date];
            if (ownsDisplayedArtwork && fresh)
                self.sharedStatusLabel.stringValue = fresh.count ? [self savedArtworkStatusForSource:selectedSource] :
                    @"No album artwork was found for this source.";
            else if (ownsDisplayedArtwork && self.preferences.artworks.count)
                self.sharedStatusLabel.stringValue = @"Saved artwork is ready. Refresh to update this source.";
            else self.sharedStatusLabel.stringValue = self.preferences.mode == PreferencesModeAppleMusicPlaylist &&
                !self.preferences.appleMusicPlaylistID.length ? @"Choose a playlist to load its album artwork." :
                @"Music is connected. Refresh artwork for this source.";
        }
        [self updateView];
        if (scan) [self beginAppleMusicScan];
    }];
}

- (void)beginAppleMusicScan {
    BOOL force = self.appleMusicForceReload;
    self.appleMusicForceReload = NO;
    [self beginAppleMusicScanForcingReload:force];
}

- (void)beginAppleMusicScanForcingReload:(BOOL)force {
    if (self.appleMusicWindowClosed || ![self isAppleMusicMode:self.preferences.mode]) return;
    if (self.preferences.mode == PreferencesModeAppleMusicPlaylist && !self.preferences.appleMusicPlaylistID.length) {
        self.activeArtworkSource = nil;
        self.appleMusicStatusLabel.stringValue = @"Choose a playlist to load its album artwork.";
        [self updateView]; return;
    }
    NSUInteger selection = self.appleMusicSelectionGeneration;
    self.activeArtworkSource = self.preferences.selectedSourceIdentifier;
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
        self.activeArtworkSource = self.appleMusicConnecting ? self.preferences.selectedSourceIdentifier : nil;
        if (error) self.appleMusicStatusLabel.stringValue = error.localizedDescription ?: @"Music artwork could not be refreshed.";
        else self.appleMusicStatusLabel.stringValue = artworks.count ?
            [NSString stringWithFormat:@"%lu albums ready.", (unsigned long)artworks.count] :
            @"No album artwork was found for this source. Try another source or playlist.";
        [self updateView];
        if (!error && ![self appleMusicPlaylistCatalogIsFresh]) [self loadAppleMusicPlaylistsThenScan:NO];
    } forceReload:force];
}

- (void)appleMusicProgressChanged:(NSNotification *)notification {
    if (notification.object != self.previewView || self.appleMusicWindowClosed) return;
    NSDictionary *info = notification.userInfo;
    NSUInteger generation = [info[@"generation"] unsignedIntegerValue];
    if (generation < self.appleMusicProgressGeneration) return;
    self.appleMusicProgressGeneration = generation;
    BOOL music = [self isAppleMusicMode:self.preferences.mode];
    BOOL finished = [info[@"finished"] boolValue];
    BOOL cancelled = [info[@"cancelled"] boolValue];
    self.serviceRefreshing = !music && !finished;
    self.appleMusicScanning = music && !finished;
    self.activeArtworkSource = finished ? nil : self.preferences.selectedSourceIdentifier;
    NSUInteger completed = [info[@"completed"] unsignedIntegerValue], total = [info[@"total"] unsignedIntegerValue];
    self.sharedProgress.indeterminate = !total;
    self.sharedProgress.maxValue = MAX(1, total);
    self.sharedProgress.doubleValue = MIN(completed, total);
    if (!finished) self.sharedStatusLabel.stringValue = music ? (total ?
        [NSString stringWithFormat:@"Reading artwork: %lu of %lu albums…", (unsigned long)completed, (unsigned long)total] :
        @"Reading your Music library…") : @"Refreshing album artwork…";
    else if (cancelled) self.sharedStatusLabel.stringValue = @"Refresh cancelled. Your saved artwork is unchanged.";
    else if ([info[@"error"] isKindOfClass:NSError.class]) self.sharedStatusLabel.stringValue = [info[@"error"] localizedDescription];
    else if (self.preferences.artworks.count) self.sharedStatusLabel.stringValue =
        [NSString stringWithFormat:@"%lu albums ready.", (unsigned long)self.preferences.artworks.count];
    else self.sharedStatusLabel.stringValue = @"No artwork was found for this source.";
    [self updateView];
    if (music && finished && !cancelled && !info[@"error"] && ![self appleMusicPlaylistCatalogIsFresh] && !self.appleMusicConnecting)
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
    if (self.preferences.mode == PreferencesModeAppleMusicPlaylist &&
        [requestedID isEqual:self.preferences.appleMusicPlaylistID] && [self artworkWorkIsBusy]) return;
    [self cancelAppleMusicWork];
    self.preferences.mode = PreferencesModeAppleMusicPlaylist;
    self.preferences.appleMusicPlaylistID = requestedID;
    self.preferences.appleMusicPlaylistName = requestedName;
    [self updateView]; [self scheduleSelectedSource];
}

- (IBAction)appleMusicLimitChanged:(id)sender {
    if (self.savingSettings || self.authenticationInProgress) return;
    NSInteger requestedLimit = self.appleMusicLimitPopup.selectedItem.tag;
    PreferencesMode requestedMode = (PreferencesMode)self.appleMusicSourcePopup.selectedItem.tag;
    if (requestedLimit == self.preferences.appleMusicLimit && requestedMode == self.preferences.mode && [self artworkWorkIsBusy]) return;
    [self cancelAppleMusicWork];
    self.preferences.appleMusicLimit = requestedLimit;
    self.preferences.mode = requestedMode;
    [self updateView]; [self scheduleSelectedSource];
}

- (IBAction)refreshAppleMusic:(id)sender {
    if (self.savingSettings || self.authenticationInProgress || [self artworkWorkIsBusy]) return;
    PreferencesMode requestedMode = (PreferencesMode)self.appleMusicSourcePopup.selectedItem.tag;
    [self cancelAppleMusicWork];
    self.preferences.mode = requestedMode;
    self.appleMusicForceReload = YES;
    // Human Refresh updates the playlist menu as well as the selected artwork.
    // Automatic source changes continue to reuse the 15-minute catalog.
    self.appleMusicPlaylistsLoaded = NO;
    self.appleMusicPlaylistsLoadedAt = nil;
    self.appleMusicPlaylistsRetryAfter = nil;
    [self updateView];
    [self loadAppleMusicPlaylistsThenScan:YES];
}

- (IBAction)cancelAppleMusic:(id)sender { [self cancelSelectedService:sender]; }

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
                self.preferences.mode = self.lastSpotifyMode;
                [self updateView];
                [self beginServiceRefresh];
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

- (IBAction)didSelectRadio:(NSButton *)sender {
    if (self.savingSettings || self.authenticationInProgress) return;
    PreferencesMode requestedMode = sender == self.appleMusicRadio ?
        (PreferencesMode)self.appleMusicSourcePopup.selectedItem.tag : (PreferencesMode)sender.tag;
    [self applyRequestedMode:requestedMode];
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
    if ([self serviceForMode:self.preferences.mode] == 0) { [self cancelAppleMusicWork]; [self scheduleSelectedSource]; }
    [self updateView];
}


- (void)didChangeText
{
    self.preferences.lastfmUser = self.lastFmUserTextField.stringValue;
    self.preferences.lastfmWeekly = self.lastFmWeeklyButton.indexOfSelectedItem;
    self.preferences.lastfmTag = self.lastFmTagTextField.stringValue;
    [self.previewRefreshTimer invalidate];
    if ([self serviceForMode:self.preferences.mode] == 0) { [self cancelAppleMusicWork]; [self scheduleSelectedSource]; }
    [self updateView];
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
    // Save owns the next metadata transaction, including a refresh whose provider
    // has not yet delivered its cancellation callback.
    [self cancelAppleMusicWork];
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
    NSArray *fresh = [self.preferences freshArtworkForSourceIdentifier:self.preferences.selectedSourceIdentifier now:NSDate.date];
    if (fresh) finish(fresh, nil);
    else if (self.preferences.artworks.count && [self.preferences.artworkSourceIdentifier isEqual:self.preferences.selectedSourceIdentifier])
        finish(self.preferences.artworks, nil);
    else [self.previewView refreshArtworkWithCompletion:finish];
}

- (void)controlTextDidChange:(NSNotification*)obj
{
    if (obj.object == self.artworkChangesMinimumField || obj.object == self.artworkChangesMaximumField)
        [self artworkChangesChanged:obj.object];
    else [self didChangeText];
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
    [self closeTransitionSheet];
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
