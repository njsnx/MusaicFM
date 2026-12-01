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

#import "PreferencesViewController.h"
#import "Preferences.h"
#import "Constants.h"
#import "Manager.h"
#import "Constants.h"
#import "Factory.h"
#import "MusaicFMView.h"
#import "NSBundle+Bundle.h"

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
    self.contentView.hidden = NO;
    self.containerView.wantsLayer = YES;

    self.lastFmTagTextField.delegate = self;
    self.lastFmUserTextField.delegate = self;

    self.lastfmAPIKeyButton = [NSButton buttonWithTitle:@"API Key…" target:self action:@selector(changeLastfmAPIKey:)];
    self.lastfmAPIKeyButton.toolTip = @"Use an API key from your own Last.fm account.";
    if ([self.lastFmTagTextField.superview isKindOfClass:NSStackView.class])
        [(NSStackView *)self.lastFmTagTextField.superview addArrangedSubview:self.lastfmAPIKeyButton];

    self.previewView = [[MusaicFMView alloc] initWithFrame:self.previewContainer.bounds isPreview:YES];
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

    NSButton* radioButton = self.radioButtons[self.preferences.mode];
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
    self.descriptionLabel.stringValue = @"Choose the artwork for your macOS 27 screensaver. Artwork refreshes when you open this app. Save Settings applies your choices to the screensaver.";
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
    self.doneButton.enabled = !self.savingSettings && !self.authenticationInProgress;
    self.spotifySignIn.enabled = !self.savingSettings && !self.authenticationInProgress;
    self.lastfmAPIKeyButton.enabled = !self.savingSettings && !self.authenticationInProgress;
    [self.lastFmWeeklyButton selectItemAtIndex:self.preferences.lastfmWeekly];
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
            NSURLComponents *callback = [NSURLComponents componentsWithURL:callbackURL resolvingAgainstBaseURL:NO];
            NSMutableDictionary *query = [NSMutableDictionary new];
            BOOL duplicate = NO;
            NSMutableSet *seen = [NSMutableSet new];
            for (NSURLQueryItem *item in callback.queryItems) {
                if ([seen containsObject:item.name]) duplicate = YES;
                [seen addObject:item.name];
                if (item.value) query[item.name] = item.value;
            }
            BOOL matches = !query[@"error"] && !duplicate && !callback.user && !callback.password && !callback.fragment && [callback.scheme.lowercaseString isEqual:expected.scheme.lowercaseString] &&
                [(callback.host ?: @"") isEqual:(expected.host ?: @"")] &&
                [(callback.path ?: @"") isEqual:(expected.path ?: @"")] &&
                [(callback.port ?: @0) isEqual:(expected.port ?: @0)] &&
                [query[@"state"] isEqual:self.authenticationState] && [query[@"code"] length] > 0;
            self.authenticationState = nil;
            if (!matches) {
                self.authenticationInProgress = NO;
                [self updateView];
                [self showError:[NSError errorWithDomain:@"com.obrhoff.MusaicFM.Auth" code:1
                    userInfo:@{NSLocalizedDescriptionKey: @"Spotify sign-in was cancelled or its response could not be verified. Please sign in again."}]];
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
    self.preferences.mode = [[self radioButtons] indexOfObject:sender];
    [self updateView];
    [self.previewView fetchData];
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
    [self.preferences reload];
    [self updateView];
    [self.previewView fetchData];
}

- (void)credentialsDidChange:(NSNotification *)notification {
    if (NSThread.isMainThread) [self updateView];
    else dispatch_async(dispatch_get_main_queue(), ^{ [self updateView]; });
}

- (void)windowWillClose:(NSNotification *)notification {
    [NSNotificationCenter.defaultCenter removeObserver:self];
    self.savingSettings = NO;
    self.saveGeneration += 1;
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
              self.spotifyFavoriteSongsRadio];
}

@end
