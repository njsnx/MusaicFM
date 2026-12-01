#import "SettingsLauncherController.h"
#import <pwd.h>
#import <unistd.h>

static NSString *const MusaicSettingsBundleIdentifier = @"com.obrhoff.MusaicFMPreferences";

static NSURL *MusaicValidatedSettingsApplication(NSURL *url) {
    if (!url.isFileURL) return nil;
    NSURL *resolved = url.URLByResolvingSymlinksInPath;
    BOOL directory = NO;
    if (![NSFileManager.defaultManager fileExistsAtPath:resolved.path isDirectory:&directory] || !directory)
        return nil;
    NSBundle *bundle = [NSBundle bundleWithURL:resolved];
    return [bundle.bundleIdentifier isEqualToString:MusaicSettingsBundleIdentifier] ? resolved : nil;
}

static NSURL *MusaicLocateSettingsApplication(void) {
    NSURL *application = MusaicValidatedSettingsApplication(
        [NSURL fileURLWithPath:@"/Applications/MusaicFMPreferences.app" isDirectory:YES]);
    if (application) return application;

    // NSHomeDirectory may be the screensaver host's container. The user's actual
    // home is needed to find a companion installed in their Applications folder.
    struct passwd *user = getpwuid(geteuid());
    if (user && user->pw_dir) {
        NSString *home = [NSString stringWithUTF8String:user->pw_dir];
        if (home.isAbsolutePath) {
            application = MusaicValidatedSettingsApplication([NSURL fileURLWithPath:
                [home stringByAppendingPathComponent:@"Applications/MusaicFMPreferences.app"] isDirectory:YES]);
            if (application) return application;
        }
    }
    return MusaicValidatedSettingsApplication(
        [NSWorkspace.sharedWorkspace URLForApplicationWithBundleIdentifier:MusaicSettingsBundleIdentifier]);
}

@interface MusaicSettingsLauncherController ()
@property (nonatomic, copy) MusaicSettingsApplicationLocator applicationLocator;
@property (nonatomic, copy) MusaicSettingsApplicationOpener applicationOpener;
@property (nonatomic, readwrite, getter=isOpening) BOOL opening;
@property (nonatomic, readwrite, copy) NSString *statusMessage;
@property (nonatomic, strong) NSTextField *statusLabel;
@property (nonatomic, strong) NSButton *openButton;
@property (nonatomic, strong) NSButton *doneButton;
@property (nonatomic) NSUInteger launchGeneration;
@property (nonatomic) BOOL presentationEnded;
@property (nonatomic) BOOL endingSheet;
@end

@implementation MusaicSettingsLauncherController

- (instancetype)init {
    return [self initWithApplicationLocator:^NSURL *{
        return MusaicLocateSettingsApplication();
    } opener:^(NSURL *applicationURL, void (^completion)(BOOL, NSError *)) {
        NSWorkspaceOpenConfiguration *configuration = NSWorkspaceOpenConfiguration.configuration;
        configuration.activates = YES;
        configuration.createsNewApplicationInstance = NO;
        // Reuse this installed copy, not a running development/test copy that
        // happens to share the companion's bundle identifier.
        configuration.allowsRunningApplicationSubstitution = NO;
        [NSWorkspace.sharedWorkspace openApplicationAtURL:applicationURL configuration:configuration
            completionHandler:^(NSRunningApplication *application, NSError *error) {
                completion(application != nil && error == nil, error);
            }];
    }];
}

- (instancetype)initWithApplicationLocator:(MusaicSettingsApplicationLocator)locator
                                   opener:(MusaicSettingsApplicationOpener)opener {
    NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 470, 250)
        styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    self = [super initWithWindow:window];
    if (self) {
        _applicationLocator = [locator copy];
        _applicationOpener = [opener copy];
        _statusMessage = @"";
        window.title = @"MusaicFM";
        window.releasedWhenClosed = NO;
        window.delegate = self;
        [self buildControls];
    }
    return self;
}

- (void)buildControls {
    NSTextField *title = [NSTextField labelWithString:@"MusaicFM Settings"];
    title.font = [NSFont systemFontOfSize:15 weight:NSFontWeightSemibold];
    NSTextField *description = [NSTextField wrappingLabelWithString:
        @"Choose your music source, artwork and animations in the MusaicFM settings app. The screensaver uses the settings you save there."];
    description.font = [NSFont systemFontOfSize:13];
    self.statusLabel = [NSTextField wrappingLabelWithString:@""];
    self.statusLabel.font = [NSFont systemFontOfSize:12];
    self.statusLabel.textColor = NSColor.secondaryLabelColor;
    self.statusLabel.accessibilityIdentifier = @"musaic.launcher.status";
    self.openButton = [NSButton buttonWithTitle:@"Open MusaicFM Settings" target:self action:@selector(openSettings:)];
    self.openButton.keyEquivalent = @"\r";
    self.openButton.accessibilityIdentifier = @"musaic.launcher.open";
    self.doneButton = [NSButton buttonWithTitle:@"Done" target:self action:@selector(dismissSettings:)];
    self.doneButton.keyEquivalent = @"\033";
    self.doneButton.accessibilityIdentifier = @"musaic.launcher.done";
    NSView *spacer = [NSView new];
    [spacer setContentHuggingPriority:NSLayoutPriorityDefaultLow forOrientation:NSLayoutConstraintOrientationHorizontal];
    NSStackView *buttons = [NSStackView stackViewWithViews:@[spacer, self.doneButton, self.openButton]];
    buttons.orientation = NSUserInterfaceLayoutOrientationHorizontal;
    buttons.spacing = 8;
    NSStackView *stack = [NSStackView stackViewWithViews:@[title, description, self.statusLabel, buttons]];
    stack.orientation = NSUserInterfaceLayoutOrientationVertical;
    stack.alignment = NSLayoutAttributeLeading;
    stack.spacing = 12;
    stack.translatesAutoresizingMaskIntoConstraints = NO;
    NSView *content = self.window.contentView;
    [content addSubview:stack];
    [NSLayoutConstraint activateConstraints:@[
        [stack.leadingAnchor constraintEqualToAnchor:content.leadingAnchor constant:20],
        [stack.trailingAnchor constraintEqualToAnchor:content.trailingAnchor constant:-20],
        [stack.topAnchor constraintEqualToAnchor:content.topAnchor constant:20],
        [stack.bottomAnchor constraintEqualToAnchor:content.bottomAnchor constant:-20],
        [description.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [self.statusLabel.widthAnchor constraintEqualToAnchor:stack.widthAnchor],
        [self.statusLabel.heightAnchor constraintGreaterThanOrEqualToConstant:42],
        [buttons.widthAnchor constraintEqualToAnchor:stack.widthAnchor]
    ]];
}

- (void)setStatusMessage:(NSString *)statusMessage {
    _statusMessage = [statusMessage copy] ?: @"";
    self.statusLabel.stringValue = _statusMessage;
}

- (void)prepareForPresentation {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf prepareForPresentation]; });
        return;
    }
    if (self.window.sheetParent || self.window.isVisible) return;
    self.launchGeneration += 1;
    self.presentationEnded = NO;
    self.endingSheet = NO;
    self.opening = NO;
    self.openButton.enabled = YES;
    self.doneButton.enabled = YES;
    self.statusMessage = @"";
}

- (IBAction)openSettings:(id)sender {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf openSettings:nil]; });
        return;
    }
    if (self.opening || self.presentationEnded) return;
    NSURL *application = self.applicationLocator ? self.applicationLocator() : nil;
    if (!application) {
        self.statusMessage = @"MusaicFM Settings could not be found. Install MusaicFMPreferences.app in Applications, then try again.";
        return;
    }
    self.opening = YES;
    self.openButton.enabled = NO;
    self.statusMessage = @"Opening MusaicFM Settings…";
    NSUInteger generation = ++self.launchGeneration;
    __weak typeof(self) weakSelf = self;
    void (^completion)(BOOL, NSError *) = ^(BOOL opened, NSError *error) {
        void (^finish)(void) = ^{
            typeof(self) self = weakSelf;
            if (!self || !self.isOpening || self.presentationEnded || self.launchGeneration != generation) return;
            // A host may end/order out the sheet without calling our Done
            // action. Its outstanding launch callback must not revive that UI.
            if (!self.window.sheetParent && !self.window.isVisible) {
                [self invalidatePresentation];
                return;
            }
            self.opening = NO;
            self.openButton.enabled = YES;
            if (opened && !error) {
                [self dismissSettings:nil];
            } else {
                self.statusMessage = error.localizedDescription.length ?
                    [NSString stringWithFormat:@"Could not open MusaicFM Settings: %@", error.localizedDescription] :
                    @"Could not open MusaicFM Settings. Try again, or open MusaicFMPreferences from Applications.";
            }
        };
        if (NSThread.isMainThread) finish();
        else dispatch_async(dispatch_get_main_queue(), finish);
    };
    if (self.applicationOpener) self.applicationOpener(application, completion);
    else completion(NO, nil);
}

- (void)invalidatePresentation {
    self.launchGeneration += 1;
    self.presentationEnded = YES;
    self.opening = NO;
    self.openButton.enabled = YES;
}

- (IBAction)dismissSettings:(id)sender {
    if (!NSThread.isMainThread) {
        __weak typeof(self) weakSelf = self;
        dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf dismissSettings:nil]; });
        return;
    }
    [self invalidatePresentation];
    NSWindow *window = self.window;
    [self endAttachedSheet];
    [window orderOut:nil];
    [window close];
}

- (void)windowWillClose:(NSNotification *)notification {
    [self invalidatePresentation];
    // Closing a sheet window directly does not end its parent's modal session.
    // End it here too, but only once when Done already started that operation.
    [self endAttachedSheet];
}

- (void)endAttachedSheet {
    NSWindow *window = self.window;
    NSWindow *parent = window.sheetParent;
    if (!parent || self.endingSheet) return;
    self.endingSheet = YES;
    [parent endSheet:window returnCode:NSModalResponseOK];
}

@end
