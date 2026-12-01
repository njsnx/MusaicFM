// The retained Objective-C adapters preserve installed settings, Keychain and
// screensaver-host compatibility while the companion state/UI migrates to Swift.
#import "../../MusaicFM/Preferences.h"
#import "../../MusaicFM/Manager.h"
#import "../../MusaicFM/AppleMusicLibrary.h"
#import "../../MusaicFM/MusaicFMView.h"
#import "../../MusaicFM/Constants.h"
#import "../../MusaicFM/Factory.h"
#import "../../MusaicFM/Artwork.h"

// Swift's factory-method importer renames +preferences to init(); use an
// explicit seam so the preview and Swift state always share the same instance.
static inline Preferences * _Nonnull MusaicSharedPreferences(void) {
    return [Preferences preferences];
}
