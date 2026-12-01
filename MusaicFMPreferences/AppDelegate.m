//
//  AppDelegate.m
//  MusaicFMPreferences
//
//  Created by Dennis Oberhoff on 14/11/2016.
//  Copyright © 2016 Dennis Oberhoff. All rights reserved.
//

#import "AppDelegate.h"
#import "MusaicFMPreferences-Swift.h"
#import "Preferences.h"
#import "AppleMusicLibrary.h"
#import <pwd.h>
#import <unistd.h>

@interface AppDelegate ()

@property (weak) IBOutlet NSWindow *window;
@property (nonatomic, readwrite, strong) MusaicSwiftSettingsController *preferences;
@property (nonatomic, strong) AppleMusicLibrary *musicProbe;
#if DEBUG
@property (nonatomic, strong) NSTimer *musicProbeTimer;
#endif


@end

@implementation AppDelegate

- (void)applicationDidFinishLaunching:(NSNotification *)aNotification {
    
    self.preferences = [MusaicSwiftSettingsController new];
    [self.preferences loadWindow];

    NSWindow *window = self.preferences.window;
    window.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable;
    window.title = @"MusaicFM Settings";
    [window center];
    [window makeKeyAndOrderFront:nil];
    [self.window close];
    [NSApp activateIgnoringOtherApps:YES];

    NSMenu *fileMenu = [NSApp.mainMenu itemWithTitle:@"File"].submenu;
    [fileMenu removeAllItems];
    NSMenuItem *import = [fileMenu addItemWithTitle:@"Import Existing Settings…" action:@selector(importSettings:) keyEquivalent:@"o"];
    import.target = self;
    NSMenuItem *preferences = [NSApp.mainMenu.itemArray.firstObject.submenu itemWithTitle:@"Preferences…"];
    preferences.target = self; preferences.action = @selector(showPreferences:);
#if DEBUG
    NSString *probeOutput = NSProcessInfo.processInfo.environment[@"MUSAICFM_APPLE_MUSIC_PROBE_OUTPUT"] ?:
        [NSBundle.mainBundle objectForInfoDictionaryKey:@"MusaicFMDebugMusicProbeOutput"];
    if (probeOutput.isAbsolutePath) {
        Preferences *probeSettings = [Preferences new];
        NSNumber *probeMode = [NSBundle.mainBundle objectForInfoDictionaryKey:@"MusaicFMDebugMusicProbeMode"];
        probeSettings.mode = probeMode && probeMode.integerValue >= 6 && probeMode.integerValue <= 11 ?
            probeMode.unsignedIntegerValue : PreferencesModeAppleMusicLibrary;
        self.musicProbe = [[AppleMusicLibrary alloc] initWithPreferences:probeSettings];
        __weak typeof(self) weakSelf = self;
        self.musicProbeTimer = [NSTimer scheduledTimerWithTimeInterval:2 repeats:YES block:^(__unused NSTimer *timer) {
            NSDictionary *pending = @{@"probePending": @YES, @"sourceQuery": weakSelf.musicProbe.debugInfo ?: @{}};
            NSData *data = [NSJSONSerialization dataWithJSONObject:pending options:NSJSONWritingPrettyPrinted error:nil];
            [data writeToFile:probeOutput options:NSDataWritingAtomic error:nil];
        }];
        [self.musicProbe probeLibraryWithCompletion:^(NSDictionary *counts, NSError *error) {
            [self.musicProbeTimer invalidate]; self.musicProbeTimer = nil;
            NSMutableDictionary *report = [counts mutableCopy] ?: [NSMutableDictionary new];
            report[@"succeeded"] = @(!error);
            report[@"sourceQuery"] = self.musicProbe.debugInfo ?: @{};
            if (error) {
                report[@"errorDomain"] = error.domain; report[@"errorCode"] = @(error.code);
                report[@"errorMessage"] = error.localizedDescription;
                if (error.userInfo[@"stage"]) report[@"stage"] = error.userInfo[@"stage"];
                if (error.userInfo[@"diagnostics"]) report[@"diagnostics"] = error.userInfo[@"diagnostics"];
            }
            NSData *data = [NSJSONSerialization dataWithJSONObject:report options:NSJSONWritingPrettyPrinted error:nil];
            [data writeToFile:probeOutput options:NSDataWritingAtomic error:nil];
        }];
    }
#endif
    
}


- (BOOL)applicationShouldHandleReopen:(NSApplication *)sender hasVisibleWindows:(BOOL)visible {
    [self.preferences.window makeKeyAndOrderFront:nil];
    return YES;
}

- (BOOL)applicationShouldTerminateAfterLastWindowClosed:(NSApplication *)sender { return YES; }

- (IBAction)showPreferences:(id)sender { [self.preferences.window makeKeyAndOrderFront:nil]; }

- (IBAction)importSettings:(id)sender {
    NSOpenPanel *panel = [NSOpenPanel openPanel];
    panel.canChooseDirectories = NO;
    panel.allowsMultipleSelection = NO;
    panel.message = @"Choose your previous MusaicFM preferences plist to import its settings and saved artwork.";
    struct passwd *user = getpwuid(geteuid());
    if (user) panel.directoryURL = [NSURL fileURLWithPath:[[NSString stringWithUTF8String:user->pw_dir]
        stringByAppendingPathComponent:@"Library/Containers/com.apple.ScreenSaver.Engine.legacyScreenSaver/Data/Library/Preferences/ByHost"]];
    [panel beginSheetModalForWindow:self.preferences.window completionHandler:^(NSModalResponse result) {
        if (result != NSModalResponseOK) return;
        BOOL scoped = [panel.URL startAccessingSecurityScopedResource];
        NSError *error;
        BOOL imported = [[Preferences preferences] importLegacySettingsFromURL:panel.URL error:&error];
        if (scoped) [panel.URL stopAccessingSecurityScopedResource];
        if (!imported) {
            NSAlert *alert = [NSAlert new]; alert.messageText = @"Could not import those settings";
            alert.informativeText = error.localizedDescription ?: @"Choose a MusaicFM preferences plist.";
            [alert beginSheetModalForWindow:self.preferences.window completionHandler:nil];
            return;
        }
        [NSNotificationCenter.defaultCenter postNotificationName:MusaicFMPreferencesDidChangeNotification object:nil];
        [NSDistributedNotificationCenter.defaultCenter postNotificationName:MusaicFMPreferencesDidChangeNotification object:nil];
        [self.preferences reloadSettings];
    }];
}


@end
