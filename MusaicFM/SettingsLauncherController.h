#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

typedef NSURL * _Nullable (^MusaicSettingsApplicationLocator)(void);
typedef void (^MusaicSettingsApplicationOpener)(NSURL *applicationURL,
                                               void (^completion)(BOOL opened, NSError * _Nullable error));

/// A configuration sheet for Apple's screensaver host. It only launches the
/// companion on an explicit button action; it never edits settings or credentials.
@interface MusaicSettingsLauncherController : NSWindowController <NSWindowDelegate>

- (instancetype)init;
- (instancetype)initWithApplicationLocator:(MusaicSettingsApplicationLocator)locator
                                   opener:(MusaicSettingsApplicationOpener)opener NS_DESIGNATED_INITIALIZER;
- (instancetype)initWithWindow:(nullable NSWindow *)window NS_UNAVAILABLE;
- (instancetype)initWithCoder:(NSCoder *)coder NS_UNAVAILABLE;

@property (nonatomic, readonly, getter=isOpening) BOOL opening;
@property (nonatomic, readonly, copy) NSString *statusMessage;

/// Reset stale status/attempts only before a new presentation, never while the
/// sheet is already attached or visible. Merely asking for the sheet is inert.
- (void)prepareForPresentation;
- (IBAction)openSettings:(nullable id)sender;
- (IBAction)dismissSettings:(nullable id)sender;

@end

NS_ASSUME_NONNULL_END
